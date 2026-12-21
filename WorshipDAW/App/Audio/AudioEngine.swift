import AVFoundation
import Foundation
import QuartzCore
import Synchronization
import WorshipDAWCore

/// Niveles de picos escritos desde los hilos de audio y leídos por la UI (~30 fps).
final class MeterBank: @unchecked Sendable {
    static let masterID = UUID(uuidString: "00000000-0000-0000-0000-00000000AAAA")!

    private let lock = NSLock()
    private var levels: [UUID: (value: Float, time: Double)] = [:]

    func push(_ value: Float, for id: UUID) {
        let now = CACurrentMediaTime()
        lock.lock()
        levels[id] = (max(Self.decayed(levels[id], at: now), value), now)
        lock.unlock()
    }

    /// Devuelve el nivel actual con una caída suave (release del medidor).
    /// La caída depende del tiempo, no de cuántas vistas lo lean (cabecera y mezclador a la vez).
    func read(_ id: UUID) -> Float {
        let now = CACurrentMediaTime()
        lock.lock()
        defer { lock.unlock() }
        let v = Self.decayed(levels[id], at: now)
        if levels[id] != nil { levels[id] = (v, now) }
        return v
    }

    /// Cae ×0.82 cada 1/30 s (unos −52 dB por segundo).
    private static func decayed(_ entry: (value: Float, time: Double)?, at now: Double) -> Float {
        guard let entry else { return 0 }
        let v = entry.value * Float(pow(0.82, max(0, now - entry.time) * 30))
        return v < 0.000_01 ? 0 : v
    }

    func reset() {
        lock.lock()
        levels.removeAll()
        lock.unlock()
    }
}

/// Un envío a otra pista: un mezclador propio (nivel y panorama del envío) conectado a la entrada de la pista destino.
@MainActor
struct SendNode {
    let mixer: AVAudioMixerNode
    var destinationID: UUID
    /// Entrada del mezclador de entrada del destino (8, 9, …: 0–2 son lo grabado, el monitoreo y el instrumento).
    var destinationBus: AVAudioNodeBus
    var preFader: Bool
}

/// Cadena de una pista: Player → EQ → Inserts (AU/VST3) → Fader → Master, con envíos antes o después del fader.
@MainActor
final class TrackStrip {
    let player = AVAudioPlayerNode()
    /// Suma lo grabado (player) y la entrada en vivo (monitoreo) antes del EQ y los plugins.
    let inMix = AVAudioMixerNode()
    var monitorNode: AVAudioSourceNode?
    let monitorState = MonitorState()
    /// Instrumento virtual (pistas MIDI): entra al bus 2 del mezclador de entrada.
    var instrument: (ref: PluginRef, unit: AVAudioUnit)?
    var isLoadingInstrument = false
    /// Sonido General MIDI ya enviado al instrumento.
    var sentProgram: Int?
    let eq = AVAudioUnitEQ(numberOfBands: 3)
    let fader = AVAudioMixerNode()
    var inserts: [(ref: PluginRef, unit: AVAudioUnit)] = []
    var isLoadingInserts = false
    var needsInsertResync = false
    /// Envíos a otras pistas, por id del envío.
    var sends: [UUID: SendNode] = [:]

    /// Último nodo antes del fader (de ahí salen los envíos "antes del fader").
    var preFaderNode: AVAudioNode { inserts.last?.unit ?? eq }

    /// Nodos en orden de señal, del player al fader.
    var chain: [AVAudioNode] {
        var nodes: [AVAudioNode] = [player, inMix, eq]
        for insert in inserts { nodes.append(insert.unit) }
        nodes.append(fader)
        return nodes
    }

    var allNodes: [AVAudioNode] {
        var nodes = chain
        if let monitorNode { nodes.append(monitorNode) }
        if let instrument { nodes.append(instrument.unit) }
        nodes.append(contentsOf: sends.values.map(\.mixer))
        return nodes
    }

    init() {
        let low = eq.bands[0]
        low.filterType = .lowShelf
        low.frequency = 100
        low.bypass = false
        let mid = eq.bands[1]
        mid.filterType = .parametric
        mid.frequency = 1_000
        mid.bandwidth = 1.2
        mid.bypass = false
        let high = eq.bands[2]
        high.filterType = .highShelf
        high.frequency = 8_000
        high.bypass = false
    }
}

enum EngineError: LocalizedError {
    case noInput
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .noInput: tr("No se encontró una entrada de audio (micrófono o interfaz).")
        case .exportFailed(let reason): String(format: tr("No se pudo exportar: %@"), tr(reason))
        }
    }
}

@MainActor
final class AudioEngine {
    let engine = AVAudioEngine()
    let format: AVAudioFormat
    let meters = MeterBank()

    private(set) var strips: [UUID: TrackStrip] = [:]
    /// Salida general: mezcla de pistas → plugins del master → fader master → salida.
    private let masterBus = AVAudioMixerNode()
    private(set) var masterInserts: [(ref: PluginRef, unit: AVAudioUnit)] = []
    private var isLoadingMasterInserts = false
    private var needsMasterResync = false
    private let clickPlayer = AVAudioPlayerNode()
    private let clickBus = AVAudioMixerNode()
    private var clickBuffer: (key: Timeline, buffer: AVAudioPCMBuffer)?

    private var projectURL: URL?
    private var latestProject: Project?
    private var startPosition: TimeInterval = 0
    private(set) var isPlaying = false
    /// Exportando (render sin conexión): los avisos de cambio de dispositivo se ignoran mientras tanto.
    private var isExporting = false

    private var inputPrepared = false
    private var recordingFile: AVAudioFile?
    private var captureClock: CaptureClock?
    private var playStartHostTime: UInt64 = 0
    private(set) var playStartPosition: TimeInterval = 0

    // Monitoreo de entrada
    private let midiScheduler = MIDIPlaybackScheduler()
    /// Automatización de volumen: mueve el fader de cada pista mientras suena.
    private let automation = VolumeAutomationDriver()
    /// Pistas de instrumento que reciben lo que tocas en vivo.
    private var liveMIDITrackIDs: [UUID] = []

    private var inputRing: InputRing?
    private var sinkNode: AVAudioSinkNode?
    private var monitorFormat: AVAudioFormat?
    private var configObserver: NSObjectProtocol?

