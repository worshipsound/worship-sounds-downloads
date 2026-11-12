import SwiftUI
import WorshipDAWCore

/// "Crear canción con IA": escribe una canción completa en MIDI (intro, versos, pre-coros, coros, puente,
/// coro final más intenso y final) con melodía, bajo, batería, piano, pad y, si se quiere, cuerdas.
struct NewAISongView: View {
    @Bindable var app: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var key = "G"
    @State private var feel: SongFeel = .mid
    @State private var bpm: Double = SongFeel.mid.defaultBPM
    @State private var includeStrings = false
    @State private var isWriting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(HW.gold)
                    .frame(width: 40, height: 40)
                    .insetDisplay(radius: 8)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Crear canción con IA").font(.system(size: 17, weight: .bold))
                    Text("Intro, versos, pre-coros, coros, puente, un coro final más intenso y el final, con melodía, bajo, batería, piano y pad. Todo en MIDI: después la editas como quieras.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(18)
            Divider()
            Form {
                TextField("Nombre", text: $name, prompt: Text("Canción nueva (IA)"))
                Picker("Tonalidad", selection: $key) {
                    ForEach(MusicalKey.all, id: \.self) { Text($0).tag($0) }
                }
                Picker("Estilo", selection: $feel) {
                    Text("Balada").tag(SongFeel.ballad)
                    Text("Tiempo medio").tag(SongFeel.mid)
                    Text("Movida").tag(SongFeel.upbeat)
                }
                .onChange(of: feel) { _, f in bpm = f.defaultBPM }
                Stepper(value: $bpm, in: 50...160, step: 1) {
                    Text(String(format: tr("Tempo: %@ BPM"), "\(Int(bpm))"))
                }
                Toggle("Sumar cuerdas (desde el primer coro)", isOn: $includeStrings)
            }
            .formStyle(.grouped)
            .disabled(isWriting)
            Divider()
            HStack {
                if isWriting {
                    ProgressView().controlSize(.small)
                    Text("Escribiendo la canción…").foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button("Cancelar") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isWriting)
                Button("Crear canción") {
                    isWriting = true
                    Task {
                        await app.createAISong(name: name, key: SongKey(parsing: key) ?? SongKey(tonic: 7, isMinor: false),
                                               bpm: bpm, feel: feel, includeStrings: includeStrings)
                        isWriting = false
                        dismiss()
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(HW.gold)
                .keyboardShortcut(.defaultAction)
                .disabled(isWriting)
            }
            .padding(14)
        }
        .frame(minWidth: 480, idealWidth: 520, minHeight: 470)
        .background(Theme.background)
        .preferredColorScheme(.dark)
    }
}

extension Notification.Name {
    static let worshipNewAISong = Notification.Name("worship.newAISong")
}
