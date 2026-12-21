import Foundation

// MARK: - Colores

/// Paleta de colores para pistas y secciones. La UI traduce cada caso a un color real.
public enum TrackColor: String, Codable, CaseIterable, Sendable {
    case violet, indigo, sky, teal, mint, lime, amber, coral, rose, slate
}

// MARK: - Secciones de canción (estructura worship)

public enum SectionKind: String, Codable, CaseIterable, Sendable {
    case intro, verse, preChorus, chorus, bridge, interlude, tag, vamp, outro

    /// Nombre visible en español.
    public var displayName: String {
        switch self {
        case .intro: tr("Intro")
        case .verse: tr("Verso")
        case .preChorus: tr("Pre-Coro")
        case .chorus: tr("Coro")
        case .bridge: tr("Puente")
        case .interlude: tr("Interludio")
        case .tag: tr("Tag")
        case .vamp: tr("Vamp")
        case .outro: tr("Final")
        }
    }

    /// Abreviatura corta para pantallas pequeñas (iPhone).
    public var shortName: String {
        switch self {
        case .intro: tr("In")
        case .verse: tr("V")
        case .preChorus: tr("PC")
        case .chorus: tr("C")
        case .bridge: tr("P")
        case .interlude: tr("Int")
        case .tag: tr("T")
        case .vamp: tr("Vp")
        case .outro: tr("F")
        }
    }

    public var defaultColor: TrackColor {
        switch self {
        case .intro: .slate
        case .verse: .sky
        case .preChorus: .teal
        case .chorus: .violet
        case .bridge: .amber
        case .interlude: .indigo
        case .tag: .rose
        case .vamp: .coral
        case .outro: .slate
        }
    }
}

public struct SongSection: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var kind: SectionKind
    /// Inicio en segundos dentro de la línea de tiempo.
    public var start: TimeInterval
    /// Duración en segundos.
    public var length: TimeInterval

    public var end: TimeInterval { start + length }

    public init(id: UUID = UUID(), name: String? = nil, kind: SectionKind, start: TimeInterval, length: TimeInterval) {
        self.id = id
        self.name = name ?? kind.displayName
        self.kind = kind
        self.start = start
        self.length = length
    }
}

// MARK: - Plugins (AU / AUv3)

/// Referencia serializable a un Audio Unit insertado en una pista.
/// Los códigos son los de `AudioComponentDescription` (FourCC como UInt32).
public struct PluginRef: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var manufacturerName: String
    public var componentType: UInt32
    public var componentSubType: UInt32
    public var componentManufacturer: UInt32
    public var isBypassed: Bool
    /// Estado completo del plugin (`fullState` serializado como property list).
    public var state: Data?

    public init(id: UUID = UUID(), name: String, manufacturerName: String,
                componentType: UInt32, componentSubType: UInt32, componentManufacturer: UInt32,
                isBypassed: Bool = false, state: Data? = nil) {
        self.id = id
        self.name = name
        self.manufacturerName = manufacturerName
        self.componentType = componentType
        self.componentSubType = componentSubType
        self.componentManufacturer = componentManufacturer
        self.isBypassed = isBypassed
        self.state = state
    }
}

// MARK: - Clips

/// Cómo suenan los canales de un clip (clic derecho › Canales), como el modo de canales de los ítems de REAPER.
public enum ClipChannelMode: String, Codable, CaseIterable, Sendable {
    /// Tal como se grabó o importó.
    case normal
    /// Mono: mezcla de izquierdo y derecho, al centro.
    case mono
    /// Mono con solo el canal izquierdo (en los dos lados).
    case left
    /// Mono con solo el canal derecho (en los dos lados).
    case right
    /// Estéreo con los canales intercambiados.
    case swap
    /// De mono a estéreo: ensancha un audio mono (el derecho llega unos milisegundos después).
    case wide

    public var displayName: String {
        switch self {
        case .normal: tr("Original (sin cambios)")
        case .mono: tr("Estéreo → mono (mezcla L+R)")
        case .left: tr("Mono: solo canal izquierdo")
        case .right: tr("Mono: solo canal derecho")
        case .swap: tr("Invertir izquierda / derecha")
        case .wide: tr("Mono → estéreo (ensanchar)")
        }
    }

