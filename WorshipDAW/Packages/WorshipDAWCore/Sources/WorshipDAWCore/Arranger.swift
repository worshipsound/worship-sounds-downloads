import Foundation

// MARK: - Tonalidad y acordes

/// Tonalidad de la canción: tónica (0 = Do … 11 = Si) y modo.
public struct SongKey: Hashable, Sendable {
    public var tonic: Int
    public var isMinor: Bool

    public init(tonic: Int, isMinor: Bool) {
        self.tonic = ((tonic % 12) + 12) % 12
        self.isMinor = isMinor
    }

    /// Lee "G", "Bb", "F#m", "Do", "Sol m", "Mi menor"…
    public init?(parsing text: String) {
        var s = text.trimmingCharacters(in: .whitespaces)
        guard !s.isEmpty else { return nil }
        var minor = false
        for suffix in ["menor", "minor", "min", "m"] where s.lowercased().hasSuffix(suffix) {
            minor = true
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        let latin = ["do": 0, "re": 2, "mi": 4, "fa": 5, "sol": 7, "la": 9, "si": 11]
        let letters: [Character: Int] = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11]
        var base: Int?
        var rest = Substring(s)
        if let (name, value) = latin.first(where: { s.lowercased().hasPrefix($0.key) }) {
            base = value
            rest = s.dropFirst(name.count)
        } else if let first = s.first.map({ Character($0.uppercased()) }), let value = letters[first] {
            base = value
            rest = s.dropFirst()
        }
        guard var tonic = base else { return nil }
        for c in rest {
            if c == "#" || c == "♯" { tonic += 1 } else if c == "b" || c == "♭" { tonic -= 1 }
        }
        self.init(tonic: tonic, isMinor: minor)
    }

    /// Notas de la escala (clases de altura, desde la tónica).
    public var scale: [Int] {
        let steps = isMinor ? [0, 2, 3, 5, 7, 8, 10] : [0, 2, 4, 5, 7, 9, 11]
        return steps.map { (tonic + $0) % 12 }
    }

    /// La relativa (Sol ↔ Mi menor): mismas notas, otra tónica.
    public var relative: SongKey {
        isMinor ? SongKey(tonic: tonic + 3, isMinor: false) : SongKey(tonic: tonic + 9, isMinor: true)
    }

    public func contains(_ pitchClass: Int) -> Bool { scale.contains(((pitchClass % 12) + 12) % 12) }

    /// Acordes de la tonalidad (tríadas sobre cada grado, más el bVII prestado, muy usado en worship).
    public var diatonicChords: [Chord] {
        let qualities: [Chord.Quality] = isMinor
            ? [.minor, .diminished, .major, .minor, .minor, .major, .major]
            : [.major, .minor, .minor, .major, .major, .minor, .diminished]
        var chords = zip(scale, qualities).map { Chord(root: $0.0, quality: $0.1) }
        if !isMinor { chords.append(Chord(root: (tonic + 10) % 12, quality: .major)) }
        return chords.filter { $0.quality != .diminished }
    }

    public var name: String {
        Chord(root: tonic, quality: isMinor ? .minor : .major).name
    }
}

public struct Chord: Hashable, Sendable {
    public enum Quality: String, Sendable { case major, minor, diminished, sus4 }

    public var root: Int
    public var quality: Quality

    public init(root: Int, quality: Quality) {
        self.root = ((root % 12) + 12) % 12
        self.quality = quality
    }

    /// Clases de altura del acorde (fundamental, tercera o cuarta, quinta).
    public var tones: [Int] {
        let intervals: [Int]
        switch quality {
        case .major: intervals = [0, 4, 7]
        case .minor: intervals = [0, 3, 7]
        case .diminished: intervals = [0, 3, 6]
        case .sus4: intervals = [0, 5, 7]
        }
        return intervals.map { (root + $0) % 12 }
    }

    static let letterNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

    /// Cifrado americano (G, Em, Bb, F#m…), como el tono de la canción.
    public var name: String {
        let base = Chord.letterNames[root]
        switch quality {
        case .major: return base
        case .minor: return base + "m"
        case .diminished: return base + "°"
        case .sus4: return base + "sus4"
        }
    }
}

// MARK: - Análisis

/// De dónde salió el acorde de un compás.
public enum ChordSource: String, Sendable {
    /// De las notas MIDI de la canción.
    case midi
    /// Del audio grabado o importado.
    case audio
    /// No había material: progresión sugerida para la sección.
    case suggested
}

/// Qué instrumentos ya tiene la canción (por tipo de pista y nombre).
public enum InstrumentFamily: String, CaseIterable, Sendable {
    case drums, bass, keys, pad, guitar, vocals, strings, other
}