    var onError: ((String) -> Void)?
    let settings: AudioSettings

    init(sampleRate: Double = 48_000, settings: AudioSettings) {
        self.settings = settings
        format = AudioFormats.project(sampleRate: sampleRate)
        engine.attach(clickPlayer)
        engine.attach(clickBus)
        engine.connect(clickPlayer, to: clickBus, format: format)
        engine.connect(clickBus, to: engine.mainMixerNode, format: format)
        engine.attach(masterBus)
        connectMasterChain()
        connectMasterOutput()
        // Cada bloque de audio marca la hora para los plugins que siguen el tempo (HostSync).
        _ = engine.mainMixerNode.auAudioUnit.token(byAddingRenderObserver: Self.hostSyncObserver())
        // El medidor del master mide lo que sale (después de los plugins y el fader master).
        masterBus.installTap(onBus: 0, bufferSize: 1024, format: nil,
                             block: Self.meterTap(meters, id: MeterBank.masterID))
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Cambió el dispositivo de salida (auriculares, interfaz…): reiniciar.
                // Durante una exportación (render sin conexión) no se toca nada: al terminar se reconecta sola.
                guard let self, !self.engine.isInManualRenderingMode, !self.isExporting else { return }
                let wasPlaying = self.isPlaying
                let position = self.currentPosition
                self.isPlaying = false
                _ = self.guarded("reconectar la salida de audio") { self.connectMasterOutput() }
                try? self.start()
                if wasPlaying, let project = self.latestProject {
                    self.play(project: project, from: position)
                }
            }
        }
    }

    // MARK: - Ciclo de vida

    func start() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default,
                                options: [.defaultToSpeaker, .allowBluetoothA2DP, .mixWithOthers])
        try session.setActive(true)
        #endif
        if !engine.isRunning {
            settings.apply(to: engine, inputEnabled: inputPrepared)
            if inputPrepared { settings.applyInput(to: engine) }
            engine.prepare()
            try engine.start()
            reportLatency()
            attachHostSyncToAllPlugins()
        }
    }

    /// Mensaje claro cuando no arranca el audio (en vez de "error -10875").
    static func describeStartError(_ error: Error) -> String {
        let code = (error as NSError).code
        if code == -10875 || code == -10851 {
            return tr("No se pudo abrir el audio: la entrada y la salida elegidas no funcionan juntas. En Preferencias › Audio elige la misma interfaz para entrada y salida (o \"Predeterminada\").")
        }
        return String(format: tr("No se pudo iniciar el audio: %@"), error.localizedDescription)
    }

    /// Latencia que reporta el dispositivo (para mostrarla y compensar la grabación).
    private func reportLatency() {
        let output = engine.outputNode.presentationLatency
        let input = inputPrepared ? engine.inputNode.presentationLatency : 0
        settings.reportedRoundTrip = input + output
    }

    /// Segundos a compensar al colocar una grabación.
    var recordingLatency: TimeInterval {
        let reported = settings.useReportedLatency
            ? engine.inputNode.presentationLatency + engine.outputNode.presentationLatency : 0
        return reported + settings.manualLatencyOffsetMs / 1000
    }

    /// Vuelve a abrir el dispositivo con la configuración actual (Preferencias › Audio).
    func reconfigure() {
        let wasPlaying = isPlaying
        let position = currentPosition
        stop()
        engine.stop()
        settings.apply(to: engine, inputEnabled: inputPrepared)
        if inputPrepared { settings.applyInput(to: engine) }
        connectMasterOutput()
        do {
            engine.prepare()
            try engine.start()
            reportLatency()
            attachHostSyncToAllPlugins()
        } catch {
            onError?(String(format: tr("No se pudo iniciar el dispositivo de audio: %@"), "\(error.localizedDescription)"))
            return
        }
        if wasPlaying, let project = latestProject { play(project: project, from: position) }
    }

    func shutdown() {
        automation.stop()
        stop()
        LiveMIDIRouter.shared.setTargets([])
        engine.stop()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
    }

    // MARK: - Sincronizar el grafo con el proyecto

    func sync(project: Project, projectURL: URL) {
        self.projectURL = projectURL
        latestProject = project
        let ids = Set(project.tracks.map(\.id))

        for (id, strip) in strips where !ids.contains(id) {
            automation.set(id, lane: nil)
            strip.player.stop()
            strip.fader.removeTap(onBus: 0)
            for node in strip.allNodes {
                engine.disconnectNodeOutput(node)
                engine.detach(node)
            }
            strips[id] = nil
        }

        for track in project.tracks {
            let strip: TrackStrip
            if let existing = strips[track.id] {
                strip = existing
            } else {
                strip = TrackStrip()
                engine.attach(strip.player)
                engine.attach(strip.inMix)
                engine.attach(strip.eq)
                engine.attach(strip.fader)
                rebuildChain(strip)
                strip.fader.installTap(onBus: 0, bufferSize: 1024, format: nil,
                                       block: Self.meterTap(meters, id: track.id))
                strips[track.id] = strip
            }
            apply(track: track, audible: project.isAudible(track), to: strip)
            syncInserts(trackID: track.id)
            syncInstrument(track: track, strip: strip)
            sendProgramIfNeeded(track: track, strip: strip)
        }
        syncSends(project)
        syncMasterInserts()

        clickBus.outputVolume = project.isClickEnabled ? Decibels.toLinear(project.clickVolumeDB) : 0
        updateHostSync(project)
        engine.mainMixerNode.outputVolume = 1
        masterBus.outputVolume = Decibels.toLinear(project.masterVolumeDB)
        for insert in masterInserts {
            if let ref = project.masterInserts.first(where: { $0.id == insert.ref.id }) {
                insert.unit.auAudioUnit.shouldBypassEffect = ref.isBypassed || project.masterFXBypassed
            }
        }
        updateMonitoring()
    }

    // MARK: - Tempo y posición para los plugins

    private func updateHostSync(_ project: Project) {
        HostSync.shared.update(tempo: project.bpm, beatsPerBar: project.beatsPerBar, sampleRate: format.sampleRate,
                               loop: LoopRegionValues(start: project.loop.start, end: project.loop.end,
                                                      isEnabled: project.loop.isEnabled))
    }

    /// Tempo y posición de la canción para todos los plugins cargados (ver HostSync).
    func attachHostSyncToAllPlugins() {
        for strip in strips.values {
            for insert in strip.inserts { HostSync.shared.attach(to: insert.unit) }
            if let instrument = strip.instrument { HostSync.shared.attach(to: instrument.unit) }
        }
        for insert in masterInserts { HostSync.shared.attach(to: insert.unit) }
    }

    /// El tempo cambió: los plugins (AU y VST3) reciben el nuevo.
    func tempoChanged(_ project: Project) {
        latestProject = project
        updateHostSync(project)
        #if os(macOS)
        WSVST3Host.setTransportTempo(project.bpm, numerator: Int32(project.beatsPerBar), denominator: 4,
                                     playing: isPlaying, positionSeconds: max(0, currentPosition))
        #endif
    }

    /// El cursor se movió con el transporte detenido: los plugins se ubican ahí.
    func locate(_ position: TimeInterval) {
        guard !isPlaying else { return }
        startPosition = position
        HostSync.shared.locate(position)
        automation.apply(at: position)
        #if os(macOS)
        if let project = latestProject {
            WSVST3Host.setTransportTempo(project.bpm, numerator: Int32(project.beatsPerBar), denominator: 4,
                                         playing: false, positionSeconds: max(0, position))
        }
        #endif
    }

    // MARK: - Master: plugins de la salida general

    /// mezcla de pistas → plugins del master → fader master. Se puede cambiar mientras suena;
    /// la conexión del fader master a la salida no se toca (AVAudioEngine no lo permite en marcha).
    private func connectMasterChain() {
        let nodes: [AVAudioNode] = [engine.mainMixerNode] + masterInserts.map(\.unit) + [masterBus]
        guarded("conectar los plugins del master") {
            for node in nodes.dropLast() { engine.disconnectNodeOutput(node) }
            for (a, b) in zip(nodes, nodes.dropFirst()) { engine.connect(a, to: b, format: format) }
        }
    }

    /// Ejecuta cambios del grafo de audio atrapando las excepciones de AVAudioEngine (no deben cruzar Swift).
    @discardableResult
    func guarded(_ what: String, _ change: () -> Void) -> Bool {
        do {
            try WSExceptionCatcher.perform(change)
            return true
        } catch {
            NSLog("[AudioEngine] no se pudo %@: %@", what, error.localizedDescription)
            onError?(String(format: tr("No se pudo %@: %@"), tr(what), error.localizedDescription))
            return false
        }
    }

    /// Conecta el fader master a la salida con el formato del dispositivo (o el del render offline al exportar).
    /// Solo con el motor detenido.
    func connectMasterOutput() {
        // AVAudioEngine no permite desconectar la salida en marcha (ni en un render sin conexión).
        if engine.isRunning { engine.stop() }
        engine.disconnectNodeOutput(masterBus)
        var output: AVAudioFormat?
        if engine.isInManualRenderingMode {
            output = engine.manualRenderingFormat
        } else {
            let hardware = engine.outputNode.outputFormat(forBus: 0)
            if hardware.sampleRate > 0, hardware.channelCount > 0 { output = hardware }
        }
        engine.connect(masterBus, to: engine.outputNode, format: output)
    }

    /// Carga o descarga los plugins del master para que coincidan con el proyecto.
    private func syncMasterInserts() {
        guard let project = latestProject else { return }
        if masterInserts.map(\.ref.id) == project.masterInserts.map(\.id) { return }
        if isLoadingMasterInserts {
            needsMasterResync = true
            return
        }
        isLoadingMasterInserts = true
        Task { @MainActor in
            var loaded: [(ref: PluginRef, unit: AVAudioUnit)] = []
            for ref in project.masterInserts {
                if let existing = masterInserts.first(where: { $0.ref.id == ref.id }) {
                    loaded.append((ref, existing.unit))
                    continue
                }
                do {
                    loaded.append((ref, try await PluginCatalog.instantiate(ref)))
                } catch {
                    onError?(error.localizedDescription)
                }
            }
            for node in [engine.mainMixerNode] + masterInserts.map(\.unit) { engine.disconnectNodeOutput(node) }
            for old in masterInserts where !loaded.contains(where: { $0.ref.id == old.ref.id }) {
                engine.detach(old.unit)
            }
            for new in loaded where new.unit.engine == nil { engine.attach(new.unit) }
            masterInserts = loaded
            connectMasterChain()
            for insert in loaded { HostSync.shared.attach(to: insert.unit) }
            let masterOff = latestProject?.masterFXBypassed ?? false
            for insert in masterInserts {
                let ref = latestProject?.masterInserts.first { $0.id == insert.ref.id } ?? insert.ref
                insert.unit.auAudioUnit.shouldBypassEffect = ref.isBypassed || masterOff
            }
            isLoadingMasterInserts = false
            if needsMasterResync {
                needsMasterResync = false
                syncMasterInserts()
            }
        }
    }

    // MARK: - Envíos entre pistas (sends / buses)

    /// Crea o quita los mezcladores de envío y actualiza sus niveles; si cambió el ruteo, reconecta.
    private func syncSends(_ project: Project) {
        var changed = false
        for track in project.tracks {
            guard let strip = strips[track.id] else { continue }
            let wanted = track.sends.filter { $0.destinationID != track.id && strips[$0.destinationID] != nil }
            for (id, node) in strip.sends where !wanted.contains(where: { $0.id == id && $0.destinationID == node.destinationID }) {
                engine.disconnectNodeOutput(node.mixer)
                engine.detach(node.mixer)
                strip.sends[id] = nil
                changed = true
            }
            for send in wanted {
                if strip.sends[send.id] == nil {
                    let mixer = AVAudioMixerNode()
                    engine.attach(mixer)
                    strip.sends[send.id] = SendNode(mixer: mixer, destinationID: send.destinationID,
                                                    destinationBus: 0, preFader: send.isPreFader)
                    changed = true
                } else if strip.sends[send.id]?.preFader != send.isPreFader {
                    strip.sends[send.id]?.preFader = send.isPreFader
                    changed = true
                }
                if let node = strip.sends[send.id] {
                    node.mixer.outputVolume = project.isSendAudible(send, from: track) ? Decibels.toLinear(send.volumeDB) : 0
                    node.mixer.pan = Float(max(-1, min(1, send.pan)))
                }
            }
        }
        if changed { rewireOutputs() }
    }

    /// Reparte las entradas de cada destino y reconecta las salidas de todas las pistas.
    private func rewireOutputs() {
        var nextBus: [UUID: AVAudioNodeBus] = [:]
        for strip in strips.values {
            for (id, node) in strip.sends {
                let bus = nextBus[node.destinationID, default: 8]
                nextBus[node.destinationID] = bus + 1
                strip.sends[id]?.destinationBus = bus
            }
        }
        for strip in strips.values { connectOutputs(strip) }
    }

    /// Salidas de una pista: antes del fader → [fader, envíos pre]; fader → [master, envíos post].
    private func connectOutputs(_ strip: TrackStrip) {
        guarded("conectar la salida y los envíos de la pista") {
            let pre = strip.preFaderNode
            var prePoints = [AVAudioConnectionPoint(node: strip.fader, bus: 0)]
            engine.disconnectNodeOutput(pre)
            engine.disconnectNodeOutput(strip.fader)
            var postPoints = [AVAudioConnectionPoint(node: engine.mainMixerNode, bus: engine.mainMixerNode.nextAvailableInputBus)]
            for node in strip.sends.values {
                engine.disconnectNodeOutput(node.mixer)
                let point = AVAudioConnectionPoint(node: node.mixer, bus: 0)
                if node.preFader { prePoints.append(point) } else { postPoints.append(point) }
            }
            engine.connect(pre, to: prePoints, fromBus: 0, format: format)
            engine.connect(strip.fader, to: postPoints, fromBus: 0, format: format)
            for node in strip.sends.values {
                guard let destination = strips[node.destinationID] else { continue }
                engine.connect(node.mixer, to: destination.inMix, fromBus: 0, toBus: node.destinationBus, format: format)
            }
        }
    }

    private func apply(track: Track, audible: Bool, to strip: TrackStrip) {
        let base = audible ? Decibels.toLinear(track.volumeDB) : 0
        if track.volumeEnvelope.isAffectingSound {
            automation.set(track.id, lane: .init(mixer: strip.fader, base: base, envelope: track.volumeEnvelope))
            strip.fader.outputVolume = base * track.volumeEnvelope.gain(at: automationPosition)
        } else {
            automation.set(track.id, lane: nil)
            strip.fader.outputVolume = base
        }
        strip.fader.pan = Float(max(-1, min(1, track.pan)))
        strip.eq.bypass = !track.eq.isEnabled || track.eq.isFlat
        strip.eq.bands[0].gain = Float(track.eq.lowGain)
        strip.eq.bands[1].gain = Float(track.eq.midGain)
        strip.eq.bands[2].gain = Float(track.eq.highGain)
        for insert in strip.inserts {
            if let ref = track.inserts.first(where: { $0.id == insert.ref.id }) {
                insert.unit.auAudioUnit.shouldBypassEffect = !track.isInsertActive(ref)
            }
        }
    }

    private func rebuildChain(_ strip: TrackStrip) {
        let nodes = Array(strip.chain.dropLast())   // del player al último insert (el fader va aparte)
        guarded("conectar los plugins de la pista") {
            for node in nodes {
                engine.disconnectNodeOutput(node)
            }
            for (a, b) in zip(nodes, nodes.dropFirst()) {
                if b === strip.inMix {
                    // Bus 0 = lo grabado; bus 1 = monitoreo de entrada.
                    engine.connect(a, to: b, fromBus: 0, toBus: 0, format: format)
                } else {
                    engine.connect(a, to: b, format: format)
                }
            }
        }
        connectOutputs(strip)
    }

    // MARK: - Monitoreo de entrada (escucharte con EQ y plugins mientras grabas)

    /// Activa o desactiva el monitoreo de cada pista según su modo, si está armada y el transporte.
    func updateMonitoring() {
        guard let project = latestProject, !isSettingUpMonitoring else { return }
        var wanted: [(TrackStrip, Track)] = []
        for track in project.tracks {
            guard let strip = strips[track.id] else { continue }
            let on = track.input != .off
                && track.monitor.isMonitoring(armed: track.isArmed, playing: isPlaying, recording: isRecording)
            if on { wanted.append((strip, track)) } else { strip.monitorState.isActive.store(false, ordering: .relaxed) }
        }
        guard !wanted.isEmpty else { return }
        if inputRing == nil {
            isSettingUpMonitoring = true
            defer { isSettingUpMonitoring = false }
            do {
                try setUpMonitoringGraph()
                monitoringFailed = false
            } catch {
                monitoringFailed = true
                onError?(error.localizedDescription)
                return
            }
        }
        guard let ring = inputRing, let monitorFormat else { return }
        for (strip, track) in wanted {
            if strip.monitorNode == nil {
                let node = InputMonitor.makeSourceNode(ring: ring, state: strip.monitorState, format: monitorFormat)
                engine.attach(node)
                guard guarded("conectar el monitoreo de entrada", {
                    engine.connect(node, to: strip.inMix, fromBus: 0, toBus: 1, format: monitorFormat)
                }) else {
                    engine.detach(node)
                    continue
                }
                strip.monitorNode = node
            }
            let map = track.input.channelMap ?? [0, 0]
            strip.monitorState.leftChannel.store(map[0], ordering: .relaxed)
            strip.monitorState.rightChannel.store(map[1], ordering: .relaxed)
            strip.monitorState.isActive.store(true, ordering: .relaxed)
        }
    }

    /// Evita volver a entrar mientras se abre la entrada (abrirla detiene y reinicia el motor).
    private var isSettingUpMonitoring = false

    /// La última vez que se intentó abrir la entrada para monitorear, falló.
    private(set) var monitoringFailed = false

    /// ¿Se está escuchando la entrada en esta pista (a través de su EQ y plugins)? Para las pruebas.
    func isMonitoringInput(trackID: UUID) -> Bool {
        guard let strip = strips[trackID], let node = strip.monitorNode,
              strip.monitorState.isActive.load(ordering: .relaxed) else { return false }
        return engine.inputConnectionPoint(for: strip.inMix, inputBus: 1)?.node === node
    }

    private func setUpMonitoringGraph() throws {
        try prepareInput()
        let inFormat = engine.inputNode.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw EngineError.noInput }
        let ring = InputRing(channels: Int(inFormat.channelCount))
        let sink = InputMonitor.makeSinkNode(ring: ring)
        let wasRunning = engine.isRunning
        engine.stop()
        engine.attach(sink)
        guard guarded("abrir la entrada de audio", { engine.connect(engine.inputNode, to: sink, format: inFormat) }) else {
            engine.detach(sink)
            if wasRunning { try? start() }
            throw EngineError.noInput
        }
        inputRing = ring
        sinkNode = sink
        monitorFormat = AVAudioFormat(standardFormatWithSampleRate: inFormat.sampleRate, channels: 2)
        if wasRunning {
            engine.prepare()
            try engine.start()
            attachHostSyncToAllPlugins()
        }
    }

    /// Carga/descarga Audio Units para que coincidan con `track.inserts`.
    private func syncInserts(trackID: UUID) {
        guard let strip = strips[trackID],
              let track = latestProject?.tracks.first(where: { $0.id == trackID }) else { return }
        if strip.inserts.map(\.ref.id) == track.inserts.map(\.id) { return }
        if strip.isLoadingInserts {
            strip.needsInsertResync = true
            return
        }
        strip.isLoadingInserts = true
        Task { @MainActor in
            var loaded: [(ref: PluginRef, unit: AVAudioUnit)] = []
            for ref in track.inserts {
                if let existing = strip.inserts.first(where: { $0.ref.id == ref.id }) {
                    loaded.append((ref, existing.unit))
                    continue
                }
                do {
                    let unit = try await PluginCatalog.instantiate(ref, onSendBus: track.role == .bus)
                    loaded.append((ref, unit))
                } catch {
                    onError?(error.localizedDescription)
                }
            }
            // Desconectar la cadena vieja.
            for node in strip.chain.dropLast() {
                engine.disconnectNodeOutput(node)
            }
            for old in strip.inserts where !loaded.contains(where: { $0.ref.id == old.ref.id }) {
                engine.detach(old.unit)
            }
            for new in loaded where new.unit.engine == nil {
                engine.attach(new.unit)
            }
            strip.inserts = loaded
            rebuildChain(strip)
            for insert in loaded { HostSync.shared.attach(to: insert.unit) }
            // prendido / apagado según el estado actual (el plugin y la cadena de la pista)
            if let now = latestProject?.tracks.first(where: { $0.id == trackID }) {
                for insert in loaded {
                    let ref = now.inserts.first { $0.id == insert.ref.id } ?? insert.ref
                    insert.unit.auAudioUnit.shouldBypassEffect = !now.isInsertActive(ref)
                }
            }
            strip.isLoadingInserts = false
            if strip.needsInsertResync {
                strip.needsInsertResync = false
                syncInserts(trackID: trackID)
            }
        }
    }

    func pluginUnit(trackID: UUID, pluginID: UUID) -> AVAudioUnit? {
        if trackID == MeterBank.masterID { return masterInserts.first { $0.ref.id == pluginID }?.unit }
        if let instrument = strips[trackID]?.instrument, instrument.ref.id == pluginID { return instrument.unit }
        return strips[trackID]?.inserts.first { $0.ref.id == pluginID }?.unit
    }

    // MARK: - Instrumentos (pistas MIDI)

    private func syncInstrument(track: Track, strip: TrackStrip) {
        let wanted = track.isInstrument ? track.instrument : nil
        if strip.instrument?.ref.id == wanted?.id { return }
        if let old = strip.instrument {
            engine.disconnectNodeOutput(old.unit)
            engine.detach(old.unit)
            strip.instrument = nil
            refreshLiveMIDITargets()
        }
        guard let ref = wanted, !strip.isLoadingInstrument else { return }
        strip.isLoadingInstrument = true
        Task { @MainActor in
            do {
                let unit = try await PluginCatalog.instantiate(ref)
                // ¿Sigue siendo el instrumento elegido después de cargar?
                if let current = latestProject?.tracks.first(where: { $0.id == track.id }),
                   current.instrument?.id == ref.id, strips[track.id] === strip {
                    engine.attach(unit)
                    engine.connect(unit, to: strip.inMix, fromBus: 0, toBus: 2, format: format)
                    strip.instrument = (ref, unit)
                    strip.sentProgram = nil
                    HostSync.shared.attach(to: unit)
                    refreshLiveMIDITargets()
                    sendProgramIfNeeded(track: current, strip: strip)
                    // Si ya estaba sonando, que sus notas se sumen desde ahí (si no, la pista quedaba muda hasta el próximo Play).
                    if isPlaying, recordingFile == nil, let project = latestProject,
                       project.tracks.first(where: { $0.id == track.id })?.midiClips.isEmpty == false {
                        play(project: project, from: currentPosition)
                    }
                }
            } catch {
                onError?(error.localizedDescription)
            }
            strip.isLoadingInstrument = false
            guard strips[track.id] === strip else { return }
            // Si mientras cargaba se eligió otro instrumento, cargar ese (sin reintentar uno que falló).
            if let current = latestProject?.tracks.first(where: { $0.id == track.id }),
               current.instrument?.id != ref.id {
                syncInstrument(track: current, strip: strip)
            }
        }
    }

    /// Elige el sonido General MIDI de la pista en su instrumento (en todos los canales, menos el 10 de la batería).
    private func sendProgramIfNeeded(track: Track, strip: TrackStrip) {
        guard let program = track.midiProgram, strip.sentProgram != program,
              let block = strip.instrument?.unit.auAudioUnit.scheduleMIDIEventBlock else { return }
        for channel in 0..<16 where channel != 9 {
            RawMIDI(status: 0xC0 | UInt8(channel), data1: UInt8(clamping: max(0, min(127, program))), data2: 0)
                .send(to: block, at: AUEventSampleTimeImmediate)
        }
        strip.sentProgram = program
    }

    /// Hace sonar una nota corta en el instrumento de la pista (al hacer clic en el piano roll).
    func previewNote(trackID: UUID, pitch: Int, velocity: Int = 100, length: TimeInterval = 0.35) {
        guard let block = strips[trackID]?.instrument?.unit.auAudioUnit.scheduleMIDIEventBlock else { return }
        let p = UInt8(clamping: max(0, min(127, pitch)))
        RawMIDI(status: 0x90, data1: p, data2: UInt8(clamping: max(1, min(127, velocity))))
            .send(to: block, at: AUEventSampleTimeImmediate)
        DispatchQueue.main.asyncAfter(deadline: .now() + length) {
            RawMIDI(status: 0x80, data1: p, data2: 0).send(to: block, at: AUEventSampleTimeImmediate)
        }
    }

    /// Qué pistas de instrumento suenan con tu teclado: las armadas o, si no hay, la seleccionada.
    func setLiveMIDITracks(_ ids: [UUID]) {
        liveMIDITrackIDs = ids
        refreshLiveMIDITargets()
    }

    private func refreshLiveMIDITargets() {
        let blocks = liveMIDITrackIDs.compactMap { strips[$0]?.instrument?.unit.auAudioUnit.scheduleMIDIEventBlock }
        LiveMIDIRouter.shared.setTargets(blocks)
    }

    private func midiEvents(project: Project, from position: TimeInterval) -> [MIDIPlaybackScheduler.Event] {
        var events: [MIDIPlaybackScheduler.Event] = []
        for track in project.tracks where track.isInstrument {
            guard let block = strips[track.id]?.instrument?.unit.auAudioUnit.scheduleMIDIEventBlock else { continue }
            for clip in track.midiClips where clip.end > position {
                for e in MIDIRecording.playbackEvents(for: clip, from: position) {
                    events.append(.init(time: e.time, message: RawMIDI(status: e.status, data1: e.data1, data2: e.data2),
                                        target: block))
                }
            }
        }
        return events
    }

    /// Latencia de salida: se descuenta al grabar MIDI (tocas sobre lo que escuchas).
    var outputLatency: TimeInterval { engine.outputNode.presentationLatency }

    /// Convierte una hora del reloj (host time) en posición de la línea de tiempo de la reproducción actual.
    ///
    /// Usa el reloj del audio (el último bloque que se procesó), no la hora en que se pidió reproducir:
    /// si el dispositivo tarda en arrancar (otra app usando la interfaz, la interfaz despertando), las notas
    /// grabadas quedan igual alineadas con lo que se escuchó.
    func timelinePosition(forHostTime host: UInt64) -> TimeInterval {
        if isPlaying, let nodeTime = clickPlayer.lastRenderTime, nodeTime.isHostTimeValid, nodeTime.isSampleTimeValid,
           let playerTime = clickPlayer.playerTime(forNodeTime: nodeTime), playerTime.sampleRate > 0 {
            let rendered = startPosition + Double(playerTime.sampleTime) / playerTime.sampleRate
            return rendered + AVAudioTime.seconds(forHostTime: host) - AVAudioTime.seconds(forHostTime: nodeTime.hostTime)
        }
        return playStartPosition + AVAudioTime.seconds(forHostTime: host) - AVAudioTime.seconds(forHostTime: playStartHostTime)
    }

    /// Captura el estado actual de todos los plugins cargados para guardarlo en el proyecto.
    func pluginStates() -> [UUID: Data] {
        var states: [UUID: Data] = [:]
        for strip in strips.values {
            for insert in strip.inserts {
                if let data = PluginCatalog.serializedState(of: insert.unit) {
                    states[insert.ref.id] = data
                }
            }
            // También el instrumento de las pistas MIDI (su preset y ajustes).
            if let instrument = strip.instrument, let data = PluginCatalog.serializedState(of: instrument.unit) {
                states[instrument.ref.id] = data
            }
        }
        for insert in masterInserts {
            if let data = PluginCatalog.serializedState(of: insert.unit) { states[insert.ref.id] = data }
        }
        return states
    }

    // MARK: - Transporte

    /// Posición para la automatización: la del bloque de audio en curso al sonar, el cursor detenido.
    private var automationPosition: TimeInterval {
        isPlaying ? HostSync.shared.position() : startPosition
    }

    var currentPosition: TimeInterval {
        guard isPlaying,
              let nodeTime = clickPlayer.lastRenderTime,
              let playerTime = clickPlayer.playerTime(forNodeTime: nodeTime) else { return startPosition }
        return startPosition + max(0, Double(playerTime.sampleTime) / playerTime.sampleRate)
    }

    func play(project: Project, from position: TimeInterval) {
        latestProject = project
        stopPlayers()
        do { try start() } catch {
            onError?(Self.describeStartError(error))
            return
        }
        schedule(project: project, from: position)
        let startHost = mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.06)
        let startTime = AVAudioTime(hostTime: startHost)
        for strip in strips.values { strip.player.play(at: startTime) }
        clickPlayer.play(at: startTime)
        startPosition = position
        playStartPosition = position
        playStartHostTime = startHost
        isPlaying = true
        updateHostSync(project)
        HostSync.shared.play(from: position, hostTime: startHost)
        automation.apply(at: position)
        automation.start()
        #if os(macOS)
        WSVST3Host.setTransportTempo(project.bpm, numerator: Int32(project.beatsPerBar), denominator: 4,
                                     playing: true, positionSeconds: max(0, position))
        #endif
        midiScheduler.start(events: midiEvents(project: project, from: position), startHostTime: startHost,
                            playFrom: position, sampleRate: format.sampleRate)
        refreshLiveMIDITargets()
        updateMonitoring()
    }

    func stop() {
        if isPlaying { startPosition = currentPosition }
        automation.stop()
        midiScheduler.stop()
        stopPlayers()
        isPlaying = false
        HostSync.shared.stop(at: max(0, startPosition))
        #if os(macOS)
        if let project = latestProject {
            WSVST3Host.setTransportTempo(project.bpm, numerator: Int32(project.beatsPerBar), denominator: 4,
                                         playing: false, positionSeconds: max(0, startPosition))
        }
        #endif
        updateMonitoring()
    }

    private func stopPlayers() {
        for strip in strips.values { strip.player.stop() }
        clickPlayer.stop()
    }

    private func schedule(project: Project, from position: TimeInterval, includeClick: Bool = true) {
        guard let projectURL else { return }
        let sr = format.sampleRate
        let audioDir = ProjectStore.audioDirectory(of: projectURL)
        for track in project.tracks {
            guard let strip = strips[track.id] else { continue }
            for clip in track.clips where clip.end > position {
                // Un AVAudioFile por segmento: los players leen en paralelo.
                guard let file = try? AVAudioFile(forReading: audioDir.appendingPathComponent(clip.fileName)) else {
                    continue
                }
                let into = max(0, position - clip.start)
                let delay = max(0, clip.start - position)
                let startFrame = AVAudioFramePosition(((clip.offset + into) * sr).rounded())
                let wanted = AVAudioFramePosition(((clip.duration - into) * sr).rounded())
                let frames = min(wanted, file.length - startFrame)
                guard frames > 0 else { continue }
                strip.player.scheduleSegment(file, startingFrame: startFrame,
                                             frameCount: AVAudioFrameCount(frames),
                                             at: AVAudioTime(sampleTime: AVAudioFramePosition((delay * sr).rounded()), atRate: sr),
                                             completionHandler: nil)
            }
        }
        guard includeClick else { return }
        let timeline = project.timeline
        if clickBuffer?.key != timeline {
            if let buffer = Metronome.barBuffer(timeline: timeline, format: format) {
                clickBuffer = (timeline, buffer)
            }
        }
        guard let bar = clickBuffer?.buffer else { return }
        let barFrames = Int(bar.frameLength)
        let n = max(1, barFrames)
        let offset = ((Int((position * sr).rounded()) % n) + n) % n
        var at: AVAudioFramePosition = 0
        if offset > 0, let tail = Metronome.tail(of: bar, from: offset) {
            clickPlayer.scheduleBuffer(tail, at: AVAudioTime(sampleTime: 0, atRate: sr), options: [],
                                       completionHandler: nil)
            at = AVAudioFramePosition(tail.frameLength)
        }
        clickPlayer.scheduleBuffer(bar, at: AVAudioTime(sampleTime: at, atRate: sr), options: .loops,
                                   completionHandler: nil)
    }

    // MARK: - Grabación

    /// Prepara la entrada (hay que hacerlo con el motor detenido la primera vez).
    func prepareInput() throws {
        guard !inputPrepared else { return }
        // Detener sin pasar por stop(): stop() revisa el monitoreo, que llama a esta función (bucle infinito).
        if isPlaying { startPosition = currentPosition }
        automation.stop()
        midiScheduler.stop()
        stopPlayers()
        isPlaying = false
        engine.stop()
        settings.applyInput(to: engine)
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else { throw EngineError.noInput }
        inputPrepared = true
        try start()
    }

    func startRecording(to url: URL) throws {
        try prepareInput()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0 else { throw EngineError.noInput }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: inFormat.sampleRate,
            AVNumberOfChannelsKey: inFormat.channelCount,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: !inFormat.isInterleaved,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                   interleaved: inFormat.isInterleaved)
        let clock = CaptureClock()
        recordingFile = file
        captureClock = clock
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: inFormat,
                         block: Self.recordTap(file, clock: clock, meters: meters))
        updateMonitoring()
    }

    struct RecordingResult {
        let wroteAudio: Bool
        /// Segundos entre el inicio de la reproducción y la primera muestra capturada.
        let captureDelay: TimeInterval
        let latency: TimeInterval
        let playFrom: TimeInterval
    }

    /// Detiene la grabación y devuelve los datos para alinearla en la línea de tiempo.
    func stopRecording() -> RecordingResult {
        guard let file = recordingFile else {
            return RecordingResult(wroteAudio: false, captureDelay: 0, latency: 0, playFrom: playStartPosition)
        }
        engine.inputNode.removeTap(onBus: 0)
        let wrote = file.length > 0
        var delay: TimeInterval = 0
        if let first = captureClock?.firstHostTime.load(ordering: .acquiring), first != 0, playStartHostTime != 0 {
            delay = AVAudioTime.seconds(forHostTime: first) - AVAudioTime.seconds(forHostTime: playStartHostTime)
        }
        let result = RecordingResult(wroteAudio: wrote, captureDelay: delay, latency: recordingLatency,
                                     playFrom: playStartPosition)
        recordingFile = nil
        captureClock = nil
        updateMonitoring()
        return result
    }

    var isRecording: Bool { recordingFile != nil }

    // MARK: - Exportar mezcla (render offline)

    /// `onlyTrack`: graba solo esa pista (multipistas), sin los plugins del master y con el master a 0 dB. Para una
    /// pista de envío aísla su salida acá; para una pista normal, `project` ya trae las otras muteadas (ver Session).
    func exportMix(project: Project, to url: URL, tail: TimeInterval = 2, onlyTrack: UUID? = nil,
                   progress: @escaping (Double) -> Void) async throws {
        let length = project.contentEnd + tail
        guard length > tail else { throw EngineError.exportFailed("el proyecto está vacío") }
        isExporting = true
        defer { isExporting = false }
        stop()
        engine.stop()
        let clickVolume = clickBus.outputVolume
        clickBus.outputVolume = 0
        // El render offline no tiene entrada: desconectar el monitoreo mientras tanto.
        for strip in strips.values { strip.monitorState.isActive.store(false, ordering: .relaxed) }
        let inputFormat = sinkNode != nil ? engine.inputNode.outputFormat(forBus: 0) : nil
        if sinkNode != nil { engine.disconnectNodeOutput(engine.inputNode) }
        defer {
            engine.disableManualRenderingMode()
            connectMasterOutput()
            if let sinkNode, let inputFormat { engine.connect(engine.inputNode, to: sinkNode, format: inputFormat) }
            clickBus.outputVolume = clickVolume
            try? start()
        }
        do {
            try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
            connectMasterOutput()
            try engine.start()
            attachHostSyncToAllPlugins()
        } catch {
            throw EngineError.exportFailed(error.localizedDescription)
        }
        let undoIsolation = onlyTrack.map(isolateForStem)
        defer { undoIsolation?() }
        schedule(project: project, from: 0, includeClick: false)
        for strip in strips.values { strip.player.play() }
        let midi = midiEvents(project: project, from: 0).sorted { $0.time < $1.time }
        var midiIndex = 0

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let output = try AVAudioFile(forWriting: url, settings: settings,
                                     commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat,
                                            frameCapacity: engine.manualRenderingMaximumFrameCount) else {
            throw EngineError.exportFailed("sin memoria")
        }
        let totalFrames = AVAudioFramePosition(length * format.sampleRate)
        var lastReport = 0.0
        // Con automatización de volumen, bloques cortos (~10 ms) para que las subidas y bajadas sean suaves.
        let blockFrames: AVAudioFramePosition = automation.isEmpty ? AVAudioFramePosition(buffer.frameCapacity) : 512
        defer { automation.apply(at: startPosition) }
        while engine.manualRenderingSampleTime < totalFrames {
            let remaining = totalFrames - engine.manualRenderingSampleTime
            let frames = AVAudioFrameCount(min(blockFrames, remaining))
            // Notas MIDI que caen en este bloque, con su desplazamiento en muestras.
            let blockStart = Double(engine.manualRenderingSampleTime) / format.sampleRate
            automation.apply(at: blockStart)
            let blockEnd = blockStart + Double(frames) / format.sampleRate
            while midiIndex < midi.count, midi[midiIndex].time < blockEnd {
                let e = midi[midiIndex]
                let offset = AUEventSampleTime(max(0, e.time - blockStart) * format.sampleRate)
                e.message.send(to: e.target, at: AUEventSampleTimeImmediate + offset)
                midiIndex += 1
            }
            let status = try engine.renderOffline(frames, to: buffer)
            switch status {
            case .success:
                try output.write(from: buffer)
            case .insufficientDataFromInputNode, .cannotDoInCurrentContext:
                continue
            case .error:
                throw EngineError.exportFailed("error de render")
            @unknown default:
                throw EngineError.exportFailed("estado desconocido")
            }
            let p = Double(engine.manualRenderingSampleTime) / Double(totalFrames)
            if p - lastReport > 0.02 {
                lastReport = p
                progress(p)
                await Task.yield()
            }
        }
        for strip in strips.values { strip.player.stop() }
        engine.stop()
        progress(1)
    }

    /// Multipistas: master sin plugins y a 0 dB. Si la pista es de envío, al master llega solo su salida (las demás
    /// siguen mandándole su señal). Una pista normal se aísla antes, en el proyecto (ver `Session.exportStems`).
    /// Devuelve cómo deshacerlo.
    private func isolateForStem(_ trackID: UUID) -> () -> Void {
        let main = engine.mainMixerNode
        var touched: [AVAudioMixingDestination] = []
        if latestProject?.tracks.first(where: { $0.id == trackID })?.isBus == true {
            for (id, strip) in strips {
                for point in engine.outputConnectionPoints(for: strip.fader, outputBus: 0) where point.node === main {
                    if let destination = strip.fader.destination(forMixer: main, bus: point.bus) {
                        destination.volume = id == trackID ? 1 : 0
                        touched.append(destination)
                    }
                }
            }
        }
        let masterVolume = masterBus.outputVolume
        let bypassed = masterInserts.map { $0.unit.auAudioUnit.shouldBypassEffect }
        masterBus.outputVolume = 1
        for insert in masterInserts { insert.unit.auAudioUnit.shouldBypassEffect = true }
        return { [self] in
            for destination in touched { destination.volume = 1 }
            masterBus.outputVolume = masterVolume
            for (insert, wasBypassed) in zip(masterInserts, bypassed) { insert.unit.auAudioUnit.shouldBypassEffect = wasBypassed }
        }
    }

    // MARK: - Bloques de tap (no aislados al MainActor: corren en hilos de audio)

    nonisolated private static func hostSyncObserver() -> AURenderObserver {
        { flags, timestamp, _, _ in
            if flags.contains(.unitRenderAction_PreRender), timestamp.pointee.mFlags.contains(.hostTimeValid) {
                HostSync.shared.renderCycle(hostTime: timestamp.pointee.mHostTime)
            }
        }
    }

    nonisolated private static func meterTap(_ meters: MeterBank, id: UUID) -> AVAudioNodeTapBlock {
        { buffer, _ in
            meters.push(peak(of: buffer), for: id)
        }
    }

    nonisolated private static func recordTap(_ file: AVAudioFile, clock: CaptureClock, meters: MeterBank) -> AVAudioNodeTapBlock {
        { buffer, when in
            if when.isHostTimeValid, clock.firstHostTime.load(ordering: .relaxed) == 0 {
                clock.firstHostTime.store(when.hostTime, ordering: .releasing)
            }
            try? file.write(from: buffer)
            meters.push(peak(of: buffer), for: MeterBank.inputID)
        }
    }

    nonisolated private static func peak(of buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData else { return 0 }
        let frames = Int(buffer.frameLength)
        let channels = buffer.format.isInterleaved ? 1 : Int(buffer.format.channelCount)
        let stride = buffer.format.isInterleaved ? Int(buffer.format.channelCount) * frames : frames
        var m: Float = 0
        for c in 0..<channels {
            let ch = data[c]
            for i in 0..<stride {
                let v = abs(ch[i])
                if v > m { m = v }
            }
        }
        return m
    }
}