    /// Parte del nombre del archivo procesado.
    var fileTag: String? {
        switch self {
        case .normal: nil
        case .mono: "mono"
        case .left: "left"
        case .right: "right"
        case .swap: "swap"
        case .wide: "wide"
        }
    }
}

public struct Clip: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    /// Nombre del archivo dentro de la carpeta `Audio/` del proyecto.
    public var fileName: String
    /// Posición en la línea de tiempo (segundos).
    public var start: TimeInterval
    /// Desplazamiento dentro del archivo de audio (segundos).
    public var offset: TimeInterval
    /// Duración audible (segundos).
    public var duration: TimeInterval
    /// Duración total del archivo fuente (para limitar el recorte).
    public var sourceDuration: TimeInterval
    public var gainDB: Double
    /// Archivo original cuando `fileName` es una versión estirada al tempo de la canción.
    public var sourceFileName: String? = nil
    /// Cuánto se estiró el audio original para seguir el tempo (duración en la canción ÷ duración original).
    public var stretch: Double = 1
    /// Canales (mono, estéreo, solo izquierdo…).
    public var channelMode: ClipChannelMode = .normal
    /// Audio al revés.
    public var isReversed: Bool = false

    public var end: TimeInterval { start + duration }

    /// Archivo grabado o importado, sin estirar ni procesar.
    public var originalFileName: String { sourceFileName ?? fileName }

    /// Archivo que debería sonar: el original procesado (canales, reversa) y estirado al tempo; el original si no hay nada.
    public var requiredFileName: String {
        Clip.processedFileName(originalFileName, stretch: stretch, channelMode: channelMode, reversed: isReversed)
    }

    public static func stretchedFileName(_ original: String, stretch: Double) -> String {
        processedFileName(original, stretch: stretch, channelMode: .normal, reversed: false)
    }

    /// Nombre del archivo procesado: `voz@rev-mono-x1.25000.caf` (solo estirado: `voz@x1.25000.caf`).
    public static func processedFileName(_ original: String, stretch: Double, channelMode: ClipChannelMode,
                                         reversed: Bool) -> String {
        var parts: [String] = []
        if reversed { parts.append("rev") }
        if let tag = channelMode.fileTag { parts.append(tag) }
        if abs(stretch - 1) >= 1e-4 { parts.append("x\(String(format: "%.5f", stretch))") }
        guard !parts.isEmpty else { return original }
        let base = (original as NSString).deletingPathExtension
        return "\(base)@\(parts.joined(separator: "-")).caf"
    }

    /// Estira o comprime el clip en el tiempo sin cambiar la afinación (⌥ + arrastrar el borde, como en REAPER).
    /// Se estira desde el archivo original; el audio estirado se crea aparte.
    public mutating func timeStretch(toDuration newDuration: TimeInterval) {
        let factor = newDuration / duration
        guard factor.isFinite, factor > 0.05, factor < 20, abs(factor - 1) > 1e-6 else { return }
        if sourceFileName == nil { sourceFileName = fileName }
        offset *= factor
        sourceDuration *= factor
        duration = newDuration
        stretch *= factor
    }

    /// Da vuelta el clip: el mismo tramo del archivo, leído al revés.
    public mutating func toggleReverse() {
        isReversed.toggle()
        offset = max(0, sourceDuration - offset - duration)
    }

    public init(id: UUID = UUID(), name: String, fileName: String, start: TimeInterval,
                offset: TimeInterval = 0, duration: TimeInterval, sourceDuration: TimeInterval? = nil,
                gainDB: Double = 0) {
        self.id = id
        self.name = name
        self.fileName = fileName
        self.start = start
        self.offset = offset
        self.duration = duration
        self.sourceDuration = sourceDuration ?? (offset + duration)
        self.gainDB = gainDB
    }
}

