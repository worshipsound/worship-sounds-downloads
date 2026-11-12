import Foundation

/// Estilo de la canción que se escribe desde cero.
public enum SongFeel: String, CaseIterable, Identifiable, Sendable {
    /// Balada de adoración (lenta, mucho espacio).
    case ballad
    /// Tiempo medio (lo más común en la alabanza).
    case mid
    /// Movida, de celebración.
    case upbeat

    public var id: String { rawValue }

    public var defaultBPM: Double {
        switch self {
        case .ballad: 70
        case .mid: 84
        case .upbeat: 124
        }
    }
}

/// Una canción planeada: estructura, energía y acordes de cada compás (lo que después tocan todas las partes).
public struct SongPlan: Sendable {
    public struct Part: Sendable {
        public var kind: SectionKind
        public var name: String
        public var bars: Int
        public var energy: Double
        /// Las secciones del mismo tipo (los coros) comparten la melodía: así el coro se recuerda.
        public var isFinal: Bool
    }

    public var key: SongKey
    public var bpm: Double
    public var beatsPerBar: Int
    public var feel: SongFeel
    public var sections: [Part]
    public var chords: [Chord]

    public var timeline: Timeline { Timeline(bpm: bpm, beatsPerBar: beatsPerBar) }

    /// El plan como análisis, para que lo usen los mismos generadores de partes que "Ideas para el arreglo".
    public var analysis: SongAnalysis {
        var start = 0
        let sections = self.sections.map { p -> SongAnalysis.Section in
            defer { start += p.bars }
            return SongAnalysis.Section(name: p.name, kind: p.kind, bars: start..<(start + p.bars), energy: p.energy)
        }
        let steps = beatsPerBar * 4
        var rhythm = Array(repeating: 0.2, count: steps)
        for s in stride(from: 0, to: steps, by: 4) { rhythm[s] = 1 }
        if feel != .ballad { rhythm[steps / 2 - 2] = 0.8 }
        return SongAnalysis(key: key, detectedKey: nil, bpm: bpm, beatsPerBar: beatsPerBar, barCount: chords.count,
                            sections: sections, chords: chords, chordSources: Array(repeating: .suggested, count: chords.count),
                            rhythm: rhythm, notesPerBar: feel == .upbeat ? 12 : 6, instruments: [])
    }

    /// Secciones como en el proyecto (inicio y largo en segundos).
    public var songSections: [SongSection] {
        let spb = timeline.secondsPerBar
        var start = 0
        return sections.map { p in
            defer { start += p.bars }
            return SongSection(name: p.name, kind: p.kind, start: Double(start) * spb, length: Double(p.bars) * spb)
        }
    }
}

public enum SongWriter {
    /// Estructura típica de una canción de alabanza, con un coro final más intenso.
    public static func plan(key: SongKey, bpm: Double? = nil, feel: SongFeel, seed: UInt64) -> SongPlan {
        var rng = SeededRandom(seed: seed)
        let parts: [SongPlan.Part] = [
            .init(kind: .intro, name: tr("Intro"), bars: 4, energy: 0.3, isFinal: false),
            .init(kind: .verse, name: tr("Verso 1"), bars: 8, energy: 0.42, isFinal: false),
            .init(kind: .preChorus, name: tr("Pre-Coro"), bars: 4, energy: 0.62, isFinal: false),
            .init(kind: .chorus, name: tr("Coro"), bars: 8, energy: 0.8, isFinal: false),
            .init(kind: .verse, name: tr("Verso 2"), bars: 8, energy: 0.52, isFinal: false),
            .init(kind: .preChorus, name: tr("Pre-Coro"), bars: 4, energy: 0.68, isFinal: false),
            .init(kind: .chorus, name: tr("Coro"), bars: 8, energy: 0.86, isFinal: false),
            .init(kind: .bridge, name: tr("Puente"), bars: 8, energy: 0.66, isFinal: false),
            .init(kind: .chorus, name: tr("Coro final"), bars: 8, energy: 1.0, isFinal: true),
            .init(kind: .outro, name: tr("Final"), bars: 4, energy: 0.3, isFinal: false),
        ]
        // Una progresión por tipo de sección (en grados de la escala), distinta en cada canción.
        let library: [SectionKind: [[Int]]] = [
            .verse: [[1, 5, 6, 4], [1, 4, 6, 5], [6, 4, 1, 5], [1, 1, 4, 4], [1, 5, 4, 4]],
            .preChorus: [[4, 5, 6, 5], [2, 4, 5, 5], [4, 1, 5, 5], [6, 5, 4, 5]],
            .chorus: [[4, 1, 5, 6], [1, 5, 6, 4], [4, 5, 6, 1], [1, 4, 6, 5], [6, 4, 1, 5]],
            .bridge: [[6, 4, 1, 5], [4, 5, 6, 6], [6, 5, 4, 4], [4, 6, 5, 5]],
        ]
        var chosen: [SectionKind: [Int]] = [:]
        for (kind, options) in library { chosen[kind] = options[Int.random(in: 0..<options.count, using: &rng)] }
        chosen[.intro] = chosen[.chorus]
        chosen[.outro] = chosen[.chorus]

        let qualities: [Chord.Quality] = key.isMinor
            ? [.minor, .minor, .major, .minor, .minor, .major, .major]
            : [.major, .minor, .minor, .major, .major, .minor, .minor]
        func chord(_ degree: Int) -> Chord { Chord(root: key.scale[degree - 1], quality: qualities[degree - 1]) }

        var chords: [Chord] = []
        for part in parts {
            let degrees = chosen[part.kind] ?? [1, 5, 6, 4]
            for bar in 0..<part.bars {
                var degree = degrees[bar % degrees.count]
                // El pre-coro termina en el V (tensión que pide el coro); el último compás del final, en el I.
                if part.kind == .preChorus && bar == part.bars - 1 { degree = 5 }
                if part.kind == .outro && bar == part.bars - 1 { degree = 1 }
                chords.append(chord(degree))
            }
        }
        let tempo = bpm ?? feel.defaultBPM
        return SongPlan(key: key, bpm: tempo, beatsPerBar: 4, feel: feel, sections: parts, chords: chords)
    }