/// Lo que el asistente entiende de la canción: tonalidad, acordes por compás, rítmica y energía por sección.
public struct SongAnalysis: Sendable {
    public struct Section: Sendable {
        public var name: String
        public var kind: SectionKind?
        /// Compases [inicio, fin) desde el principio de la canción.
        public var bars: Range<Int>
        /// 0 (muy suave) … 1 (muy intenso).
        public var energy: Double
    }

    public var key: SongKey
    /// La tonalidad que dicen las notas, si no coincide con la del proyecto.
    public var detectedKey: SongKey?
    public var bpm: Double
    public var beatsPerBar: Int
    public var barCount: Int
    public var sections: [Section]
    /// Un acorde por compás.
    public var chords: [Chord]
    public var chordSources: [ChordSource]
    /// Peso de los golpes en cada semicorchea del compás (0…1), de lo que ya suena.
    public var rhythm: [Double]
    /// Cantidad de golpes por compás (para saber si la canción es tranquila o movida).
    public var notesPerBar: Double
    public var instruments: Set<InstrumentFamily>

    public var secondsPerBar: Double { Timeline(bpm: bpm, beatsPerBar: beatsPerBar).secondsPerBar }
    public var stepsPerBar: Int { beatsPerBar * 4 }

    public func section(atBar bar: Int) -> Section? { sections.first { $0.bars.contains(bar) } }

    /// Progresión de una sección, sin repetir acordes seguidos ("G D Em C").
    public func progression(of section: Section) -> [Chord] {
        var result: [Chord] = []
        for bar in section.bars where bar < chords.count {
            if result.last != chords[bar] { result.append(chords[bar]) }
        }
        return result
    }
}

public enum SongAnalyzer {
    /// Analiza el proyecto. `audioChroma`: perfil de alturas (12 valores) por compás leído del audio, si lo hay.
    public static func analyze(_ project: Project, audioChroma: [Int: [Double]] = [:],
                               audioOnsets: [Double] = []) -> SongAnalysis {
        let timeline = project.timeline
        let spb = timeline.secondsPerBar
        let end = max(project.contentEnd, project.sections.map(\.end).max() ?? 0, spb * 8)
        let barCount = max(1, Int((end / spb).rounded(.up)))
        let stepsPerBar = project.beatsPerBar * 4
        let stepSeconds = spb / Double(stepsPerBar)

        // Peso de cada clase de altura por compás, de las notas MIDI (duración × velocidad).
        var midiChroma = Array(repeating: Array(repeating: 0.0, count: 12), count: barCount)
        var rhythm = Array(repeating: 0.0, count: stepsPerBar)
        var onsetCount = 0
        var allPitchWeight = Array(repeating: 0.0, count: 12)
        for track in project.tracks where track.isInstrument && !track.isMuted {
            let isDrums = track.family == .drums
            for clip in track.midiClips {
                for note in clip.notes where note.start >= 0 && note.start < clip.duration {
                    let start = clip.start + note.start
                    let step = Int((start / stepSeconds).rounded())
                    rhythm[((step % stepsPerBar) + stepsPerBar) % stepsPerBar] += 1
                    onsetCount += 1
                    guard !isDrums, note.channel != 10 else { continue }
                    let end = min(clip.start + clip.duration, start + note.duration)
                    var t = start
                    while t < end - 1e-6 {
                        let bar = Int(t / spb)
                        guard bar >= 0, bar < barCount else { break }
                        let barEnd = Double(bar + 1) * spb
                        let piece = min(end, barEnd) - t
                        let weight = piece * Double(note.velocity) / 127
                        midiChroma[bar][note.pitch % 12] += weight
                        allPitchWeight[note.pitch % 12] += weight
                        t = barEnd
                    }
                }
            }
        }
        for t in audioOnsets {
            let step = Int((t / stepSeconds).rounded())
            rhythm[((step % stepsPerBar) + stepsPerBar) % stepsPerBar] += 1
            onsetCount += 1
        }
        let maxRhythm = rhythm.max() ?? 0
        if maxRhythm > 0 { rhythm = rhythm.map { $0 / maxRhythm } }

        // Tonalidad: la del proyecto; si las notas dicen claramente otra, se avisa.
        let projectKey = SongKey(parsing: project.key) ?? SongKey(tonic: 7, isMinor: false)
        var combined = allPitchWeight
        for chroma in audioChroma.values { for i in 0..<12 { combined[i] += chroma[i] } }
        var detected: SongKey?
        if combined.reduce(0, +) > 0, let best = KeyFinder.bestKey(for: combined),
           Set(best.scale) != Set(projectKey.scale),
           KeyFinder.score(best, combined) > KeyFinder.score(projectKey, combined) * 1.15 {
            detected = best
        }
        let key = projectKey

        // Secciones (o toda la canción como una).
        var sections: [SongAnalysis.Section] = project.sections.sorted { $0.start < $1.start }.map { s in
            let a = max(0, Int((s.start / spb).rounded()))
            let b = max(a + 1, min(barCount, Int((s.end / spb).rounded())))
            return SongAnalysis.Section(name: s.name, kind: s.kind, bars: a..<b, energy: s.kind.energy)
        }.filter { $0.bars.lowerBound < barCount }
        if sections.isEmpty {
            sections = [SongAnalysis.Section(name: "Canción", kind: nil, bars: 0..<barCount, energy: 0.6)]
        }

        // Un acorde por compás: el que mejor explica las notas (MIDI y audio); si no hay, la progresión sugerida.
        var chords: [Chord] = []
        var sources: [ChordSource] = []
        let candidates = key.diatonicChords
        for bar in 0..<barCount {
            var weights = midiChroma[bar]
            let midiTotal = weights.reduce(0, +)
            var source: ChordSource = .midi
            if let audio = audioChroma[bar], audio.reduce(0, +) > 0 {
                let audioTotal = audio.reduce(0, +)
                let scale = midiTotal > 0 ? midiTotal / audioTotal : 1
                for i in 0..<12 { weights[i] += audio[i] * scale }
                if midiTotal == 0 { source = .audio }
            }
            if weights.reduce(0, +) > 1e-6 {
                chords.append(ChordMatcher.best(for: weights, candidates: candidates, key: key))
                sources.append(source)
            } else {
                chords.append(Chord(root: -1, quality: .major))   // se completa abajo
                sources.append(.suggested)
            }
        }
        // Compases sin material: si la sección tiene algún acorde, repetirla; si no, progresión típica.
        for section in sections {
            let known = section.bars.filter { sources[$0] != .suggested }.map { chords[$0] }
            for (i, bar) in section.bars.enumerated() where sources[bar] == .suggested {
                if !known.isEmpty {
                    chords[bar] = known[i % known.count]
                } else {
                    let progression = ProgressionLibrary.progression(for: section.kind, key: key)
                    chords[bar] = progression[i % progression.count]
                }
            }
        }

        // Instrumentos que ya suenan (pistas con algo grabado o escrito).
        let families = Set(project.tracks.filter { !$0.isMuted && $0.end > 0 }.map(\.family))
        return SongAnalysis(key: key, detectedKey: detected, bpm: project.bpm, beatsPerBar: project.beatsPerBar,
                            barCount: barCount, sections: sections, chords: chords, chordSources: sources,
                            rhythm: rhythm, notesPerBar: Double(onsetCount) / Double(barCount), instruments: families)
    }
}