extension Clip {
    /// Lectura tolerante: los proyectos anteriores al ajuste de tempo siguen abriendo.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        fileName = try c.decode(String.self, forKey: .fileName)
        start = try c.decode(TimeInterval.self, forKey: .start)
        offset = try c.decodeIfPresent(TimeInterval.self, forKey: .offset) ?? 0
        duration = try c.decode(TimeInterval.self, forKey: .duration)
        sourceDuration = try c.decodeIfPresent(TimeInterval.self, forKey: .sourceDuration) ?? (offset + duration)
        gainDB = try c.decodeIfPresent(Double.self, forKey: .gainDB) ?? 0
        sourceFileName = try c.decodeIfPresent(String.self, forKey: .sourceFileName)
        stretch = try c.decodeIfPresent(Double.self, forKey: .stretch) ?? 1
        channelMode = try c.decodeIfPresent(ClipChannelMode.self, forKey: .channelMode) ?? .normal
        isReversed = try c.decodeIfPresent(Bool.self, forKey: .isReversed) ?? false
    }
}

// MARK: - Pistas

public enum TrackRole: String, Codable, CaseIterable, Sendable {
    /// Pista de audio normal.
    case audio
    /// Pista de guía hablada ("Verso… Coro…") para el equipo de alabanza.
    case guide
    /// Pista MIDI con un instrumento virtual (AU), como una pista con VSTi en REAPER.
    case instrument
    /// Pista de envío (bus): recibe envíos de otras pistas y les aplica sus efectos (reverb, delay…).
    case bus

    public var displayName: String {
        switch self {
        case .audio: tr("Audio")
        case .guide: tr("Guía")
        case .instrument: tr("Instrumento (MIDI)")
        case .bus: tr("Envío (bus)")
        }
    }
}

public struct ChannelEQ: Codable, Hashable, Sendable {
    public var lowGain: Double = 0   // dB, shelf 100 Hz
    public var midGain: Double = 0   // dB, campana 1 kHz
    public var highGain: Double = 0  // dB, shelf 8 kHz
    public var isEnabled: Bool = true

    public init(lowGain: Double = 0, midGain: Double = 0, highGain: Double = 0, isEnabled: Bool = true) {
        self.lowGain = lowGain
        self.midGain = midGain
        self.highGain = highGain
        self.isEnabled = isEnabled
    }

    public var isFlat: Bool { lowGain == 0 && midGain == 0 && highGain == 0 }
}

/// Entrada de grabación de una pista, como el menú del botón de armar en REAPER.
public enum TrackInput: Codable, Hashable, Sendable {
    case off
    /// Canal de entrada (base 0) de la interfaz.
    case mono(Int)
    /// Par estéreo que empieza en el canal indicado (base 0): 0 = Entradas 1/2.
    case stereo(Int)

    public var displayName: String {
        switch self {
        case .off: tr("Sin entrada")
        case .mono(let c): String(format: tr("Entrada %@"), "\(c + 1)")
        case .stereo(let c): String(format: tr("Entradas %@/%@"), "\(c + 1)", "\(c + 2)")
        }
    }

    public var shortName: String {
        switch self {
        case .off: "—"
        case .mono(let c): String(format: tr("In %@"), "\(c + 1)")
        case .stereo(let c): String(format: tr("In %@/%@"), "\(c + 1)", "\(c + 2)")
        }
    }

    /// Mapa de canales para convertir la grabación multicanal a estéreo.
    public var channelMap: [Int]? {
        switch self {
        case .off: nil
        case .mono(let c): [c, c]
        case .stereo(let c): [c, c + 1]
        }
    }

    public var highestChannel: Int {
        switch self {
        case .off: -1
        case .mono(let c): c
        case .stereo(let c): c + 1
        }
    }
}

/// Monitoreo de entrada de una pista armada (clic derecho en el botón de armar en REAPER).
public enum MonitorMode: String, Codable, CaseIterable, Sendable {
    /// No se escucha la entrada.
    case off
    /// Siempre se escucha la entrada mientras la pista está armada.
    case on
    /// Estilo cinta: se escucha la entrada al estar detenido o grabando; al reproducir se oye lo grabado.
    case auto