    /// Partes de la canción (pistas): melodía, bajo, batería, piano, pad y, si se pide, cuerdas.
    public static func parts(includeStrings: Bool) -> [SongPart] {
        var list: [SongPart] = [.melody, .bass, .drums, .keys, .pad]
        if includeStrings { list.append(.strings) }
        return list
    }

    /// Notas de una parte, compás a compás (tiempos desde el comienzo de la canción).
    public static func notes(_ part: SongPart, plan: SongPlan, seed: UInt64) -> [MIDINote] {
        let analysis = plan.analysis
        switch part {
        case .melody: return MelodyWriter.write(plan: plan, analysis: analysis, seed: seed)
        case .bass: return PartGenerator.generate(.bass, analysis: analysis, bars: 0..<analysis.barCount, seed: seed)
        case .drums: return PartGenerator.generate(.drums, analysis: analysis, bars: 0..<analysis.barCount, seed: seed)
        case .keys: return PartGenerator.generate(.keys, analysis: analysis, bars: 0..<analysis.barCount, seed: seed)
        case .pad: return PartGenerator.generate(.pad, analysis: analysis, bars: 0..<analysis.barCount, seed: seed)
        case .strings:
            // Las cuerdas entran del primer coro en adelante (en los versos dejan lugar).
            return PartGenerator.generate(.strings, analysis: analysis, bars: 0..<analysis.barCount, seed: seed)
                .filter { n in
                    let bar = Int(n.start / analysis.secondsPerBar + 1e-6)
                    return (analysis.section(atBar: bar)?.energy ?? 0) >= 0.6
                }
        }
    }
}

/// Pistas de una canción escrita desde cero.
public enum SongPart: String, CaseIterable, Identifiable, Sendable {
    case melody, bass, drums, keys, pad, strings

    public var id: String { rawValue }

    /// Parte equivalente del asistente (para nombre, color e instrumento).
    public var arrangementPart: ArrangementPart? {
        switch self {
        case .melody: nil
        case .bass: .bass
        case .drums: .drums
        case .keys: .keys
        case .pad: .pad
        case .strings: .strings
        }
    }

    public var color: TrackColor { arrangementPart?.color ?? .violet }
    public var preferredInstrument: String { arrangementPart?.preferredInstrument ?? "WorshipKeys" }
}

// MARK: - Melodía

/// Escribe la melodía principal como la cantaría alguien: frases de dos compases que preguntan y responden,
/// notas del acorde en los tiempos fuertes, pasos de la escala entre ellas, finales de frase largos y estables,
/// el coro más agudo que el verso y la misma melodía cada vez que vuelve el coro (el coro final, más arriba).
enum MelodyWriter {
    typealias Rhythm = [(step: Int, length: Int)]

    /// Ritmos de frase (dos compases = 32 semicorcheas), al estilo de una línea vocal.
    static let rhythms: [SectionKind: [Rhythm]] = [
        .verse: [
            [(2, 2), (4, 2), (6, 2), (8, 4), (12, 2), (14, 2), (16, 6), (24, 6)],
            [(0, 2), (2, 2), (4, 4), (10, 2), (12, 4), (16, 2), (18, 2), (20, 8)],
            [(2, 2), (4, 2), (6, 4), (10, 2), (12, 2), (14, 4), (18, 2), (20, 10)],
        ],
        .preChorus: [
            [(0, 2), (2, 2), (4, 2), (6, 2), (8, 4), (12, 4), (16, 2), (18, 2), (20, 2), (22, 2), (24, 8)],
            [(2, 2), (4, 2), (6, 2), (8, 2), (10, 2), (12, 4), (18, 2), (20, 2), (22, 2), (24, 8)],
        ],
        .chorus: [
            [(0, 4), (4, 4), (8, 6), (14, 2), (16, 8), (24, 4), (28, 4)],
            [(0, 6), (6, 2), (8, 4), (12, 4), (16, 10), (28, 4)],
            [(2, 2), (4, 4), (8, 4), (12, 4), (16, 6), (22, 2), (24, 8)],
        ],
        .bridge: [
            [(0, 8), (8, 4), (12, 4), (16, 12), (28, 4)],
            [(0, 6), (6, 6), (12, 4), (16, 8), (24, 8)],
        ],
    ]

