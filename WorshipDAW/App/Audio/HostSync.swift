import AVFoundation
import Synchronization

/// Tempo, compás y posición de la canción para los plugins que siguen la grilla de tempo
/// (baterías con grooves, arpegiadores, delays sincronizados): si colocas el cursor en el compás 5 y das Play,
/// el plugin arranca en el compás 5, en sincronía. Lo escribe el hilo principal; los plugins lo leen en el
/// hilo de audio (sin bloqueos).
final class HostSync: @unchecked Sendable {
    static let shared = HostSync()

    private let tempoBits = Atomic<UInt64>(120.0.bitPattern)
    private let numerator = Atomic<Int>(4)
    private let denominator = Atomic<Int>(4)
    private let sampleRateBits = Atomic<UInt64>(48_000.0.bitPattern)
    private let playing = Atomic<Bool>(false)
    /// Segundos de la canción al arrancar (o donde está el cursor, detenido).
    private let startPositionBits = Atomic<UInt64>(0.0.bitPattern)
    /// Hora (host time) en que arrancó la reproducción.
    private let startHost = Atomic<UInt64>(0)
    /// Hora (host time) del bloque de audio que se está procesando ahora.
    private let renderHost = Atomic<UInt64>(0)
    private let loopOn = Atomic<Bool>(false)
    private let loopStartBits = Atomic<UInt64>(0.0.bitPattern)
    private let loopEndBits = Atomic<UInt64>(0.0.bitPattern)
    /// Cambia con cada arranque, parada o salto: los plugins se re-sincronizan.
    private let generation = Atomic<Int>(0)

    private var tempo: Double { Double(bitPattern: tempoBits.load(ordering: .relaxed)) }
    private var sampleRate: Double { Double(bitPattern: sampleRateBits.load(ordering: .relaxed)) }

    // MARK: Hilo principal

    func update(tempo bpm: Double, beatsPerBar: Int, sampleRate rate: Double, loop: LoopRegionValues) {
        tempoBits.store(max(1, bpm).bitPattern, ordering: .relaxed)
        numerator.store(max(1, beatsPerBar), ordering: .relaxed)
        denominator.store(4, ordering: .relaxed)
        sampleRateBits.store(max(1, rate).bitPattern, ordering: .relaxed)
        loopOn.store(loop.isEnabled, ordering: .relaxed)
        loopStartBits.store((loop.start * bpm / 60).bitPattern, ordering: .relaxed)
        loopEndBits.store((loop.end * bpm / 60).bitPattern, ordering: .relaxed)
    }

    func play(from position: TimeInterval, hostTime: UInt64) {
        startPositionBits.store(position.bitPattern, ordering: .relaxed)
        startHost.store(hostTime, ordering: .relaxed)
        playing.store(true, ordering: .releasing)
        generation.add(1, ordering: .relaxed)
    }

    func stop(at position: TimeInterval) {
        playing.store(false, ordering: .relaxed)
        startPositionBits.store(position.bitPattern, ordering: .relaxed)
        generation.add(1, ordering: .relaxed)
    }

    /// El cursor se movió con el transporte detenido.
    func locate(_ position: TimeInterval) {
        guard !playing.load(ordering: .relaxed) else { return }
        startPositionBits.store(position.bitPattern, ordering: .relaxed)
        generation.add(1, ordering: .relaxed)
    }

    // MARK: Hilo de audio

    /// Lo llama el motor al empezar cada bloque de audio.
    func renderCycle(hostTime: UInt64) {
        renderHost.store(hostTime, ordering: .relaxed)
    }

    /// Posición (segundos de la canción) del bloque que se está procesando.
    func position() -> Double {
        let start = Double(bitPattern: startPositionBits.load(ordering: .relaxed))
        guard playing.load(ordering: .acquiring) else { return start }
        let host = renderHost.load(ordering: .relaxed)
        let began = startHost.load(ordering: .relaxed)
        guard host > 0, began > 0 else { return start }
        return start + AVAudioTime.seconds(forHostTime: host) - AVAudioTime.seconds(forHostTime: began)
    }

    // MARK: Valores para los plugins (hilo de audio)

    struct Snapshot {
        var tempo: Double
        var beats: Double
        var numerator: Int
        var denominator: Int
        var sampleOffsetToNextBeat: Int
        var measureDownbeat: Double
        var samplePosition: Double
        var playing: Bool
        var cycling: Bool
        var cycleStart: Double
        var cycleEnd: Double
    }

    func snapshot() -> Snapshot {
        let bpm = tempo
        let rate = sampleRate
        let beats = position() * bpm / 60
        let num = numerator.load(ordering: .relaxed)
        let den = denominator.load(ordering: .relaxed)
        let beatsPerBar = Double(num) * 4 / Double(max(den, 1))
        return Snapshot(tempo: bpm, beats: beats, numerator: num, denominator: den,
                        sampleOffsetToNextBeat: Int(((beats.rounded(.up) - beats) * 60 / bpm * rate).rounded()),
                        measureDownbeat: (beats / beatsPerBar).rounded(.down) * beatsPerBar,
                        samplePosition: beats * 60 / bpm * rate,
                        playing: playing.load(ordering: .relaxed),
                        cycling: loopOn.load(ordering: .relaxed),
                        cycleStart: Double(bitPattern: loopStartBits.load(ordering: .relaxed)),
                        cycleEnd: Double(bitPattern: loopEndBits.load(ordering: .relaxed)))
    }

    /// ¿Hubo un arranque, parada o salto desde la última vez que este plugin preguntó?
    func consumeChange(_ box: ChangeBox) -> Bool {
        let current = generation.load(ordering: .relaxed)
        return box.last.exchange(current, ordering: .relaxed) != current
    }

