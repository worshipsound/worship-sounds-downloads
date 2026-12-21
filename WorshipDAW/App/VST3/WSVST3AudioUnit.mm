// Aloja plugins VST3 dentro de Worship DAW (solo Mac).
//
// Cada clase VST3 se registra como un Audio Unit en este proceso (AUAudioUnit.registerSubclass). El motor de
// audio la instancia como cualquier AU, y esta clase traduce: audio (process), MIDI (eventos de nota y CC a
// parámetros vía IMidiMapping), parámetros tocados en el editor (IComponentHandler), estado guardado en el
// proyecto (getState/setState) y la ventana del editor (IPlugView sobre un NSView).

#import "WSVST3Bridge.h"

#import <AVFoundation/AVFoundation.h>
#import <Cocoa/Cocoa.h>
#import <CoreAudioKit/CoreAudioKit.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

// Los encabezados del SDK traen comentarios con formato que el compilador marca; no son errores.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdocumentation"
#include "public.sdk/source/common/memorystream.h"
#include "public.sdk/source/vst/hosting/eventlist.h"
#include "public.sdk/source/vst/hosting/hostclasses.h"
#include "public.sdk/source/vst/hosting/module.h"
#include "public.sdk/source/vst/hosting/parameterchanges.h"
#include "pluginterfaces/base/funknownimpl.h"
#include "pluginterfaces/base/ibstream.h"
#include "pluginterfaces/gui/iplugview.h"
#include "pluginterfaces/vst/ivstaudioprocessor.h"
#include "pluginterfaces/vst/ivstcomponent.h"
#include "pluginterfaces/vst/ivsteditcontroller.h"
#include "pluginterfaces/vst/ivstevents.h"
#include "pluginterfaces/vst/ivstmessage.h"
#include "pluginterfaces/vst/ivstmidicontrollers.h"
#include "pluginterfaces/vst/ivstparameterchanges.h"
#include "pluginterfaces/vst/ivstprocesscontext.h"
#include "pluginterfaces/vst/vstspeaker.h"
#pragma clang diagnostic pop

using namespace Steinberg;
using namespace Steinberg::Vst;

// MARK: - Utilidades

static NSString *WSString(const std::string &s) {
    return [NSString stringWithUTF8String:s.c_str()] ?: @"";
}

/// Las llamadas de "interfaz" de un VST3 (crear, estado, editor) van en el hilo principal.
static void WSRunOnMain(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

static NSError *WSError(OSStatus code, NSString *message) {
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:code userInfo:@{NSLocalizedDescriptionKey: message}];
}

/// Contexto del anfitrión que reciben los plugins (nombre, mensajes, listas de atributos).
static FUnknown *WSHostContext() {
    static HostApplication *host = new HostApplication();
    return host;
}

// MARK: - Módulos cargados (un .vst3 se carga una sola vez y queda en memoria)

static std::mutex gModuleMutex;
/// Nunca se destruye: algunos plugins se cierran mal al descargarlos (bundleExit) al salir de la app.
static std::unordered_map<std::string, VST3::Hosting::Module::Ptr> &WSModules() {
    static auto *modules = new std::unordered_map<std::string, VST3::Hosting::Module::Ptr>();
    return *modules;
}

static VST3::Hosting::Module::Ptr WSLoadModule(const std::string &path, std::string &error) {
    std::lock_guard<std::mutex> lock(gModuleMutex);
    auto &modules = WSModules();
    auto it = modules.find(path);
    if (it != modules.end()) return it->second;
    auto module = VST3::Hosting::Module::create(path, error);
    if (module) {
        module->getFactory().setHostContext(WSHostContext());
        modules[path] = module;
    }
    return module;
}

// MARK: - Registro: descripción de componente → plugin VST3

struct WSPluginEntry {
    std::string path;
    std::string uid;
    std::string name;
    std::string vendor;
};

static std::mutex gRegistryMutex;
static std::unordered_map<uint64_t, WSPluginEntry> &WSRegistry() {
    static std::unordered_map<uint64_t, WSPluginEntry> registry;
    return registry;
}

static uint64_t WSKey(const AudioComponentDescription &d) {
    return (uint64_t(d.componentType) << 32) | uint64_t(d.componentSubType);
}

// MARK: - Transporte (lo escribe el hilo principal, lo leen los hilos de audio)

struct WSTransport {
    std::atomic<double> tempo {120};
    std::atomic<int> numerator {4};
    std::atomic<int> denominator {4};
    std::atomic<bool> playing {false};
    std::atomic<double> position {0};
    std::atomic<uint32_t> generation {0};
};
static WSTransport gTransport;

// MARK: - Núcleo de un plugin

class WSKernel;

/// Suelta la interfaz del plugin (IPlugView::removed) antes de destruirlo. Definida junto a WSVST3EditorView.
static void WSDetachEditorView(NSView *view);

/// Recibe los cambios que hace el usuario en el editor del plugin y los manda al procesador de audio.
class WSComponentHandler : public U::Implements<U::Directly<IComponentHandler>> {
public:
    explicit WSComponentHandler(WSKernel *kernel) : kernel(kernel) {}
    tresult PLUGIN_API beginEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API performEdit(ParamID id, ParamValue value) override;
    tresult PLUGIN_API endEdit(ParamID) override { return kResultOk; }
    tresult PLUGIN_API restartComponent(int32 flags) override;
    std::atomic<WSKernel *> kernel;
};