/// Encuentra la tonalidad que mejor explica un perfil de alturas (perfiles de Krumhansl).
enum KeyFinder {
    static let majorProfile = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    static let minorProfile = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    static func score(_ key: SongKey, _ weights: [Double]) -> Double {
        let profile = key.isMinor ? minorProfile : majorProfile
        var s = 0.0
        for i in 0..<12 { s += weights[(i + key.tonic) % 12] * profile[i] }
        return s
    }

    static func bestKey(for weights: [Double]) -> SongKey? {
        var best: (SongKey, Double)?
        for tonic in 0..<12 {
            for minor in [false, true] {
                let k = SongKey(tonic: tonic, isMinor: minor)
                let s = score(k, weights)
                if best == nil || s > best!.1 { best = (k, s) }
            }
        }
        guard let key = best?.0 else { return nil }
        // Mayor y su relativa menor tienen las mismas notas: gana la de la tónica que más suena.
        let relative = key.relative
        return weights[relative.tonic] > weights[key.tonic] ? relative : key
    }
}

enum ChordMatcher {
    /// El acorde de la tonalidad que más notas del compás explica (con un pequeño premio a la fundamental).
    static func best(for weights: [Double], candidates: [Chord], key: SongKey) -> Chord {
        let total = max(1e-9, weights.reduce(0, +))
        var best = candidates.first ?? Chord(root: key.tonic, quality: key.isMinor ? .minor : .major)
        var bestScore = -Double.infinity
        for chord in candidates {
            let tones = chord.tones
            var s = 0.0
            for i in 0..<12 {
                let w = weights[i] / total
                s += tones.contains(i) ? w : -w * 0.6
            }
            s += weights[chord.root] / total * 0.35
            if chord.root == key.tonic { s += 0.02 }
            if s > bestScore { bestScore = s; best = chord }
        }
        return best
    }
}

/// Progresiones típicas de alabanza por sección (en grados), para compases sin material.
enum ProgressionLibrary {
    static func progression(for kind: SectionKind?, key: SongKey) -> [Chord] {
        let degrees: [Int]
        switch kind {
        case .verse?, .intro?, .outro?: degrees = [1, 5, 6, 4]
        case .preChorus?: degrees = [4, 5, 6, 5]
        case .chorus?, .tag?, .vamp?: degrees = [4, 1, 5, 6]
        case .bridge?: degrees = [6, 4, 1, 5]
        case .interlude?: degrees = [1, 4, 6, 4]
        case nil: degrees = [1, 5, 6, 4]
        }
        let scale = key.scale
        let qualitiesMajor: [Chord.Quality] = [.major, .minor, .minor, .major, .major, .minor, .diminished]
        let qualitiesMinor: [Chord.Quality] = [.minor, .diminished, .major, .minor, .minor, .major, .major]
        let qualities = key.isMinor ? qualitiesMinor : qualitiesMajor
        return degrees.map { Chord(root: scale[$0 - 1], quality: qualities[$0 - 1] == .diminished ? .minor : qualities[$0 - 1]) }
    }
}