    public var displayName: String {
        switch self {
        case .off: tr("Apagado")
        case .on: tr("Encendido")
        case .auto: tr("Automático (estilo cinta)")
        }
    }

    /// ¿Se escucha la entrada en este momento?
    public func isMonitoring(armed: Bool, playing: Bool, recording: Bool) -> Bool {
        guard armed else { return false }
        switch self {
        case .off: return false
        case .on: return true
        case .auto: return recording || !playing
        }
    }
}

public struct Track: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var color: TrackColor
    public var role: TrackRole
    /// Volumen del fader en dB (-inf representado como -60 o menos).
    public var volumeDB: Double
    /// Panorama -1 (izquierda) … 1 (derecha).
    public var pan: Double
    public var isMuted: Bool
    public var isSolo: Bool
    public var isArmed: Bool
    public var input: TrackInput
    public var monitor: MonitorMode
    public var eq: ChannelEQ
    public var inserts: [PluginRef]
    /// Instrumento virtual de una pista `.instrument` (primer slot de FX en REAPER).
    public var instrument: PluginRef?
    public var midiClips: [MIDIClip]
    public var clips: [Clip]
    /// Envíos a otras pistas (como los "sends" de REAPER).
    public var sends: [TrackSend] = []
    /// Automatización de volumen (la envolvente de volumen de REAPER).
    public var volumeEnvelope = VolumeEnvelope()
    /// Alto de la pista en el arreglo (nil = el normal). Se cambia arrastrando el borde de abajo de la cabecera.
    public var height: Double?
    /// Sonido General MIDI del instrumento (0 = piano, 48 = cuerdas, 89 = pad…), para instrumentos como el de Apple.
    public var midiProgram: Int?
    /// Todos los efectos de la pista apagados (el botón de bypass de FX de REAPER). Cada plugin conserva su
    /// propio prendido/apagado: al volver a prender la cadena, cada uno queda como estaba.
    public var fxBypassed: Bool = false

    public init(id: UUID = UUID(), name: String, color: TrackColor = .violet, role: TrackRole = .audio,
                volumeDB: Double = 0, pan: Double = 0, isMuted: Bool = false, isSolo: Bool = false,
                isArmed: Bool = false, input: TrackInput = .mono(0), monitor: MonitorMode = .off,
                eq: ChannelEQ = ChannelEQ(),
                inserts: [PluginRef] = [], clips: [Clip] = [], instrument: PluginRef? = nil,
                midiClips: [MIDIClip] = []) {
        self.id = id
        self.name = name
        self.color = color
        self.role = role
        self.volumeDB = volumeDB
        self.pan = pan
        self.isMuted = isMuted
        self.isSolo = isSolo
        self.isArmed = isArmed
        self.input = input
        self.monitor = monitor
        self.eq = eq
        self.inserts = inserts
        self.instrument = instrument
        self.midiClips = midiClips
        self.clips = clips
    }

    public var end: TimeInterval {
        max(clips.map(\.end).max() ?? 0, midiClips.map(\.end).max() ?? 0)
    }

    public var isInstrument: Bool { role == .instrument }
    public var isBus: Bool { role == .bus }
}