/// El plugin pide cambiar el tamaño de su ventana.
class WSPlugFrame : public U::Implements<U::Directly<IPlugFrame>> {
public:
    tresult PLUGIN_API resizeView(IPlugView *view, ViewRect *newSize) override;
    __weak NSView *container = nil;
};

class WSKernel {
public:
    struct Bus {
        int32 channels = 0;
        std::vector<std::vector<float>> scratch;
        std::vector<float *> pointers;
    };

    bool instrument = false;
    std::string name;
    /// Interfaz abierta de este plugin (si hay una).
    __weak NSView *editorView = nil;

    IPtr<IComponent> component;
    IPtr<IAudioProcessor> processor;
    IPtr<IEditController> controller;
    IPtr<IConnectionPoint> componentConnection;
    IPtr<IConnectionPoint> controllerConnection;
    IPtr<WSComponentHandler> handler;
    bool singleComponent = false;
    bool connected = false;

    std::vector<Bus> inputBuses;
    std::vector<Bus> outputBuses;
    std::vector<AudioBusBuffers> inputBuffers;
    std::vector<AudioBusBuffers> outputBuffers;
    int32 eventBusCount = 0;

    int auInputChannels = 0;
    int auOutputChannels = 2;
    std::vector<std::vector<float>> auInputScratch;
    std::vector<std::vector<float>> auOutputScratch;
    AudioBufferList *inputList = nullptr;

    double sampleRate = 48000;
    int32 maxFrames = 512;
    std::atomic<bool> prepared {false};
    std::atomic<bool> bypass {false};
    std::atomic<double> latencySeconds {0};

    EventList events {2048};
    ParameterChanges parameterChanges {0};
    ParameterChangeTransfer transfer {0};
    std::vector<ParamID> midiMap;   // [canal * 130 + controlador] → parámetro (o kNoParamId)

    int64 sampleCounter = 0;
    uint32_t lastGeneration = 0;

    // Diagnóstico (lo leen las pruebas automáticas)
    std::atomic<uint64_t> renderCalls {0};
    std::atomic<uint64_t> midiEventsReceived {0};
    std::atomic<int32> lastProcessResult {0};
    std::atomic<float> lastOutputPeak {0};

    ~WSKernel() { terminate(); }

    // MARK: Cargar

    bool load(const WSPluginEntry &entry, std::string &error) {
        name = entry.name;
        auto module = WSLoadModule(entry.path, error);
        if (!module) {
            if (error.empty()) error = "No se pudo cargar el módulo VST3.";
            return false;
        }
        auto uid = VST3::UID::fromString(entry.uid);
        if (!uid) {
            error = "Identificador VST3 inválido.";
            return false;
        }
        auto factory = module->getFactory();
        component = factory.createInstance<IComponent>(*uid);
        if (!component) {
            error = "El plugin no se pudo crear.";
            return false;
        }
        if (component->initialize(WSHostContext()) != kResultOk) {
            component = nullptr;
            error = "El plugin no se pudo inicializar.";
            return false;
        }
        processor = U::cast<IAudioProcessor>(component);
        if (!processor) {
            component->terminate();
            component = nullptr;
            error = "El plugin no procesa audio.";
            return false;
        }
        controller = U::cast<IEditController>(component);
        if (controller) {
            singleComponent = true;
        } else {
            TUID controllerID;
            if (component->getControllerClassId(controllerID) == kResultTrue) {
                controller = factory.createInstance<IEditController>(VST3::UID(controllerID));
                if (controller && controller->initialize(WSHostContext()) != kResultOk) controller = nullptr;
            }
        }
        if (controller) {
            handler = owned(new WSComponentHandler(this));
            controller->setComponentHandler(handler);
            if (!singleComponent) {
                componentConnection = U::cast<IConnectionPoint>(component);
                controllerConnection = U::cast<IConnectionPoint>(controller);
                if (componentConnection && controllerConnection) {
                    componentConnection->connect(controllerConnection);
                    controllerConnection->connect(componentConnection);
                    connected = true;
                }
            }
            // El editor arranca mostrando el estado actual del procesador.
            auto stream = owned(new MemoryStream());
            if (component->getState(stream) == kResultTrue) {
                stream->seek(0, IBStream::kIBSeekSet, nullptr);
                controller->setComponentState(stream);
            }
        }
        setUpBuses();
        return true;
    }