extension SectionKind {
    /// Energía típica de la sección en una canción de alabanza (para la intensidad de lo que se genera).
    public var energy: Double {
        switch self {
        case .intro: 0.3
        case .verse: 0.45
        case .preChorus: 0.6
        case .chorus: 0.85
        case .bridge: 0.7
        case .interlude: 0.4
        case .tag: 0.8
        case .vamp: 0.75
        case .outro: 0.3
        }
    }
}

extension Track {
    /// Familia del instrumento según el tipo de pista y el nombre (como lo haría un músico al leer la lista).
    public var family: InstrumentFamily {
        let n = name.lowercased() + " " + (instrument?.name.lowercased() ?? "")
        func has(_ words: String...) -> Bool { words.contains { n.contains($0) } }
        if has("drum", "bater", "kick", "bombo", "snare", "perc", "drumms") { return .drums }
        if has("bass", "bajo") { return .bass }
        if has("pad", "atmos", "ambient", "colchón") { return .pad }
        if has("string", "cuerda", "violin", "cello", "orquest") { return .strings }
        if has("guit", "gtr", "acúst", "acust") { return .guitar }
        if has("voz", "vox", "vocal", "coro", "choir", "cant", "lead") { return .vocals }
        if has("key", "piano", "tecla", "rhodes", "synth", "sinte", "órgano", "organ") { return .keys }
        return .other
    }
}

// MARK: - Generación de partes

/// Parte que el asistente puede sumar a la canción.
public enum ArrangementPart: String, CaseIterable, Identifiable, Sendable {
    case drums, bass, pad, keys, strings, counterMelody

    public var id: String { rawValue }

    public var family: InstrumentFamily {
        switch self {
        case .drums: .drums
        case .bass: .bass
        case .pad: .pad
        case .keys: .keys
        case .strings: .strings
        case .counterMelody: .other
        }
    }

    /// Plugin de Worship Sounds que mejor le queda (si está instalado).
    public var preferredInstrument: String {
        switch self {
        case .drums: "WorshipDrumms"
        case .bass: "WorshipBass"
        case .pad, .keys, .strings, .counterMelody: "WorshipKeys"
        }
    }

    public var color: TrackColor {
        switch self {
        case .drums: .coral
        case .bass: .amber
        case .pad: .indigo
        case .keys: .sky
        case .strings: .rose
        case .counterMelody: .mint
        }
    }
}

/// Qué tan intensa sale la parte: según cada sección (lo normal) o fija.
public enum ArrangementEnergy: String, CaseIterable, Sendable {
    case auto, soft, medium, intense

    public func value(for section: SongAnalysis.Section) -> Double {
        switch self {
        case .auto: section.energy
        case .soft: 0.3
        case .medium: 0.55
        case .intense: 0.85
        }
    }
}

/// Generador con semilla: la misma semilla da el mismo resultado; otra semilla, otra variante.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

public enum PartGenerator {
    /// Notas de la parte para los compases `bars` (tiempos relativos al primer compás del rango).
    public static func generate(_ part: ArrangementPart, analysis: SongAnalysis, bars: Range<Int>,
                                energy: ArrangementEnergy = .auto, seed: UInt64) -> [MIDINote] {
        var rng = SeededRandom(seed: seed &+ UInt64(ArrangementPart.allCases.firstIndex(of: part) ?? 0) &* 7919)
        var notes: [MIDINote] = []
        var previousVoicing: [Int] = []
        var melodyPitch: Int?
        var motif: [(step: Int, length: Int)] = []
        let bars = max(0, bars.lowerBound)..<min(analysis.barCount, max(bars.lowerBound, bars.upperBound))
        for bar in bars {
            guard let section = analysis.section(atBar: bar) ?? analysis.sections.first else { continue }
            let e = energy.value(for: section)
            let ctx = BarContext(analysis: analysis, bar: bar, offset: Double(bar - bars.lowerBound) * analysis.secondsPerBar,
                                 energy: e, section: section,
                                 isSectionStart: bar == section.bars.lowerBound,
                                 isSectionEnd: bar == section.bars.upperBound - 1,
                                 nextEnergy: analysis.section(atBar: bar + 1).map { energy.value(for: $0) })
            switch part {
            case .drums: notes += drums(ctx, &rng)
            case .bass: notes += bass(ctx, &rng)
            case .pad: notes += pad(ctx, &previousVoicing)
            case .keys: notes += keys(ctx, &rng, &previousVoicing)
            case .strings: notes += strings(ctx, &previousVoicing)
            case .counterMelody: notes += counterMelody(ctx, &rng, &melodyPitch, &motif)
            }
        }
        return notes.sorted { $0.start < $1.start }
    }