extension Track {
    /// Lectura tolerante: los proyectos guardados antes de agregar un campo siguen abriendo.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        color = try c.decodeIfPresent(TrackColor.self, forKey: .color) ?? .violet
        role = try c.decodeIfPresent(TrackRole.self, forKey: .role) ?? .audio
        volumeDB = try c.decodeIfPresent(Double.self, forKey: .volumeDB) ?? 0
        pan = try c.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
        isSolo = try c.decodeIfPresent(Bool.self, forKey: .isSolo) ?? false
        isArmed = try c.decodeIfPresent(Bool.self, forKey: .isArmed) ?? false
        input = try c.decodeIfPresent(TrackInput.self, forKey: .input) ?? .mono(0)
        monitor = try c.decodeIfPresent(MonitorMode.self, forKey: .monitor) ?? .off
        eq = try c.decodeIfPresent(ChannelEQ.self, forKey: .eq) ?? ChannelEQ()
        inserts = try c.decodeIfPresent([PluginRef].self, forKey: .inserts) ?? []
        clips = try c.decodeIfPresent([Clip].self, forKey: .clips) ?? []
        instrument = try c.decodeIfPresent(PluginRef.self, forKey: .instrument)
        midiClips = try c.decodeIfPresent([MIDIClip].self, forKey: .midiClips) ?? []
        sends = try c.decodeIfPresent([TrackSend].self, forKey: .sends) ?? []
        volumeEnvelope = try c.decodeIfPresent(VolumeEnvelope.self, forKey: .volumeEnvelope) ?? VolumeEnvelope()
        height = try c.decodeIfPresent(Double.self, forKey: .height)
        midiProgram = try c.decodeIfPresent(Int.self, forKey: .midiProgram)
        fxBypassed = try c.decodeIfPresent(Bool.self, forKey: .fxBypassed) ?? false
    }

    /// ¿Este plugin de efecto suena? (prendido él y prendida la cadena de la pista)
    public func isInsertActive(_ ref: PluginRef) -> Bool { !ref.isBypassed && !fxBypassed }
}

// MARK: - Marcadores

/// Marcador numerado (tecla M en REAPER; las teclas 1–9 saltan a cada uno).
public struct Marker: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var number: Int
    public var name: String
    public var time: TimeInterval

    public init(id: UUID = UUID(), number: Int, name: String = "", time: TimeInterval) {
        self.id = id
        self.number = number
        self.name = name
        self.time = time
    }
}

// MARK: - Proyecto

public struct LoopRegion: Codable, Hashable, Sendable {
    public var start: TimeInterval
    public var end: TimeInterval
    public var isEnabled: Bool

    public init(start: TimeInterval = 0, end: TimeInterval = 8, isEnabled: Bool = false) {
        self.start = start
        self.end = end
        self.isEnabled = isEnabled
    }

    public var length: TimeInterval { max(0, end - start) }
}

public struct Project: Identifiable, Codable, Hashable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    public var id: UUID
    public var name: String
    public var bpm: Double
    public var beatsPerBar: Int
    /// Tonalidad de la canción, por ejemplo "G", "Bb", "F#m".
    public var key: String
    public var sampleRate: Double
    public var tracks: [Track]
    public var sections: [SongSection]
    public var markers: [Marker]
    public var loop: LoopRegion
    public var isClickEnabled: Bool
    public var clickVolumeDB: Double
    public var masterVolumeDB: Double
    /// Plugins de la salida general (Master), en orden.
    public var masterInserts: [PluginRef] = []
    /// Todos los plugins del master apagados (como el bypass de FX de REAPER en el master).
    public var masterFXBypassed: Bool = false
    /// Al cambiar el BPM, ¿se ajustan las pistas (MIDI, audio, secciones, marcadores) o solo la grilla?
    public var tempoAdjustsTracks: Bool = true
    /// Grilla elegida, en negras (0,5 = corchea, 4 = redonda); nil = automática según el zoom (como "Grid" en REAPER).
    public var gridDivision: Double?
    /// Grilla en tresillos (cada celda dura 2/3).
    public var gridTriplet: Bool = false
    public var createdAt: Date
    public var modifiedAt: Date

    public init(id: UUID = UUID(), name: String, bpm: Double = 72, beatsPerBar: Int = 4, key: String = "G",
                sampleRate: Double = 48_000, tracks: [Track] = [], sections: [SongSection] = [],
                markers: [Marker] = [], loop: LoopRegion = LoopRegion(), isClickEnabled: Bool = true, clickVolumeDB: Double = -6,
                masterVolumeDB: Double = 0, createdAt: Date = Date(), modifiedAt: Date = Date()) {
        self.version = Project.currentVersion
        self.id = id
        self.name = name
        self.bpm = bpm
        self.beatsPerBar = beatsPerBar
        self.key = key
        self.sampleRate = sampleRate
        self.tracks = tracks
        self.sections = sections
        self.markers = markers
        self.loop = loop
        self.isClickEnabled = isClickEnabled
        self.clickVolumeDB = clickVolumeDB
        self.masterVolumeDB = masterVolumeDB
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }

    public var timeline: Timeline { Timeline(bpm: bpm, beatsPerBar: beatsPerBar) }

    /// Celda de la grilla (en negras) para un zoom: la elegida o, en automática, la que se ve cómoda.
    public func gridCell(pixelsPerSecond pps: Double) -> Double {
        let base = gridDivision ?? timeline.gridDivision(pixelsPerSecond: pps)
        return gridTriplet ? base * 2 / 3 : base
    }

    /// Final del contenido (clips o secciones).
    public var contentEnd: TimeInterval {
        max(tracks.map(\.end).max() ?? 0, sections.map(\.end).max() ?? 0)
    }

    public var hasSoloedTrack: Bool { tracks.contains { $0.isSolo } }

    /// La salida de una pista suena si no está muteada y, cuando hay pistas en solo, si está en solo
    /// o recibe envíos de una pista en solo (así la reverb de la voz en solo se sigue escuchando).
    public func isAudible(_ track: Track) -> Bool {
        if track.isMuted { return false }
        if hasSoloedTrack { return track.isSolo || receivesFromSoloed(track.id) }
        return true
    }

    public func trackIndex(_ id: UUID) -> Int? { tracks.firstIndex { $0.id == id } }

    public func clipLocation(_ clipID: UUID) -> (track: Int, clip: Int)? {
        for (t, track) in tracks.enumerated() {
            if let c = track.clips.firstIndex(where: { $0.id == clipID }) { return (t, c) }
        }
        return nil
    }

    /// Todos los archivos de audio referenciados por el proyecto.
    public var referencedAudioFiles: Set<String> {
        Set(tracks.flatMap { $0.clips.flatMap { [$0.fileName, $0.originalFileName] } })
    }
}