    /// Bus principal en estéreo (entrada solo en efectos); los demás buses quedan como el plugin los define.
    void setUpBuses() {
        int32 inputs = component->getBusCount(kAudio, kInput);
        int32 outputs = component->getBusCount(kAudio, kOutput);
        std::vector<SpeakerArrangement> inArr(std::max<int32>(inputs, 0)), outArr(std::max<int32>(outputs, 0));
        for (int32 i = 0; i < inputs; ++i) processor->getBusArrangement(kInput, i, inArr[i]);
        for (int32 i = 0; i < outputs; ++i) processor->getBusArrangement(kOutput, i, outArr[i]);
        if (inputs > 0) inArr[0] = SpeakerArr::kStereo;
        if (outputs > 0) outArr[0] = SpeakerArr::kStereo;
        processor->setBusArrangements(inputs > 0 ? inArr.data() : nullptr, inputs, outputs > 0 ? outArr.data() : nullptr, outputs);

        inputBuses.assign(std::max<int32>(inputs, 0), Bus());
        outputBuses.assign(std::max<int32>(outputs, 0), Bus());
        for (int32 i = 0; i < inputs; ++i) {
            SpeakerArrangement arr = 0;
            processor->getBusArrangement(kInput, i, arr);
            inputBuses[i].channels = std::min<int32>(SpeakerArr::getChannelCount(arr), 32);
            component->activateBus(kAudio, kInput, i, i == 0);
        }
        for (int32 i = 0; i < outputs; ++i) {
            SpeakerArrangement arr = 0;
            processor->getBusArrangement(kOutput, i, arr);
            outputBuses[i].channels = std::min<int32>(SpeakerArr::getChannelCount(arr), 32);
            component->activateBus(kAudio, kOutput, i, i == 0);
        }
        eventBusCount = component->getBusCount(kEvent, kInput);
        if (eventBusCount > 0) component->activateBus(kEvent, kInput, 0, true);
    }

    // MARK: Preparar / liberar el procesamiento

    bool prepare(double rate, int32 frames, int auIn, int auOut, std::string &error) {
        unprepare();
        sampleRate = rate;
        maxFrames = std::max<int32>(frames, 16);
        auInputChannels = auIn;
        auOutputChannels = std::max(auOut, 1);

        ProcessSetup setup {};
        setup.processMode = kRealtime;
        setup.symbolicSampleSize = kSample32;
        setup.maxSamplesPerBlock = maxFrames;
        setup.sampleRate = rate;
        if (processor->setupProcessing(setup) != kResultOk) {
            error = "El plugin no acepta la frecuencia de muestreo o el tamaño de bloque.";
            return false;
        }

        auto allocate = [this](std::vector<Bus> &buses, std::vector<AudioBusBuffers> &buffers) {
            buffers.assign(buses.size(), AudioBusBuffers());
            for (size_t i = 0; i < buses.size(); ++i) {
                Bus &bus = buses[i];
                bus.scratch.assign(bus.channels, std::vector<float>(maxFrames, 0.f));
                bus.pointers.assign(bus.channels, nullptr);
                for (int32 c = 0; c < bus.channels; ++c) bus.pointers[c] = bus.scratch[c].data();
                buffers[i].numChannels = bus.channels;
                buffers[i].silenceFlags = 0;
                buffers[i].channelBuffers32 = bus.pointers.empty() ? nullptr : bus.pointers.data();
            }
        };
        allocate(inputBuses, inputBuffers);
        allocate(outputBuses, outputBuffers);

        auInputScratch.assign(auInputChannels, std::vector<float>(maxFrames, 0.f));
        auOutputScratch.assign(auOutputChannels, std::vector<float>(maxFrames, 0.f));
        if (inputList) free(inputList);
        inputList = nullptr;
        if (auInputChannels > 0) {
            inputList = (AudioBufferList *)calloc(1, sizeof(AudioBufferList) + sizeof(AudioBuffer) * (auInputChannels - 1));
        }

        int32 parameterCount = controller ? controller->getParameterCount() : 0;
        parameterChanges.setMaxParameters(parameterCount + 256);
        transfer.setMaxParameters(4096);
        buildMIDIMap();

        component->setActive(true);
        processor->setProcessing(true);
        latencySeconds.store(rate > 0 ? double(processor->getLatencySamples()) / rate : 0);
        lastGeneration = gTransport.generation.load() - 1;
        prepared.store(true, std::memory_order_release);
        return true;
    }

    void unprepare() {
        if (!prepared.exchange(false)) return;
        processor->setProcessing(false);
        component->setActive(false);
    }

    /// Controles MIDI (CC, pitch bend, aftertouch) → parámetros del plugin, según el propio plugin.
    void buildMIDIMap() {
        midiMap.assign(16 * 130, kNoParamId);
        IPtr<IMidiMapping> mapping = controller ? U::cast<IMidiMapping>(controller) : nullptr;
        if (!mapping) return;
        for (int16 channel = 0; channel < 16; ++channel) {
            for (int16 cc = 0; cc < 130; ++cc) {
                ParamID id = kNoParamId;
                if (mapping->getMidiControllerAssignment(0, channel, CtrlNumber(cc), id) == kResultTrue) {
                    midiMap[channel * 130 + cc] = id;
                }
            }
        }
    }

    void terminate() {
        // La ventana del plugin tiene que soltar su interfaz ANTES de que el plugin se destruya: si se cerraba
        // después, IPlugView::removed() entraba en un plugin ya terminado y la app se cerraba (Analog Lab V).
        if (NSView *view = editorView) WSDetachEditorView(view);
        editorView = nil;
        unprepare();
        if (connected) {
            componentConnection->disconnect(controllerConnection);
            controllerConnection->disconnect(componentConnection);
            connected = false;
        }
        if (handler) handler->kernel.store(nullptr);
        if (controller) {
            controller->setComponentHandler(nullptr);
            if (!singleComponent) controller->terminate();
        }
        if (component) component->terminate();
        componentConnection = nullptr;
        controllerConnection = nullptr;
        controller = nullptr;
        processor = nullptr;
        component = nullptr;
        handler = nullptr;
        if (inputList) free(inputList);
        inputList = nullptr;
    }