    struct BarContext {
        let analysis: SongAnalysis
        let bar: Int
        let offset: TimeInterval
        let energy: Double
        let section: SongAnalysis.Section
        let isSectionStart: Bool
        let isSectionEnd: Bool
        let nextEnergy: Double?

        var chord: Chord { analysis.chords[bar] }
        var nextChord: Chord { bar + 1 < analysis.chords.count ? analysis.chords[bar + 1] : chord }
        var steps: Int { analysis.stepsPerBar }
        var step: TimeInterval { analysis.secondsPerBar / Double(steps) }
        func time(_ s: Int) -> TimeInterval { offset + Double(s) * step }
        /// Velocidad según la energía, con un poco de variación humana.
        func velocity(_ base: Double, _ rng: inout SeededRandom, accent: Bool = false) -> Int {
            let v = base * (0.65 + energy * 0.45) + (accent ? 10 : 0) + Double.random(in: -5...5, using: &rng)
            return max(20, min(127, Int(v)))
        }
    }

    // MARK: Batería (mapa General MIDI, el de WorshipDrumms)

    static let kick = 36, snare = 38, rim = 37, closedHat = 42, openHat = 46, crash = 49, ride = 51
    static let tomHigh = 48, tomMid = 45, tomFloor = 43

    static func drums(_ c: BarContext, _ rng: inout SeededRandom) -> [MIDINote] {
        var out: [MIDINote] = []
        let s = c.steps, beat = 4
        func hit(_ pitch: Int, _ step: Int, _ vel: Int, length: Int = 1) {
            guard step >= 0, step < s else { return }
            out.append(MIDINote(pitch: pitch, velocity: vel, channel: 10, start: c.time(step), duration: c.step * Double(length)))
        }
        let e = c.energy
        let barInSection = c.bar - c.section.bars.lowerBound
        // Intro: entra en la mitad (los primeros compases, solo los otros instrumentos).
        if c.section.kind == .intro && barInSection < c.section.bars.count / 2 { return out }
        if (c.isSectionStart && e >= 0.6) || (e >= 0.75 && barInSection % 4 == 0) {
            hit(crash, 0, c.velocity(c.isSectionStart ? 108 : 96, &rng, accent: true), length: 8)
        }
        // Pre-coro: el último compás se arma (caja en corcheas y después semicorcheas, creciendo).
        if c.section.kind == .preChorus && c.isSectionEnd {
            hit(kick, 0, c.velocity(100, &rng, accent: true))
            for step in stride(from: 0, to: s / 2, by: 2) { hit(snare, step, c.velocity(70 + Double(step) * 2, &rng)) }
            for step in (s / 2)..<s { hit(snare, step, c.velocity(80 + Double(step) * 2, &rng)) }
            return out
        }
        // Coro final: bombo en cada tiempo y ride (la parte más intensa).
        if e >= 0.95 {
            for b in 0..<c.analysis.beatsPerBar { hit(kick, b * beat, c.velocity(98, &rng, accent: b == 0)) }
        }
        // Bombo: en el 1 y donde ya hay golpes fuertes en la canción (la rítmica que ya existe).
        hit(kick, 0, c.velocity(100, &rng, accent: true))
        if e >= 0.4 {
            let half = s / 2
            hit(kick, half, c.velocity(92, &rng))
            for step in 1..<s where step % 2 == 0 && step != half && c.analysis.rhythm[step] > 0.75 && e >= 0.55 {
                hit(kick, step, c.velocity(80, &rng))
            }
            if e >= 0.75, Bool.random(using: &rng) { hit(kick, half - 2, c.velocity(85, &rng)) }
        }
        // Caja o aro en 2 y 4 (o solo aro en lo suave).
        for b in stride(from: 1, to: c.analysis.beatsPerBar, by: 2) {
            if e < 0.4 { hit(rim, b * beat, c.velocity(70, &rng)) } else { hit(snare, b * beat, c.velocity(100, &rng, accent: true)) }
        }
        // Platillos: negras en lo suave, corcheas en lo medio; ride en lo más intenso (coros).
        let cymbal = e >= 0.8 ? ride : closedHat
        let every = e < 0.4 ? 4 : 2
        for step in stride(from: 0, to: s, by: every) {
            let isLastOff = step == s - 2 && e >= 0.6
            hit(isLastOff ? openHat : cymbal, step, c.velocity(step % 4 == 0 ? 78 : 62, &rng))
        }
        // Redoble al final de la sección si lo que viene es más intenso.
        if c.isSectionEnd, let next = c.nextEnergy, next > e + 0.1 {
            out.removeAll { $0.start >= c.time(s - beat) - 1e-9 && $0.pitch != kick }
            let toms = [snare, snare, tomHigh, tomHigh, tomMid, tomMid, tomFloor, tomFloor]
            for i in 0..<beat { hit(toms[(i * 2) % toms.count], s - beat + i, c.velocity(88 + Double(i) * 6, &rng)) }
        }
        return out
    }