    /// Registro de cada sección (más agudo en el coro).
    static func register(_ kind: SectionKind?, final: Bool) -> ClosedRange<Int> {
        switch kind {
        case .verse?: 57...72
        case .preChorus?: 60...74
        case .chorus?: final ? 65...81 : 62...77
        case .bridge?: 60...76
        default: 57...72
        }
    }

    static func write(plan: SongPlan, analysis: SongAnalysis, seed: UInt64) -> [MIDINote] {
        var notes: [MIDINote] = []
        let spb = analysis.secondsPerBar
        let step = spb / Double(analysis.stepsPerBar)
        // Un par de ritmos (A y B) por tipo de sección, fijo para toda la canción: los coros suenan iguales.
        var motifs: [SectionKind: (a: Rhythm, b: Rhythm, seed: UInt64)] = [:]
        var rng = SeededRandom(seed: seed)
        for (kind, options) in rhythms {
            let a = options[Int.random(in: 0..<options.count, using: &rng)]
            let b = options[Int.random(in: 0..<options.count, using: &rng)]
            motifs[kind] = (a, b, UInt64.random(in: 1...UInt64.max / 2, using: &rng))
        }
        var start = 0
        for part in plan.sections {
            defer { start += part.bars }
            guard let motif = motifs[part.kind] else { continue }       // intro y final: sin voz
            let range = register(part.kind, final: part.isFinal)
            // Misma semilla para el mismo tipo de sección: el coro vuelve igual (el coro final, en un registro más agudo).
            var phraseRng = SeededRandom(seed: motif.seed)
            var pitch = (range.lowerBound + range.upperBound) / 2
            let phrases = part.bars / 2
            for phrase in 0..<phrases {
                // Forma A B A C: la 1.ª y la 3.ª frase son iguales; la 2.ª pregunta y la 4.ª responde (cierra en la tónica).
                let rhythm = phrase % 2 == 0 ? motif.a : motif.b
                let isAnswer = phrase % 2 == 1
                let isLast = phrase == phrases - 1
                let peak = part.kind == .chorus && phrase == 2 ? range.upperBound - 2 : range.upperBound - 5
                if phrase == 2 { phraseRng = SeededRandom(seed: motif.seed) }
                for (i, hit) in rhythm.enumerated() {
                    let bar = start + phrase * 2 + hit.step / analysis.stepsPerBar
                    guard bar < analysis.chords.count else { continue }
                    let chord = analysis.chords[bar]
                    let position = Double(i) / Double(max(1, rhythm.count - 1))
                    // Contorno: sube hacia el medio de la frase y baja al final (arco); la respuesta baja más.
                    let arc = sin(position * .pi)
                    let target = Double(range.lowerBound + 3) + arc * Double(peak - range.lowerBound - 3) - (isAnswer ? position * 3 : 0)
                    let strong = hit.step % 4 == 0 || hit.length >= 6
                    var candidates: [Int]
                    if i == rhythm.count - 1 {
                        // Fin de frase: la pregunta queda abierta (3.ª o 5.ª), la respuesta cierra en la fundamental.
                        let wanted = isAnswer || isLast ? [chord.root] : Array(chord.tones.dropFirst())
                        candidates = range.filter { wanted.contains($0 % 12) }
                    } else if strong {
                        candidates = range.filter { chord.tones.contains($0 % 12) }
                    } else {
                        candidates = range.filter { analysis.key.contains($0) && $0 != pitch && abs($0 - pitch) <= 4 }
                    }
                    if candidates.isEmpty { candidates = range.filter { analysis.key.contains($0) } }
                    // Lo más cerca del contorno sin saltos grandes (y algo de sorpresa).
                    let jitter = Double.random(in: -1.5...1.5, using: &phraseRng)
                    pitch = candidates.min {
                        abs(Double($0) - target - jitter) + Double(max(0, abs($0 - pitch) - 5)) * 2
                            < abs(Double($1) - target - jitter) + Double(max(0, abs($1 - pitch) - 5)) * 2
                    } ?? pitch
                    let velocity = Int(70 + part.energy * 35 + (strong ? 8 : 0))
                    let t = Double(start + phrase * 2) * spb + Double(hit.step) * step
                    notes.append(MIDINote(pitch: pitch, velocity: min(127, velocity), start: t,
                                          duration: Double(hit.length) * step * 0.92))
                }
            }
        }
        return notes
    }
}