    // MARK: Estado (se guarda con el proyecto)

    NSDictionary *saveState() {
        NSMutableDictionary *state = [NSMutableDictionary dictionary];
        if (!component) return state;
        auto stream = owned(new MemoryStream());
        if (component->getState(stream) == kResultTrue && stream->getSize() > 0) {
            state[@"vst3.component"] = [NSData dataWithBytes:stream->getData() length:(NSUInteger)stream->getSize()];
        }
        if (controller) {
            auto editorStream = owned(new MemoryStream());
            if (controller->getState(editorStream) == kResultTrue && editorStream->getSize() > 0) {
                state[@"vst3.controller"] = [NSData dataWithBytes:editorStream->getData()
                                                           length:(NSUInteger)editorStream->getSize()];
            }
        }
        return state;
    }

    static IPtr<MemoryStream> streamFrom(NSData *data) {
        auto stream = owned(new MemoryStream());
        int32 written = 0;
        stream->write((void *)data.bytes, (int32)data.length, &written);
        stream->seek(0, IBStream::kIBSeekSet, nullptr);
        return stream;
    }

    void restoreState(NSDictionary *state) {
        if (!component) return;
        id componentData = state[@"vst3.component"];
        if ([componentData isKindOfClass:[NSData class]]) {
            component->setState(streamFrom(componentData));
            if (controller) controller->setComponentState(streamFrom(componentData));
        }
        id controllerData = state[@"vst3.controller"];
        if (controller && [controllerData isKindOfClass:[NSData class]]) {
            controller->setState(streamFrom(controllerData));
        }
    }

    NSViewController *makeEditorController();

    // MARK: Audio (hilo de audio en tiempo real: sin memoria nueva ni bloqueos)

    static int32 sampleOffset(AUEventSampleTime time, const AudioTimeStamp *timestamp, AUAudioFrameCount frames) {
        int64_t offset;
        if (time < 0 && time >= AUEventSampleTimeImmediate) {
            offset = time - AUEventSampleTimeImmediate;
        } else {
            offset = time - AUEventSampleTime(timestamp->mSampleTime);
        }
        return (int32)std::clamp<int64_t>(offset, 0, std::max<int64_t>(int64_t(frames) - 1, 0));
    }

    void addMappedChange(int16 channel, int controllerNumber, double value, int32 offset) {
        if (midiMap.empty()) return;
        ParamID id = midiMap[channel * 130 + controllerNumber];
        if (id == kNoParamId) return;
        int32 index = 0;
        if (IParamValueQueue *queue = parameterChanges.addParameterData(id, index)) {
            int32 point = 0;
            queue->addPoint(offset, value, point);
        }
    }

    void addMIDI(const AUMIDIEvent &midi, const AudioTimeStamp *timestamp, AUAudioFrameCount frames) {
        if (midi.length < 1) return;
        uint8_t status = midi.data[0] & 0xF0;
        int16 channel = midi.data[0] & 0x0F;
        uint8_t d1 = midi.length > 1 ? (midi.data[1] & 0x7F) : 0;
        uint8_t d2 = midi.length > 2 ? (midi.data[2] & 0x7F) : 0;
        int32 offset = sampleOffset(midi.eventSampleTime, timestamp, frames);
        Event e {};
        e.busIndex = 0;
        e.sampleOffset = offset;
        e.flags = Event::kIsLive;
        switch (status) {
            case 0x90:
                if (d2 > 0) {
                    e.type = Event::kNoteOnEvent;
                    e.noteOn.channel = channel;
                    e.noteOn.pitch = d1;
                    e.noteOn.velocity = float(d2) / 127.f;
                    e.noteOn.noteId = -1;
                    if (eventBusCount > 0) events.addEvent(e);
                    break;
                }
                [[fallthrough]];
            case 0x80:
                e.type = Event::kNoteOffEvent;
                e.noteOff.channel = channel;
                e.noteOff.pitch = d1;
                e.noteOff.velocity = float(d2) / 127.f;
                e.noteOff.noteId = -1;
                if (eventBusCount > 0) events.addEvent(e);
                break;
            case 0xA0:
                e.type = Event::kPolyPressureEvent;
                e.polyPressure.channel = channel;
                e.polyPressure.pitch = d1;
                e.polyPressure.pressure = float(d2) / 127.f;
                e.polyPressure.noteId = -1;
                if (eventBusCount > 0) events.addEvent(e);
                break;
            case 0xB0:
                addMappedChange(channel, d1, double(d2) / 127.0, offset);
                break;
            case 0xD0:
                addMappedChange(channel, kAfterTouch, double(d1) / 127.0, offset);
                break;
            case 0xE0:
                addMappedChange(channel, kPitchBend, double((d2 << 7) | d1) / 16383.0, offset);
                break;
            default:
                break;
        }
    }