    // MARK: Bajo

    static func bassRoot(_ pc: Int) -> Int {
        // Entre La1 (33) y Sol#2 (44).
        var p = 24 + pc
        while p < 33 { p += 12 }
        return p
    }

    static func bass(_ c: BarContext, _ rng: inout SeededRandom) -> [MIDINote] {
        var out: [MIDINote] = []
        let s = c.steps
        let root = bassRoot(c.chord.root)
        let octave = root + 12
        let fifth = root + 7 > 47 ? root - 5 : root + 7
        let nextRoot = bassRoot(c.nextChord.root)
        let scale = c.analysis.key.scale
        let barInSection = c.bar - c.section.bars.lowerBound
        // Nota vecina de la escala que lleva a la próxima fundamental (desde abajo si sube, desde arriba si baja).
        let approach: Int = {
            if nextRoot == root { return fifth }
            let candidates = (nextRoot - 3...nextRoot + 3).filter { $0 != nextRoot && scale.contains((($0 % 12) + 12) % 12) }
            return candidates.min { abs($0 - nextRoot) < abs($1 - nextRoot) } ?? nextRoot - 1
        }()
        func note(_ pitch: Int, _ step: Int, _ length: Int, _ base: Double, accent: Bool = false) {
            guard step < s else { return }
            out.append(MIDINote(pitch: pitch, velocity: c.velocity(base, &rng, accent: accent), start: c.time(step),
                                duration: c.step * Double(min(length, s - step)) * 0.94))
        }
        // Patrón fijo para toda la sección (que el bajo tenga identidad), elegido por la sección y la variante.
        var sectionRng = SeededRandom(seed: UInt64(c.section.bars.lowerBound) &* 2654435761 &+ (rng.next() & 0x3))
        let variant = Int.random(in: 0..<3, using: &sectionRng)
        let e = c.energy
        let kind = c.section.kind
        let wantsFill = c.isSectionEnd && (c.nextEnergy ?? 0) > e + 0.05

        if e < 0.38 {
            // Intro y final: redondas (y en el último compás de la intro, subida hacia el verso).
            if wantsFill {
                note(root, 0, 8, 80)
                for (i, p) in [root, root + 2, root + 4, approach].enumerated() { note(p, 8 + i * 2, 2, 72 + Double(i) * 4) }
            } else {
                note(root, 0, s, 82)
            }
            return out
        }
        switch kind {
        case .bridge?:
            // Puente: síncopa larga (negra con punto, corchea, blanca) con la quinta de color.
            note(root, 0, 6, 90, accent: true)
            note(root, 6, 4, 78)
            note(variant == 0 ? fifth : root, 10, 4, 80)
            note(approach, 14, 2, 74)
        case .preChorus?:
            // Pre-coro: negras que empujan; el último compás sube por la escala hacia el coro.
            if c.isSectionEnd {
                let run = (0..<4).map { i -> Int in
                    let degrees = (root...(nextRoot + 12)).filter { scale.contains($0 % 12) }
                    return degrees.isEmpty ? root : degrees[min(degrees.count - 1, i)]
                }
                for (i, p) in run.enumerated() { note(p, i * 4, 4, 82 + Double(i) * 5) }
            } else {
                for beat in 0..<(s / 4) { note(beat == 2 && variant == 1 ? fifth : root, beat * 4, 4, beat == 0 ? 92 : 80, accent: beat == 0) }
            }
        default:
            if e < 0.7 {
                // Verso: groove con anticipación, quinta u octava, y nota de paso al próximo acorde.
                switch variant {
                case 0:
                    note(root, 0, 6, 92, accent: true); note(root, 6, 2, 72); note(fifth, 8, 4, 80)
                    note(octave, 12, 2, 76); note(approach, 14, 2, 72)
                case 1:
                    note(root, 0, 4, 92, accent: true); note(root, 6, 2, 74); note(root, 8, 6, 84); note(approach, 14, 2, 72)
                default:
                    note(root, 0, 3, 92, accent: true); note(root, 3, 3, 72); note(fifth, 6, 2, 76)
                    note(root, 8, 6, 84); note(approach, 14, 2, 72)
                }
            } else {
                // Coro: corcheas que manejan la canción, con octavas en los contratiempos y semicorcheas al cambiar.
                for step in stride(from: 0, to: s, by: 2) {
                    var pitch = root
                    if step == 6 || (variant != 1 && step == 14) { pitch = octave }
                    if step == 14 && nextRoot != root { pitch = approach }
                    note(pitch, step, 2, step % 4 == 0 ? 96 : 80, accent: step == 0)
                }
                // Coro final: más movimiento (semicorcheas de escala cada 4 compases).
                if e >= 0.95 && barInSection % 4 == 3 {
                    out.removeAll { $0.start >= c.time(12) - 1e-9 }
                    let run = (0..<4).map { i in (root + 12 - [0, 2, 3, 5][i]) }
                    for (i, p) in run.enumerated() { note(scale.contains(p % 12) ? p : p - 1, 12 + i, 1, 86) }
                }
            }
        }
        // Fill de escala antes de una sección más intensa (las últimas cuatro semicorcheas).
        if wantsFill && kind != .preChorus {
            out.removeAll { $0.start >= c.time(s - 4) - 1e-9 }
            let up = nextRoot >= root
            var p = up ? nextRoot - 5 : nextRoot + 5
            for i in 0..<4 {
                while !scale.contains(((p % 12) + 12) % 12) { p += up ? 1 : -1 }
                note(p, s - 4 + i, 1, 80 + Double(i) * 5)
                p += up ? 1 : -1
            }
        }
        return out
    }