    /// Da al plugin el tempo, el compás y la posición: por los bloques de AUAudioUnit (AUv3) y por las
    /// "host callbacks" clásicas (AUv2: los plugins hechos con JUCE, los de Apple…).
    /// Una caja por plugin (se reutiliza al volver a instalar las callbacks).
    @MainActor private static var boxes: [ObjectIdentifier: ChangeBox] = [:]

    /// Instalar después de conectar el plugin y cada vez que arranca el motor: AVAudioEngine pone sus
    /// propias callbacks al inicializar los plugins y pisaría las nuestras.
    @MainActor
    func attach(to unit: AVAudioUnit) {
        attach(to: unit.auAudioUnit)
        let key = ObjectIdentifier(unit)
        let box = Self.boxes[key] ?? ChangeBox()
        if Self.boxes[key] == nil {
            Self.boxes[key] = box
            _ = Unmanaged.passRetained(box)       // la usa el plugin mientras exista
        }
        var info = HostCallbackInfo(
            hostUserData: Unmanaged.passUnretained(box).toOpaque(),
            beatAndTempoProc: { _, beat, tempo in
                let s = HostSync.shared.snapshot()
                beat?.pointee = s.beats
                tempo?.pointee = s.tempo
                return noErr
            },
            musicalTimeLocationProc: { _, offsetToNextBeat, numerator, denominator, downbeat in
                let s = HostSync.shared.snapshot()
                offsetToNextBeat?.pointee = UInt32(max(0, s.sampleOffsetToNextBeat))
                numerator?.pointee = Float32(s.numerator)
                denominator?.pointee = UInt32(s.denominator)
                downbeat?.pointee = s.measureDownbeat
                return noErr
            },
            transportStateProc: { userData, isPlaying, changed, samplePosition, isCycling, cycleStart, cycleEnd in
                let s = HostSync.shared.snapshot()
                isPlaying?.pointee = DarwinBoolean(s.playing)
                if let userData {
                    changed?.pointee = DarwinBoolean(HostSync.shared.consumeChange(Unmanaged<ChangeBox>.fromOpaque(userData).takeUnretainedValue()))
                }
                samplePosition?.pointee = s.samplePosition
                isCycling?.pointee = DarwinBoolean(s.cycling)
                cycleStart?.pointee = s.cycleStart
                cycleEnd?.pointee = s.cycleEnd
                return noErr
            },
            transportStateProc2: { userData, isPlaying, isRecording, changed, samplePosition, isCycling, cycleStart, cycleEnd in
                let s = HostSync.shared.snapshot()
                isPlaying?.pointee = DarwinBoolean(s.playing)
                isRecording?.pointee = false
                if let userData {
                    changed?.pointee = DarwinBoolean(HostSync.shared.consumeChange(Unmanaged<ChangeBox>.fromOpaque(userData).takeUnretainedValue()))
                }
                samplePosition?.pointee = s.samplePosition
                isCycling?.pointee = DarwinBoolean(s.cycling)
                cycleStart?.pointee = s.cycleStart
                cycleEnd?.pointee = s.cycleEnd
                return noErr
            })
        AudioUnitSetProperty(unit.audioUnit, kAudioUnitProperty_HostCallbacks, kAudioUnitScope_Global, 0,
                             &info, UInt32(MemoryLayout<HostCallbackInfo>.size))
    }

    /// Bloques de AUAudioUnit (plugins AUv3).
    private func attach(to unit: AUAudioUnit) {
        let lastGeneration = Atomic<Int>(-1)
        unit.musicalContextBlock = { [self] currentTempo, timeSignatureNumerator, timeSignatureDenominator,
                                         currentBeatPosition, sampleOffsetToNextBeat, currentMeasureDownbeatPosition in
            let bpm = tempo
            let beats = position() * bpm / 60
            let num = numerator.load(ordering: .relaxed)
            let den = denominator.load(ordering: .relaxed)
            currentTempo?.pointee = bpm
            timeSignatureNumerator?.pointee = Double(num)
            timeSignatureDenominator?.pointee = den
            currentBeatPosition?.pointee = beats
            let nextBeat = beats.rounded(.up)
            sampleOffsetToNextBeat?.pointee = Int(((nextBeat - beats) * 60 / bpm * sampleRate).rounded())
            let beatsPerBar = Double(num) * 4 / Double(max(den, 1))
            currentMeasureDownbeatPosition?.pointee = (beats / beatsPerBar).rounded(.down) * beatsPerBar
            return true
        }
        unit.transportStateBlock = { [self] flags, currentSamplePosition, cycleStartBeat, cycleEndBeat in
            var state: AUHostTransportStateFlags = []
            let current = generation.load(ordering: .relaxed)
            if lastGeneration.exchange(current, ordering: .relaxed) != current { state.insert(.changed) }
            if playing.load(ordering: .relaxed) { state.insert(.moving) }
            if loopOn.load(ordering: .relaxed) { state.insert(.cycling) }
            flags?.pointee = state
            currentSamplePosition?.pointee = position() * sampleRate
            cycleStartBeat?.pointee = Double(bitPattern: loopStartBits.load(ordering: .relaxed))
            cycleEndBeat?.pointee = Double(bitPattern: loopEndBits.load(ordering: .relaxed))
            return true
        }
    }
}

/// Recuerda, por plugin, el último arranque/parada/salto que vio.
final class ChangeBox: @unchecked Sendable {
    let last = Atomic<Int>(-1)
}

/// La región de loop en segundos (para no depender del modelo desde el hilo de audio).
struct LoopRegionValues {
    var start: Double
    var end: Double
    var isEnabled: Bool
}