    AUAudioUnitStatus render(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp, AUAudioFrameCount frames,
                             AudioBufferList *output, const AURenderEvent *eventList, AURenderPullInputBlock pullInput) {
        if (int32(frames) > maxFrames) return kAudioUnitErr_TooManyFramesToProcess;
        const size_t bytes = size_t(frames) * sizeof(float);
        for (UInt32 i = 0; i < output->mNumberBuffers; ++i) {
            if (!output->mBuffers[i].mData && !auOutputScratch.empty()) {
                output->mBuffers[i].mData = auOutputScratch[std::min<size_t>(i, auOutputScratch.size() - 1)].data();
            }
            output->mBuffers[i].mDataByteSize = UInt32(bytes);
        }

        // Entrada (solo efectos)
        bool haveInput = false;
        if (!instrument && pullInput && inputList && auInputChannels > 0) {
            inputList->mNumberBuffers = UInt32(auInputChannels);
            for (int c = 0; c < auInputChannels; ++c) {
                inputList->mBuffers[c].mNumberChannels = 1;
                inputList->mBuffers[c].mData = auInputScratch[c].data();
                inputList->mBuffers[c].mDataByteSize = UInt32(bytes);
            }
            AudioUnitRenderActionFlags pullFlags = 0;
            haveInput = pullInput(&pullFlags, timestamp, frames, 0, inputList) == noErr;
        }

        auto passThrough = [&]() {
            for (UInt32 c = 0; c < output->mNumberBuffers; ++c) {
                float *dst = (float *)output->mBuffers[c].mData;
                if (haveInput) {
                    const float *src = (const float *)inputList->mBuffers[std::min<UInt32>(c, inputList->mNumberBuffers - 1)].mData;
                    if (src != dst) std::memcpy(dst, src, bytes);
                } else {
                    std::memset(dst, 0, bytes);
                }
            }
        };
        if (!prepared.load(std::memory_order_acquire) || bypass.load(std::memory_order_relaxed)) {
            passThrough();
            return noErr;
        }

        // Eventos y parámetros
        events.clear();
        parameterChanges.clearQueue();
        transfer.transferChangesTo(parameterChanges);
        for (const AURenderEvent *event = eventList; event; event = event->head.next) {
            if (event->head.eventType == AURenderEventMIDI) {
                addMIDI(event->MIDI, timestamp, frames);
                midiEventsReceived.fetch_add(1, std::memory_order_relaxed);
            }
        }
        renderCalls.fetch_add(1, std::memory_order_relaxed);

        // Contexto: tempo, compás y posición (para delays sincronizados, arpegiadores…)
        uint32_t generation = gTransport.generation.load(std::memory_order_relaxed);
        if (generation != lastGeneration) {
            lastGeneration = generation;
            sampleCounter = int64(gTransport.position.load(std::memory_order_relaxed) * sampleRate);
        }
        const bool playing = gTransport.playing.load(std::memory_order_relaxed);
        const double tempo = gTransport.tempo.load(std::memory_order_relaxed);
        const int numerator = gTransport.numerator.load(std::memory_order_relaxed);
        const int denominator = gTransport.denominator.load(std::memory_order_relaxed);
        ProcessContext context {};
        context.state = ProcessContext::kTempoValid | ProcessContext::kTimeSigValid |
                        ProcessContext::kProjectTimeMusicValid | ProcessContext::kBarPositionValid |
                        (playing ? ProcessContext::kPlaying : 0);
        context.sampleRate = sampleRate;
        context.projectTimeSamples = sampleCounter;
        context.tempo = tempo;
        context.timeSigNumerator = numerator;
        context.timeSigDenominator = denominator;
        context.projectTimeMusic = double(sampleCounter) / sampleRate * tempo / 60.0;
        const double barLength = double(numerator) * 4.0 / double(std::max(denominator, 1));
        context.barPositionMusic = std::floor(context.projectTimeMusic / barLength) * barLength;

        // Buffers: bus principal conectado al motor; los demás, con buffers propios en silencio.
        for (size_t i = 0; i < inputBuses.size(); ++i) {
            Bus &bus = inputBuses[i];
            for (int32 c = 0; c < bus.channels; ++c) {
                if (i == 0 && haveInput) {
                    UInt32 source = std::min<UInt32>(UInt32(c), inputList->mNumberBuffers - 1);
                    bus.pointers[c] = (float *)inputList->mBuffers[source].mData;
                } else {
                    bus.pointers[c] = bus.scratch[c].data();
                    std::memset(bus.pointers[c], 0, bytes);
                }
            }
            inputBuffers[i].numChannels = bus.channels;
            inputBuffers[i].silenceFlags = 0;
            inputBuffers[i].channelBuffers32 = bus.pointers.empty() ? nullptr : bus.pointers.data();
        }
        for (size_t i = 0; i < outputBuses.size(); ++i) {
            Bus &bus = outputBuses[i];
            for (int32 c = 0; c < bus.channels; ++c) {
                if (i == 0 && UInt32(c) < output->mNumberBuffers) {
                    bus.pointers[c] = (float *)output->mBuffers[c].mData;
                } else {
                    bus.pointers[c] = bus.scratch[c].data();
                }
            }
            outputBuffers[i].numChannels = bus.channels;
            outputBuffers[i].silenceFlags = 0;
            outputBuffers[i].channelBuffers32 = bus.pointers.empty() ? nullptr : bus.pointers.data();
        }

        ProcessData data;
        data.processMode = kRealtime;
        data.symbolicSampleSize = kSample32;
        data.numSamples = int32(frames);
        data.numInputs = int32(inputBuffers.size());
        data.numOutputs = int32(outputBuffers.size());
        data.inputs = inputBuffers.empty() ? nullptr : inputBuffers.data();
        data.outputs = outputBuffers.empty() ? nullptr : outputBuffers.data();
        data.inputParameterChanges = &parameterChanges;
        data.outputParameterChanges = nullptr;
        data.inputEvents = eventBusCount > 0 ? &events : nullptr;
        data.outputEvents = nullptr;
        data.processContext = &context;

        tresult result = processor->process(data);
        lastProcessResult.store(result, std::memory_order_relaxed);
        if (result != kResultOk) {
            passThrough();
        } else if (!outputBuses.empty() && outputBuses[0].channels == 1 && output->mNumberBuffers > 1) {
            // Plugin mono: el mismo sonido en los dos canales.
            std::memcpy(output->mBuffers[1].mData, output->mBuffers[0].mData, bytes);
        } else if (outputBuses.empty()) {
            for (UInt32 c = 0; c < output->mNumberBuffers; ++c) std::memset(output->mBuffers[c].mData, 0, bytes);
        }
        if (playing) sampleCounter += frames;
        float peak = 0;
        if (output->mNumberBuffers > 0) {
            const float *samples = (const float *)output->mBuffers[0].mData;
            for (AUAudioFrameCount i = 0; i < frames; ++i) peak = std::max(peak, std::fabs(samples[i]));
        }
        lastOutputPeak.store(std::max(peak, lastOutputPeak.load(std::memory_order_relaxed) * 0.9f), std::memory_order_relaxed);
        return noErr;
    }
};