extension Project {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Project.currentVersion
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        bpm = try c.decodeIfPresent(Double.self, forKey: .bpm) ?? 120
        beatsPerBar = try c.decodeIfPresent(Int.self, forKey: .beatsPerBar) ?? 4
        key = try c.decodeIfPresent(String.self, forKey: .key) ?? "C"
        sampleRate = try c.decodeIfPresent(Double.self, forKey: .sampleRate) ?? 48_000
        tracks = try c.decodeIfPresent([Track].self, forKey: .tracks) ?? []
        sections = try c.decodeIfPresent([SongSection].self, forKey: .sections) ?? []
        markers = try c.decodeIfPresent([Marker].self, forKey: .markers) ?? []
        loop = try c.decodeIfPresent(LoopRegion.self, forKey: .loop) ?? LoopRegion()
        isClickEnabled = try c.decodeIfPresent(Bool.self, forKey: .isClickEnabled) ?? true
        clickVolumeDB = try c.decodeIfPresent(Double.self, forKey: .clickVolumeDB) ?? -6
        masterVolumeDB = try c.decodeIfPresent(Double.self, forKey: .masterVolumeDB) ?? 0
        masterInserts = try c.decodeIfPresent([PluginRef].self, forKey: .masterInserts) ?? []
        masterFXBypassed = try c.decodeIfPresent(Bool.self, forKey: .masterFXBypassed) ?? false
        tempoAdjustsTracks = try c.decodeIfPresent(Bool.self, forKey: .tempoAdjustsTracks) ?? true
        gridDivision = try c.decodeIfPresent(Double.self, forKey: .gridDivision)
        gridTriplet = try c.decodeIfPresent(Bool.self, forKey: .gridTriplet) ?? false
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        modifiedAt = try c.decodeIfPresent(Date.self, forKey: .modifiedAt) ?? Date()
    }
}

// MARK: - Utilidades de dB

public enum Decibels {
    public static let silence: Double = -60

    public static func toLinear(_ db: Double) -> Float {
        db <= silence ? 0 : Float(pow(10, db / 20))
    }

    public static func fromLinear(_ value: Float) -> Double {
        value <= 0 ? silence : max(silence, 20 * log10(Double(value)))
    }
}
