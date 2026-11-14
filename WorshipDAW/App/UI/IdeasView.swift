import SwiftUI
import WorshipDAWCore

/// "Ideas para el arreglo": analiza lo trabajado (MIDI y audio grabado) y suma partes que respetan
/// la tonalidad, el tempo, los acordes y la rítmica de la canción. Todo queda como MIDI editable.
struct IdeasView: View {
    @Bindable var session: Session
    @Environment(\.dismiss) private var dismiss
    @AppStorage("ideas.range") private var rangeRaw = Session.IdeasRange.song.rawValue
    @AppStorage("ideas.energy") private var energyRaw = ArrangementEnergy.auto.rawValue
    @State private var working: ArrangementPart?

    private var range: Session.IdeasRange { Session.IdeasRange(rawValue: rangeRaw) ?? .song }
    private var energy: ArrangementEnergy { ArrangementEnergy(rawValue: energyRaw) ?? .auto }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if session.isAnalyzingIdeas && session.ideasAnalysis == nil {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text("Escuchando la canción (MIDI y audio)…")
                        }
                        .foregroundStyle(Theme.textSecondary)
                        .padding(.vertical, 30)
                        .frame(maxWidth: .infinity)
                    } else if let analysis = session.ideasAnalysis {
                        summary(analysis)
                        options
                        suggestions(analysis)
                    }
                }
                .padding(18)
            }
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 620, minHeight: 560, idealHeight: 680)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .task {
            PluginCatalog.warmUp()          // la lista de instrumentos lista antes de "Agregar"
            await session.analyzeForIdeas()
        }
    }

    // MARK: Encabezado

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(HW.gold)
                .frame(width: 40, height: 40)
                .insetDisplay(radius: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text("Ideas para el arreglo")
                    .font(.system(size: 17, weight: .bold))
                Text("Analiza lo que grabaste y escribiste y suma partes que respetan el tono, el tempo, los acordes y la rítmica. Todo queda en MIDI para que lo edites.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
    }

    // MARK: Lo que entendió de la canción

    private func summary(_ a: SongAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lo que escuché").font(.system(size: 11, weight: .heavy)).foregroundStyle(HW.dim)
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                GridRow {
                    Text("Tonalidad").foregroundStyle(Theme.textSecondary)
                    HStack(spacing: 8) {
                        Text(a.key.name).font(.system(size: 13, weight: .bold))
                        if let detected = a.detectedKey {
                            Text(String(format: tr("las notas suenan más a %@"), detected.name))
                                .foregroundStyle(.orange)
                            Button(String(format: tr("Usar %@"), detected.name)) { session.adoptDetectedKey() }
                                .controlSize(.small)
                        }
                    }
                }
                GridRow {
                    Text("Tempo").foregroundStyle(Theme.textSecondary)
                    Text(String(format: tr("%@ BPM · %@/4 · %@ compases"), formatBPM(a.bpm), "\(a.beatsPerBar)", "\(a.barCount)"))
                }
                GridRow {
                    Text("Ritmo").foregroundStyle(Theme.textSecondary)
                    Text(rhythmDescription(a))
                }
                GridRow {
                    Text("Instrumentos").foregroundStyle(Theme.textSecondary)
                    Text(a.instruments.isEmpty ? tr("todavía no hay nada grabado o escrito")
                         : a.instruments.map(\.displayName).sorted().joined(separator: ", "))
                }
            }
            .font(.system(size: 12))
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(a.sections.enumerated()), id: \.offset) { _, section in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(section.name)
                            .font(.system(size: 11, weight: .bold))
                            .frame(width: 90, alignment: .leading)
                            .lineLimit(1)
                        Text(a.progression(of: section).map(\.name).joined(separator: "  "))
                            .font(Theme.mono(12, weight: .semibold))
                            .foregroundStyle(HW.goldHi)
                        if section.bars.allSatisfy({ a.chordSources[$0] == .suggested }) {
                            Text("(sugerida: no hay notas todavía)").font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                        }
                    }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .insetDisplay(radius: 6)
        }
    }

    private func formatBPM(_ bpm: Double) -> String {
        bpm == bpm.rounded() ? "\(Int(bpm))" : String(format: "%.1f", bpm)
    }

    private func rhythmDescription(_ a: SongAnalysis) -> String {
        let density = a.notesPerBar
        let feel = density < 4 ? tr("tranquilo") : density < 10 ? tr("medio") : tr("movido")
        let strong = a.rhythm.enumerated().filter { $0.element > 0.7 }.map(\.offset)
        let syncopated = strong.contains { $0 % 4 == 2 || $0 % 2 == 1 }
        return syncopated ? String(format: tr("%@, con contratiempos"), feel) : feel
    }

    // MARK: Opciones

    private var options: some View {
        HStack(spacing: 16) {
            Picker("Dónde", selection: $rangeRaw) {
                Text("Toda la canción").tag(Session.IdeasRange.song.rawValue)
                Text("Sección del cursor").tag(Session.IdeasRange.currentSection.rawValue)
                Text("Selección de tiempo").tag(Session.IdeasRange.timeSelection.rawValue)
            }
            .fixedSize()
            Picker("Energía", selection: $energyRaw) {
                Text("Según cada sección").tag(ArrangementEnergy.auto.rawValue)
                Text("Suave").tag(ArrangementEnergy.soft.rawValue)
                Text("Intermedia").tag(ArrangementEnergy.medium.rawValue)
                Text("Intensa").tag(ArrangementEnergy.intense.rawValue)
            }
            .fixedSize()
        }
        .font(.system(size: 12))
    }

    // MARK: Sugerencias

    private func suggestions(_ a: SongAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Qué le sumaría").font(.system(size: 11, weight: .heavy)).foregroundStyle(HW.dim)
            ForEach(ArrangementAdvisor.suggestions(for: a)) { suggestion in
                suggestionRow(suggestion, a)
            }
        }
    }

    private func suggestionRow(_ s: ArrangementSuggestion, _ a: SongAnalysis) -> some View {
        let part = s.part
        let track = session.ideaTrack(part)
        return HStack(alignment: .top, spacing: 12) {
            Image(systemName: part.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(part.color.color)
                .frame(width: 34, height: 34)
                .insetDisplay(radius: 6)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(part.displayName).font(.system(size: 13, weight: .bold))
                    if s.priority >= 7 && track == nil {
                        Text("Recomendado")
                            .font(.system(size: 9, weight: .heavy))
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(HW.gold.opacity(0.25)))
                            .foregroundStyle(HW.goldHi)
                    }
                    if track != nil {
                        Label("En la canción", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.green)
                    }
                }
                Text(part.reason(a))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let track {
                    HStack(spacing: 8) {
                        Button { session.regenerateIdea(part, range: range, energy: energy) } label: {
                            Label("Otra variante", systemImage: "dice")
                        }
                        Button { session.toggleIdeaSolo(part) } label: {
                            Label(track.isSolo ? tr("Escuchar todo") : tr("Escuchar sola"),
                                  systemImage: track.isSolo ? "speaker.wave.3" : "headphones")
                        }
                        Button {
                            if let clip = track.midiClips.first { session.openMIDIEditor(clip.id) }
                        } label: { Label("Editar", systemImage: "pianokeys") }
                        Button(role: .destructive) { session.removeIdea(part) } label: { Label("Quitar", systemImage: "trash") }
                    }
                    .controlSize(.small)
                    .padding(.top, 3)
                }
            }
            Spacer(minLength: 0)
            if track == nil {
                Button {
                    working = part
                    Task {
                        await session.addIdea(part, range: range, energy: energy)
                        working = nil
                    }
                } label: {
                    if working == part { ProgressView().controlSize(.small) } else { Text("Agregar") }
                }
                .buttonStyle(.borderedProminent)
                .tint(HW.gold)
                .disabled(working != nil)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(track != nil ? 0.06 : 0.03)))
    }

    // MARK: Pie

    private var footer: some View {
        HStack {
            Button {
                dismiss()
                NotificationCenter.default.post(name: .worshipNewAISong, object: nil)
            } label: {
                Label("Canción nueva desde cero…", systemImage: "wand.and.stars")
            }
            Button { Task { await session.analyzeForIdeas() } } label: {
                Label("Volver a analizar", systemImage: "arrow.clockwise")
            }
            .disabled(session.isAnalyzingIdeas)
            if session.isAnalyzingIdeas { ProgressView().controlSize(.small) }
            Spacer()
            Text("Play para escucharlo con la canción")
                .font(.system(size: 10.5))
                .foregroundStyle(Theme.textTertiary)
            Button { session.togglePlay() } label: {
                Image(systemName: session.isPlaying ? "stop.fill" : "play.fill")
            }
            Button("Listo") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }
}