tresult PLUGIN_API WSComponentHandler::performEdit(ParamID id, ParamValue value) {
    if (WSKernel *k = kernel.load()) k->transfer.addChange(id, value, 0);
    return kResultOk;
}

tresult PLUGIN_API WSComponentHandler::restartComponent(int32 flags) {
    WSKernel *k = kernel.load();
    if (!k) return kResultFalse;
    if ((flags & kLatencyChanged) && k->processor && k->sampleRate > 0) {
        k->latencySeconds.store(double(k->processor->getLatencySamples()) / k->sampleRate);
    }
    if (flags & kMidiCCAssignmentChanged) {
        // Se vuelve a leer al preparar el procesamiento (no se puede cambiar mientras suena).
    }
    return kResultOk;
}

// MARK: - Ventana del editor

@interface WSVST3EditorView : NSView
- (instancetype)initWithPlugView:(IPlugView *)view size:(NSSize)size;
- (void)resizeFromPlugin:(NSSize)size;
- (void)detach;
@property (nonatomic, weak) NSViewController *owner;
@end

@implementation WSVST3EditorView {
    IPtr<IPlugView> _plugView;
    IPtr<WSPlugFrame> _frame;
    BOOL _attached;
    BOOL _resizingFromPlugin;
}

- (instancetype)initWithPlugView:(IPlugView *)view size:(NSSize)size {
    self = [super initWithFrame:NSMakeRect(0, 0, size.width, size.height)];
    if (self) {
        _plugView = view;
        _frame = owned(new WSPlugFrame());
        _frame->container = self;
        // Las interfaces que se pueden agrandar siguen el tamaño de la ventana.
        if (view->canResize() == kResultTrue) self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    }
    return self;
}

- (BOOL)isFlipped {
    return YES;
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    if (self.window && !_attached && _plugView) {
        _plugView->setFrame(_frame);
        if (_plugView->attached((__bridge void *)self, kPlatformTypeNSView) == kResultTrue) {
            _attached = YES;
            ViewRect rect;
            if (_plugView->getSize(&rect) == kResultTrue && rect.getWidth() > 0 && rect.getHeight() > 0) {
                NSSize size = NSMakeSize(rect.getWidth(), rect.getHeight());
                if (!NSEqualSizes(size, self.frame.size)) [self resizeFromPlugin:size];
            }
        }
    } else if (!self.window && _attached) {
        [self detach];
    }
}

- (void)detach {
    if (_plugView) {
        if (_attached) _plugView->removed();
        _plugView->setFrame(nullptr);
    }
    _attached = NO;
    _plugView = nullptr;
}

- (void)resizeFromPlugin:(NSSize)size {
    _resizingFromPlugin = YES;
    [self setFrameSize:size];
    _resizingFromPlugin = NO;
    self.owner.preferredContentSize = size;
}

- (void)setFrameSize:(NSSize)newSize {
    [super setFrameSize:newSize];
    if (_resizingFromPlugin || !_attached || !_plugView || _plugView->canResize() != kResultTrue) return;
    ViewRect rect(0, 0, int32(newSize.width), int32(newSize.height));
    _plugView->checkSizeConstraint(&rect);
    _plugView->onSize(&rect);
}

- (void)dealloc {
    [self detach];
}

@end

static void WSDetachEditorView(NSView *view) {
    if ([view isKindOfClass:[WSVST3EditorView class]]) [(WSVST3EditorView *)view detach];
}

tresult PLUGIN_API WSPlugFrame::resizeView(IPlugView *view, ViewRect *newSize) {
    WSVST3EditorView *editor = (WSVST3EditorView *)container;
    if (!editor || !view || !newSize) return kInvalidArgument;
    [editor resizeFromPlugin:NSMakeSize(newSize->getWidth(), newSize->getHeight())];
    view->onSize(newSize);
    return kResultTrue;
}