extension MeterBank {
    static let inputID = UUID(uuidString: "00000000-0000-0000-0000-00000000BBBB")!
}

/// Hora (host time) de la primera muestra grabada; la escribe el hilo de audio.
final class CaptureClock: @unchecked Sendable {
    let firstHostTime = Atomic<UInt64>(0)
}

/// Automatización de volumen: unas 200 veces por segundo (fuera del hilo principal, para que no la frene la
/// interfaz) pone en el fader de cada pista el volumen de su línea en la posición que está sonando.
final class VolumeAutomationDriver: @unchecked Sendable {
    struct Lane {
        let mixer: AVAudioMixerNode
        /// Volumen del fader (0 si la pista está muteada o no suena por un solo).
        var base: Float
        var envelope: VolumeEnvelope
    }

    private let lock = NSLock()
    private var lanes: [UUID: Lane] = [:]
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "worship.automation", qos: .userInteractive)

    var isEmpty: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lanes.isEmpty
    }

    func set(_ id: UUID, lane: Lane?) {
        lock.lock()
        lanes[id] = lane
        lock.unlock()
    }

    func apply(at position: TimeInterval) {
        lock.lock()
        defer { lock.unlock() }
        for lane in lanes.values {
            let value = lane.base * lane.envelope.gain(at: position)
            if abs(lane.mixer.outputVolume - value) > 1e-5 { lane.mixer.outputVolume = value }
        }
    }

    func start() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(5), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            guard let self, !self.isEmpty else { return }
            self.apply(at: HostSync.shared.position())
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
    }

    deinit { timer?.cancel() }
}