extension ArrangementPart {
    var displayName: String {
        switch self {
        case .drums: tr("Batería")
        case .bass: tr("Bajo")
        case .pad: tr("Pad")
        case .keys: tr("Keys / arpegio")
        case .strings: tr("Cuerdas")
        case .counterMelody: tr("Contracanto")
        }
    }

    var symbol: String {
        switch self {
        case .drums: "circle.circle"
        case .bass: "waveform.path"
        case .pad: "waveform"
        case .keys: "pianokeys"
        case .strings: "music.quarternote.3"
        case .counterMelody: "music.note"
        }
    }

    /// Por qué le sirve a esta canción (con sus acordes, tempo y tonalidad).
    func reason(_ a: SongAnalysis) -> String {
        let chords = (a.sections.first.map { a.progression(of: $0) } ?? []).prefix(4).map(\.name).joined(separator: " ")
        let bpm = a.bpm == a.bpm.rounded() ? "\(Int(a.bpm))" : String(format: "%.1f", a.bpm)
        switch self {
        case .bass:
            return a.instruments.contains(.bass)
                ? tr("Ya hay bajo: esta sería otra línea, siguiendo los mismos acordes.")
                : String(format: tr("Sigue los acordes (%@) con el pulso del bombo y notas de paso entre acordes: le da piso a la canción."), chords)
        case .drums:
            return String(format: tr("Groove a %@ BPM que crece con cada sección (aro en lo suave, ride en los coros) y redobla antes de las partes más fuertes."), bpm)
        case .pad:
            return tr("Colchón de acordes largos, con voces que se mueven lo mínimo: une las secciones y llena sin tapar la voz. Elige un sonido de pad en el instrumento.")
        case .keys:
            return tr("Arpegio en corcheas en lo tranquilo y acordes con la rítmica de la canción en lo intenso.")
        case .strings:
            return tr("Notas largas arriba que suben la emoción en coros y puente (en lo intenso, también la fundamental abajo).")
        case .counterMelody:
            return String(format: tr("Una frase corta en la escala de %@ que responde a la voz; en los versos deja espacio."), a.key.name)
        }
    }
}