NSViewController *WSKernel::makeEditorController() {
    if (!controller) return nil;
    IPtr<IPlugView> view = owned(controller->createView(ViewType::kEditor));
    if (!view || view->isPlatformTypeSupported(kPlatformTypeNSView) != kResultTrue) return nil;
    NSSize size = NSMakeSize(640, 420);
    ViewRect rect;
    if (view->getSize(&rect) == kResultTrue && rect.getWidth() > 0 && rect.getHeight() > 0) {
        size = NSMakeSize(rect.getWidth(), rect.getHeight());
    }
    WSVST3EditorView *editor = [[WSVST3EditorView alloc] initWithPlugView:view size:size];
    NSViewController *viewController = [[NSViewController alloc] init];
    viewController.view = editor;
    viewController.preferredContentSize = size;
    editor.owner = viewController;
    editorView = editor;
    return viewController;
}

// MARK: - Audio Unit que envuelve un VST3

@interface WSVST3AudioUnit : AUAudioUnit
@end

@implementation WSVST3AudioUnit {
    std::shared_ptr<WSKernel> _kernel;
    AUAudioUnitBus *_inputBus;
    AUAudioUnitBus *_outputBus;
    AUAudioUnitBusArray *_inputBusArray;
    AUAudioUnitBusArray *_outputBusArray;
    BOOL _bypassed;
}

- (instancetype)initWithComponentDescription:(AudioComponentDescription)description
                                     options:(AudioComponentInstantiationOptions)options
                                       error:(NSError **)outError {
    self = [super initWithComponentDescription:description options:options error:outError];
    if (!self) return nil;

    WSPluginEntry entry;
    bool found = false;
    {
        std::lock_guard<std::mutex> lock(gRegistryMutex);
        auto it = WSRegistry().find(WSKey(description));
        if (it != WSRegistry().end()) {
            entry = it->second;
            found = true;
        }
    }
    if (!found) {
        if (outError) *outError = WSError(kAudioUnitErr_InvalidProperty, @"Este plugin VST3 no está registrado.");
        return nil;
    }

    auto kernel = std::make_shared<WSKernel>();
    kernel->instrument = description.componentType == kAudioUnitType_MusicDevice;
    __block bool ok = false;
    __block std::string error;
    WSRunOnMain(^{
        ok = kernel->load(entry, error);
    });
    if (!ok) {
        if (outError) {
            *outError = WSError(kAudioUnitErr_FailedInitialization,
                                [NSString stringWithFormat:@"No se pudo cargar %@ (VST3): %@", WSString(entry.name), WSString(error)]);
        }
        return nil;
    }
    _kernel = kernel;

    AVAudioFormat *format = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:48000 channels:2];
    _outputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:nil];
    _outputBus.maximumChannelCount = 2;
    _outputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeOutput busses:@[_outputBus]];
    if (kernel->instrument) {
        _inputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:@[]];
    } else {
        _inputBus = [[AUAudioUnitBus alloc] initWithFormat:format error:nil];
        _inputBus.maximumChannelCount = 2;
        _inputBusArray = [[AUAudioUnitBusArray alloc] initWithAudioUnit:self busType:AUAudioUnitBusTypeInput busses:@[_inputBus]];
    }
    self.maximumFramesToRender = 4096;
    return self;
}

- (void)dealloc {
    std::shared_ptr<WSKernel> kernel = std::move(_kernel);
    if (!kernel) return;
    if ([NSThread isMainThread]) {
        kernel->terminate();
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            kernel->terminate();
        });
    }
}

- (AUAudioUnitBusArray *)inputBusses {
    return _inputBusArray;
}

- (AUAudioUnitBusArray *)outputBusses {
    return _outputBusArray;
}

- (BOOL)allocateRenderResourcesAndReturnError:(NSError **)outError {
    if (![super allocateRenderResourcesAndReturnError:outError]) return NO;
    std::string error;
    int inputs = _inputBus ? int(_inputBus.format.channelCount) : 0;
    int outputs = int(_outputBus.format.channelCount);
    // Se llama desde el hilo que inicia el motor; no se manda al principal para no trabarlo.
    if (!_kernel->prepare(_outputBus.format.sampleRate, int32(self.maximumFramesToRender), inputs, outputs, error)) {
        if (outError) *outError = WSError(kAudioUnitErr_FailedInitialization, WSString(error));
        return NO;
    }
    return YES;
}

- (void)deallocateRenderResources {
    if (_kernel) _kernel->unprepare();
    [super deallocateRenderResources];
}

- (AUInternalRenderBlock)internalRenderBlock {
    WSKernel *kernel = _kernel.get();
    return ^AUAudioUnitStatus(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *timestamp,
                              AUAudioFrameCount frames, NSInteger outputBus, AudioBufferList *output,
                              const AURenderEvent *events, AURenderPullInputBlock pullInput) {
        return kernel->render(flags, timestamp, frames, output, events, pullInput);
    };
}

- (BOOL)canProcessInPlace {
    return NO;
}

- (BOOL)shouldBypassEffect {
    return _bypassed;
}

- (void)setShouldBypassEffect:(BOOL)bypass {
    _bypassed = bypass;
    if (_kernel) _kernel->bypass.store(bypass);
}

- (NSTimeInterval)latency {
    return _kernel ? _kernel->latencySeconds.load() : 0;
}