    // MARK: Acordes con buena conducción de voces

    /// Voicing del acorde en un rango, lo más cerca posible del anterior (sin saltos).
    static func voicing(_ chord: Chord, low: Int, high: Int, previous: [Int], voices: Int = 3) -> [Int] {
        var options: [[Int]] = []
        let tones = chord.tones
        for inversion in 0..<tones.count {
            let ordered = Array(tones[inversion...] + tones[..<inversion])
            // Octavas enteras (múltiplos de 12): así cada nota cae en su clase de altura.
            for baseOctave in stride(from: (low / 12 - 1) * 12, through: high, by: 12) {
                var v: [Int] = []
                var last = baseOctave - 1
                for pc in ordered.prefix(voices) {
                    var p = baseOctave + pc
                    while p <= last { p += 12 }
                    v.append(p)
                    last = p
                }
                if v.first! >= low && v.last! <= high { options.append(v) }
            }
        }
        guard !options.isEmpty else { return tones.map { low + $0 } }
        guard !previous.isEmpty else { return options.min { abs(center($0) - Double(low + high) / 2) < abs(center($1) - Double(low + high) / 2) }! }
        return options.min { distance($0, previous) < distance($1, previous) }!
    }

    static func center(_ v: [Int]) -> Double { Double(v.reduce(0, +)) / Double(max(1, v.count)) }
    static func distance(_ a: [Int], _ b: [Int]) -> Int {
        zip(a.sorted(), b.sorted()).reduce(0) { $0 + abs($1.0 - $1.1) } + abs(a.count - b.count) * 12
    }

    // MARK: Pad

    static func pad(_ c: BarContext, _ previous: inout [Int]) -> [MIDINote] {
        let v = voicing(c.chord, low: 52, high: 74, previous: previous, voices: c.energy >= 0.7 ? 4 : 3)
        previous = v
        let velocity = Int(45 + c.energy * 35)
        return v.map { MIDINote(pitch: $0, velocity: velocity, start: c.offset, duration: c.analysis.secondsPerBar * 0.99) }
    }

    // MARK: Keys (arpegio o acordes rítmicos)

    static func keys(_ c: BarContext, _ rng: inout SeededRandom, _ previous: inout [Int]) -> [MIDINote] {
        var out: [MIDINote] = []
        let v = voicing(c.chord, low: 60, high: 79, previous: previous)
        previous = v
        let s = c.steps
        if c.energy < 0.7 {
            // Arpegio en corcheas: sube y baja por las notas del acorde (con la octava arriba).
            let up = v + [v[0] + 12]
            let pattern = Bool.random(using: &rng) ? up + up.reversed().dropFirst().dropLast() : up + up.dropFirst()
            for (i, step) in stride(from: 0, to: s, by: 2).enumerated() {
                out.append(MIDINote(pitch: pattern[i % pattern.count], velocity: c.velocity(i == 0 ? 80 : 66, &rng),
                                    start: c.time(step), duration: c.step * 2.2))
            }
        } else {
            // Acordes con el ritmo de la canción: en el 1, la anticipación y el 3.
            for step in [0, s / 2 - 2, s / 2] {
                for p in v {
                    out.append(MIDINote(pitch: p, velocity: c.velocity(step == 0 ? 88 : 74, &rng),
                                        start: c.time(step), duration: c.step * (step == 0 ? 5.5 : 1.8)))
                }
            }
            out.append(MIDINote(pitch: bassRoot(c.chord.root) + 24, velocity: c.velocity(80, &rng), start: c.time(0),
                                duration: c.step * 7.5))
        }
        return out
    }

    // MARK: Cuerdas