/// Biblioteca de sonidos de WorshipKeys (pianos, eléctricos, cuerdas). Sin ella solo suena su sintetizador.
enum WorshipKeysLibrary {
    static var isAvailable: Bool {
        let fm = FileManager.default
        let music = fm.urls(for: .musicDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Worship Sounds/WorshipKeys Library").path
        return [music, "/Volumes/EAGET/WORSHIP SOUNDS - LIBRERIAS/WorshipKeys/Libre - se puede compartir"].compactMap { $0 }.contains {
            var dir: ObjCBool = false
            return fm.fileExists(atPath: $0, isDirectory: &dir) && dir.boolValue
        }
    }
}

extension ArrangementPart {
    /// Sonido de fábrica de WorshipKeys para la parte (si se cargó WorshipKeys). Sin su biblioteca de sonidos,
    /// los de sintetizador (que siempre suenan).
    var startingSound: String? {
        let library = WorshipKeysLibrary.isAvailable
        switch self {
        case .pad: return "Synth Pad Shimmer"
        case .strings: return library ? "Cuerdas Ensemble" : "Synth Pad Shimmer"
        case .keys: return library ? "Piano Worship" : "Pluck Atmosférico"
        case .counterMelody: return "Pluck Atmosférico"
        case .bass, .drums: return nil
        }
    }

    /// Sonido General MIDI si se usa el instrumento de Apple (piano, pad cálido, cuerdas, vibráfono, bajo).
    var gmProgram: Int? {
        switch self {
        case .keys: 0
        case .pad: 89
        case .strings: 48
        case .counterMelody: 11
        case .bass: 33
        case .drums: nil
        }
    }
}

extension SongPart {
    var displayName: String {
        switch self {
        case .melody: tr("Melodía")
        case .bass: tr("Bajo")
        case .drums: tr("Batería")
        case .keys: tr("Piano")
        case .pad: tr("Pad")
        case .strings: tr("Cuerdas")
        }
    }

    var startingSound: String? {
        switch self {
        case .melody: WorshipKeysLibrary.isAvailable ? "CP80 Brillante" : "Pluck Atmosférico"
        default: arrangementPart?.startingSound
        }
    }

    /// Sonido General MIDI con el instrumento de Apple: la melodía en flauta (clara, como una voz guía).
    var gmProgram: Int? {
        switch self {
        case .melody: 73
        default: arrangementPart?.gmProgram
        }
    }
}

extension InstrumentFamily {
    var displayName: String {
        switch self {
        case .drums: tr("batería")
        case .bass: tr("bajo")
        case .keys: tr("teclados")
        case .pad: tr("pad")
        case .guitar: tr("guitarra")
        case .vocals: tr("voces")
        case .strings: tr("cuerdas")
        case .other: tr("otros")
        }
    }
}