- (BOOL)providesUserInterface {
    return YES;
}

- (NSDictionary<NSString *, id> *)fullState {
    NSMutableDictionary *state = [([super fullState] ?: @{}) mutableCopy];
    std::shared_ptr<WSKernel> kernel = _kernel;
    __block NSDictionary *saved = nil;
    WSRunOnMain(^{
        saved = kernel->saveState();
    });
    if (saved) [state addEntriesFromDictionary:saved];
    return state;
}

- (void)setFullState:(NSDictionary<NSString *, id> *)fullState {
    [super setFullState:fullState];
    if (!fullState) return;
    std::shared_ptr<WSKernel> kernel = _kernel;
    NSDictionary *state = [fullState copy];
    WSRunOnMain(^{
        kernel->restoreState(state);
    });
}

- (NSDictionary<NSString *, id> *)diagnostics {
    WSKernel *k = _kernel.get();
    if (!k) return @{};
    return @{
        @"prepared": @(k->prepared.load()),
        @"renderCalls": @(k->renderCalls.load()),
        @"midiEvents": @(k->midiEventsReceived.load()),
        @"processResult": @(k->lastProcessResult.load()),
        @"peak": @(k->lastOutputPeak.load()),
        @"eventBuses": @(k->eventBusCount),
        @"outputBuses": @(k->outputBuses.size()),
        @"mainOutChannels": @(k->outputBuses.empty() ? 0 : k->outputBuses[0].channels),
        @"scheduleMIDIBlock": @(self.scheduleMIDIEventBlock != nil),
    };
}

- (void)requestViewControllerWithCompletionHandler:(void (^)(AUViewControllerBase *_Nullable))completionHandler {
    std::shared_ptr<WSKernel> kernel = _kernel;
    dispatch_async(dispatch_get_main_queue(), ^{
        completionHandler(kernel->makeEditorController());
    });
}

@end

// MARK: - API para Swift

@implementation WSVST3Host

+ (NSDictionary<NSString *, id> *)diagnosticsForAudioUnit:(AUAudioUnit *)unit {
    if (![unit isKindOfClass:[WSVST3AudioUnit class]]) return @{};
    return [(WSVST3AudioUnit *)unit diagnostics];
}

+ (NSArray<NSString *> *)modulePaths {
    NSMutableArray *paths = [NSMutableArray array];
    for (const auto &path : VST3::Hosting::Module::getModulePaths()) [paths addObject:WSString(path)];
    return paths;
}

+ (NSArray<NSDictionary<NSString *, id> *> *)scanModuleAtPath:(NSString *)path error:(NSString **)error {
    std::string message;
    auto module = VST3::Hosting::Module::create(path.UTF8String, message);
    if (!module) {
        if (error) *error = message.empty() ? @"No se pudo cargar el módulo." : WSString(message);
        return nil;
    }
    // No descargar el módulo al terminar: algunos plugins se cierran mal en bundleExit.
    static auto *keepAlive = new std::vector<VST3::Hosting::Module::Ptr>();
    keepAlive->push_back(module);
    auto factory = module->getFactory();
    auto factoryInfo = factory.info();
    NSMutableArray *classes = [NSMutableArray array];
    for (const auto &info : factory.classInfos()) {
        if (info.category() != kVstAudioEffectClass) continue;
        std::string subCategories = info.subCategoriesString();
        std::string vendor = info.vendor().empty() ? factoryInfo.vendor() : info.vendor();
        [classes addObject:@{
            @"uid": WSString(info.ID().toString()),
            @"name": WSString(info.name()),
            @"vendor": WSString(vendor),
            @"version": WSString(info.version()),
            @"subCategories": WSString(subCategories),
            @"instrument": @(subCategories.find("Instrument") != std::string::npos),
        }];
    }
    return classes;
}

+ (BOOL)registerPluginAtPath:(NSString *)path
                         uid:(NSString *)uid
                        name:(NSString *)name
                      vendor:(NSString *)vendor
        componentDescription:(AudioComponentDescription)description {
    WSPluginEntry entry {path.UTF8String, uid.UTF8String, name.UTF8String, vendor.UTF8String};
    {
        std::lock_guard<std::mutex> lock(gRegistryMutex);
        auto &registry = WSRegistry();
        auto it = registry.find(WSKey(description));
        if (it != registry.end()) {
            if (it->second.uid != entry.uid) return NO;   // dos plugins con la misma clave: se queda el primero
            it->second = entry;                             // mismo plugin (quizás se movió de carpeta)
            return YES;
        }
        registry[WSKey(description)] = entry;
    }
    [AUAudioUnit registerSubclass:[WSVST3AudioUnit class]
           asComponentDescription:description
                             name:[NSString stringWithFormat:@"%@: %@", vendor, name]
                          version:1];
    return YES;
}

+ (void)setTransportTempo:(double)bpm
                numerator:(int)numerator
              denominator:(int)denominator
                  playing:(BOOL)playing
          positionSeconds:(double)position {
    gTransport.tempo.store(bpm > 0 ? bpm : 120);
    gTransport.numerator.store(std::max(numerator, 1));
    gTransport.denominator.store(std::max(denominator, 1));
    gTransport.position.store(std::max(position, 0.0));
    gTransport.playing.store(playing);
    gTransport.generation.fetch_add(1);
}

@end