    static func strings(_ c: BarContext, _ previous: inout [Int]) -> [MIDINote] {
        // Dos voces largas arriba (con la de arriba moviéndose por grado conjunto) y la fundamental abajo en lo intenso.
        let v = voicing(c.chord, low: 60, high: 82, previous: previous, voices: 3)
        previous = v
        let length = c.energy >= 0.75 ? c.analysis.secondsPerBar / 2 : c.analysis.secondsPerBar
        var out: [MIDINote] = []
        let velocity = Int(50 + c.energy * 40)
        var t = c.offset
        while t < c.offset + c.analysis.secondsPerBar - 1e-6 {
            for p in v.suffix(2) { out.append(MIDINote(pitch: p, velocity: velocity, start: t, duration: length * 0.98)) }
            if c.energy >= 0.7 {
                out.append(MIDINote(pitch: bassRoot(c.chord.root) + 12, velocity: velocity - 8, start: t, duration: length * 0.98))
            }
            t += length
        }
        return out
    }

    // MARK: Contracanto

    static func counterMelody(_ c: BarContext, _ rng: inout SeededRandom, _ last: inout Int?, _ motif: inout [(step: Int, length: Int)]) -> [MIDINote] {
        // En lo más tranquilo deja espacio a la voz: toca solo en compases pares.
        if c.energy < 0.4 && c.bar % 2 == 1 { return [] }
        let s = c.steps
        if motif.isEmpty || c.isSectionStart {
            // Un ritmo corto que se repite (como una frase), distinto con cada variante.
            let options: [[(Int, Int)]] = [
                [(0, 6), (6, 2), (8, 8)],
                [(0, 4), (4, 4), (8, 4), (12, 4)],
                [(2, 2), (4, 4), (8, 6), (14, 2)],
                [(0, 8), (10, 2), (12, 4)],
                [(0, 3), (3, 3), (6, 2), (8, 8)],
                [(4, 4), (8, 2), (10, 2), (12, 4)],
                [(0, 2), (2, 2), (4, 4), (12, 4)],
                [(0, 12), (12, 2), (14, 2)],
            ]
            motif = options[Int.random(in: 0..<options.count, using: &rng)].map { (step: $0.0 * s / 16, length: $0.1 * s / 16) }
        }
        var out: [MIDINote] = []
        let scale = c.analysis.key.scale
        // Cada variante arranca en otra nota del acorde y prefiere subir o bajar.
        let startTones = (64...79).filter { c.chord.tones.contains($0 % 12) }
        var pitch = last ?? (startTones.isEmpty ? 72 : startTones[Int.random(in: 0..<startTones.count, using: &rng)])
        let direction = Bool.random(using: &rng) ? 1 : -1
        for (i, hit) in motif.enumerated() {
            // Tiempos fuertes: nota del acorde más cercana; débiles: un paso de la escala.
            let strong = hit.step % 8 == 0
            let candidates: [Int] = strong
                ? (60...84).filter { c.chord.tones.contains($0 % 12) }
                : (60...84).filter { scale.contains($0 % 12) && $0 != pitch }
            let lean = (i % 2 == 0 ? 1 : -1) * direction
            let target = candidates.min { abs($0 - pitch - lean) < abs($1 - pitch - lean) } ?? pitch
            pitch = target
            out.append(MIDINote(pitch: pitch, velocity: c.velocity(84, &rng, accent: strong),
                                start: c.time(hit.step), duration: c.step * Double(hit.length) * 0.92))
        }
        last = pitch
        return out
    }
}

// MARK: - Sugerencias

/// Una idea concreta para la canción: qué parte sumar y por qué.
public struct ArrangementSuggestion: Identifiable, Sendable {
    public var id: ArrangementPart { part }
    public var part: ArrangementPart
    /// Más alto = más recomendado.
    public var priority: Int
}

public enum ArrangementAdvisor {
    /// Partes que más le pueden aportar a la canción, de la más recomendada a la menos.
    public static func suggestions(for analysis: SongAnalysis) -> [ArrangementSuggestion] {
        let has = analysis.instruments
        var list: [ArrangementSuggestion] = []
        func add(_ part: ArrangementPart, _ priority: Int) { list.append(ArrangementSuggestion(part: part, priority: priority)) }
        let hasBigSections = analysis.sections.contains { $0.energy >= 0.7 }
        add(.bass, has.contains(.bass) ? 2 : 10)
        add(.drums, has.contains(.drums) ? 2 : (analysis.bpm >= 60 ? 9 : 6))
        add(.pad, has.contains(.pad) ? 2 : 8)
        add(.keys, has.contains(.keys) ? 3 : (has.contains(.guitar) ? 5 : 7))
        add(.strings, has.contains(.strings) ? 2 : (hasBigSections ? 6 : 4))
        add(.counterMelody, 4)
        return list.sorted { $0.priority > $1.priority }
    }
}
