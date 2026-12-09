import SwiftUI
import WorshipDAWCore

/// Preferencias (⌘, en Mac), organizadas como las de REAPER: Audio › Dispositivo, MIDI, Teclado.
struct PreferencesView: View {
    @Bindable var app: AppModel
    @State private var tab: Tab = .audio

    enum Tab: String, CaseIterable, Identifiable {
        case general = "General"
        case audio = "Audio"
        case midi = "MIDI"
        case plugins = "Plugins"
        case keys = "Atajos"
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: "globe"
            case .audio: "hifispeaker.2"
            case .midi: "pianokeys"
            case .plugins: "puzzlepiece.extension"
            case .keys: "keyboard"
            }
        }
    }

    var body: some View {
        TabView(selection: $tab) {
            GeneralPreferences(app: app)
                .tabItem { Label(tr(Tab.general.rawValue), systemImage: Tab.general.symbol) }
                .tag(Tab.general)
            AudioPreferences(app: app)
                .tabItem { Label(tr(Tab.audio.rawValue), systemImage: Tab.audio.symbol) }
                .tag(Tab.audio)
            MIDIPreferences(app: app)
                .tabItem { Label(tr(Tab.midi.rawValue), systemImage: Tab.midi.symbol) }
                .tag(Tab.midi)
            PluginPreferences()
                .tabItem { Label(tr(Tab.plugins.rawValue), systemImage: Tab.plugins.symbol) }
                .tag(Tab.plugins)
            ShortcutsReference()
                .tabItem { Label(tr(Tab.keys.rawValue), systemImage: Tab.keys.symbol) }
                .tag(Tab.keys)
        }
        .macSheetFrame(width: 560, height: 520)
        .preferredColorScheme(.dark)
    }
}

// MARK: - Audio

struct AudioPreferences: View {
    @Bindable var app: AppModel
    private var settings: AudioSettings { app.audioSettings }

    var body: some View {
        Form {
            Section {
                Picker("Entrada", selection: binding(\.inputDeviceID)) {
                    Text("Predeterminada del sistema").tag(String?.none)
                    ForEach(settings.inputDevices) { d in
                        Text("\(d.name) (\(d.inputChannels) entradas)").tag(String?.some(d.id))
                    }
                }
                #if os(macOS)
                Picker("Salida", selection: binding(\.outputDeviceID)) {
                    Text("Predeterminada del sistema").tag(String?.none)
                    ForEach(settings.outputDevices) { d in
                        Text("\(d.name) (\(d.outputChannels) salidas)").tag(String?.some(d.id))
                    }
                }
                #else
                LabeledContent("Salida", value: settings.outputDevices.map(\.name).joined(separator: ", "))
                #endif
            } header: {
                Text("Dispositivo")
            } footer: {
                Text("Elige tu interfaz de audio. En Mac usa la misma interfaz para entrada y salida para evitar desfases.")
            }

            Section {
                Picker("Frecuencia de muestreo", selection: binding(\.sampleRate)) {
                    Text("La del dispositivo").tag(0.0)
                    ForEach(AudioSettings.sampleRates, id: \.self) { r in
                        Text(String(format: "%.1f kHz", r / 1000)).tag(r)
                    }
                }
                Picker("Tamaño de buffer", selection: binding(\.bufferSize)) {
                    Text("El del dispositivo").tag(0)
                    ForEach(AudioSettings.bufferSizes, id: \.self) { b in
                        Text("\(b) muestras").tag(b)
                    }
                }
                LabeledContent("Latencia de salida", value: settings.latencyDescription)
                LabeledContent("Canales de entrada", value: "\(settings.inputChannelCount)")
            } header: {
                Text("Solicitar al dispositivo")
            } footer: {
                Text("Buffers chicos (64–128) bajan la latencia al grabar; buffers grandes (512–1024) dan más estabilidad al mezclar con muchos plugins.")
            }

            Section {
                Toggle("Compensar la latencia que reporta el dispositivo", isOn: binding(\.useReportedLatency))
                LabeledContent("Latencia reportada (ida y vuelta)",
                               value: settings.reportedRoundTrip > 0 ? String(format: "%.1f ms", settings.reportedRoundTrip * 1000) : "—")
                Stepper(value: binding(\.manualLatencyOffsetMs), in: -200...200, step: 1) {
                    LabeledContent("Ajuste manual", value: String(format: "%+.0f ms", settings.manualLatencyOffsetMs))
                }
                Picker("Cuenta previa al grabar", selection: binding(\.countInBars)) {
                    Text("Sin cuenta").tag(0)
                    Text("1 compás").tag(1)
                    Text("2 compases").tag(2)
                }
            } header: {
                Text("Grabación")
            } footer: {
                Text("Para calibrar: graba el click con un micrófono y ajusta hasta que la toma quede alineada con la grilla. Positivo adelanta la toma.")
            }

            if let error = settings.lastError {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }

            Section {
                HStack {
                    Button("Buscar dispositivos") { settings.refreshDevices() }
                    Spacer()
                    Button("Aplicar") { app.applyAudioSettings() }
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { settings.refreshDevices() }
    }

    private func binding<T>(_ keyPath: ReferenceWritableKeyPath<AudioSettings, T>) -> Binding<T> {
        Binding(get: { settings[keyPath: keyPath] }, set: { settings[keyPath: keyPath] = $0 })
    }
}

// MARK: - MIDI

struct MIDIPreferences: View {
    @Bindable var app: AppModel
    private var midi: MIDIManager { app.midi }

    var body: some View {
        Form {
            Section {
                if midi.sources.isEmpty {
                    Text("No hay controladores MIDI conectados.")
                        .foregroundStyle(.secondary)
                }
                ForEach(midi.sources) { source in
                    Toggle(isOn: Binding(get: { source.isEnabled }, set: { midi.setEnabled($0, source: source) })) {
                        Label(source.name, systemImage: "pianokeys")
                    }
                }
                LabeledContent("Último mensaje", value: midi.lastMessage?.label ?? "—")
            } header: {
                Text("Entradas MIDI")
            } footer: {
                Text("Se detectan al conectarlos (USB, Bluetooth o red). Desactiva los que no quieras usar.")
            }

            Section {
                ForEach(MIDITarget.transportTargets, id: \.self) { target in
                    LearnRow(midi: midi, target: target)
                }
            } header: {
                Text("Transporte")
            } footer: {
                Text("Toca \"Aprender\" y mueve o presiona el control. Los faders, paneos, mute, solo y armar de cada pista se aprenden con clic derecho (o pulsación larga) en el mezclador.")
            }

            if !midi.mappings.isEmpty {
                Section("Asignaciones") {
                    ForEach(midi.mappings) { m in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(m.target.displayName)
                                Text(m.sourceLabel).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(role: .destructive) { midi.removeMapping(m.id) } label: { Image(systemName: "trash") }
                                .buttonStyle(.borderless)
                        }
                    }
                }
            }

            if let error = midi.errorMessage {
                Section { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
        .formStyle(.grouped)
        .onAppear { midi.refreshSources() }
    }
}

struct LearnRow: View {
    let midi: MIDIManager
    let target: MIDITarget

    var body: some View {
        HStack {
            Text(target.displayName)
            Spacer()
            if midi.learning == target {
                Text("Esperando MIDI…").foregroundStyle(Theme.accent2)
                Button("Cancelar") { midi.learning = nil }
            } else {
                Text(midi.mapping(for: target)?.sourceLabel ?? tr("Sin asignar"))
                    .foregroundStyle(.secondary)
                Button("Aprender") { midi.learning = target }
            }
        }
    }
}

/// Banner flotante mientras se espera un control MIDI.
struct MIDILearnBanner: View {
    let midi: MIDIManager

    var body: some View {
        if let target = midi.learning {
            HStack(spacing: 10) {
                Image(systemName: "dot.radiowaves.left.and.right")
                    .symbolEffect(.pulse)
                Text("Mueve un control MIDI para asignarlo a \(target.displayName)")
                    .font(.system(size: 13, weight: .semibold))
                Button("Cancelar") { midi.learning = nil }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Capsule().fill(Theme.elevated))
            .overlay(Capsule().strokeBorder(Theme.accent2.opacity(0.6)))
            .shadow(color: .black.opacity(0.4), radius: 12, y: 4)
            .padding(.bottom, 16)
        }
    }
}

// MARK: - Plugins (AU y VST3)

struct PluginPreferences: View {
    @State private var blocked = PluginGuard.blocked

    var body: some View {
        Form {
            Section {
                LabeledContent("Audio Units", value: "Los de macOS (se buscan solos)")
                #if os(macOS)
                let catalog = VST3Catalog.shared
                LabeledContent("VST3", value: catalog.isScanning
                               ? String(format: tr("Buscando… (%@ hasta ahora)"), "\(catalog.plugins.count)")
                               : String(format: tr("%@ (%@ instrumentos)"), "\(catalog.plugins.count)", "\(catalog.plugins(instruments: true).count)"))
                HStack {
                    Text("Carpetas: /Library/Audio/Plug-Ins/VST3 y ~/Library/Audio/Plug-Ins/VST3")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Volver a buscar") { catalog.rescan(force: true) }
                        .disabled(catalog.isScanning)
                }
                #endif
            } header: {
                Text("Formatos")
            } footer: {
                Text("Los plugins VST3 se revisan en un proceso aparte: si uno falla al cargar, Worship DAW sigue funcionando. Solo se vuelven a revisar cuando instalas o actualizas un plugin.")
            }
            if !blocked.isEmpty {
                Section {
                    ForEach(blocked.sorted { $0.value < $1.value }, id: \.key) { entry in
                        HStack {
                            Label(entry.value, systemImage: "exclamationmark.triangle")
                            Spacer()
                            Button("Volver a activar") {
                                PluginGuard.unblock(entry.key)
                                blocked = PluginGuard.blocked
                            }
                        }
                    }
                } header: {
                    Text("Desactivados (cerraron la app al cargarse)")
                } footer: {
                    Text("Al reactivarlo se vuelve a cargar la próxima vez que abras un proyecto que lo use.")
                }
            }
            #if os(macOS)
            if !VST3Catalog.shared.failures.isEmpty {
                Section("No se pudieron cargar") {
                    ForEach(VST3Catalog.shared.failures, id: \.name) { failure in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(failure.name)
                            Text(tr(failure.reason)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            #endif
        }
        .formStyle(.grouped)
    }
}

// MARK: - Atajos

struct ShortcutsReference: View {
    static let rows: [(String, String)] = [
        ("Espacio", "Reproducir / Detener (vuelve al cursor de edición)"),
        ("⌘R", "Grabar"),
        ("R", "Repetir (loop) on/off"),
        ("Inicio / Fin", "Ir al inicio / final del proyecto"),
        ("S", "Dividir ítems en el cursor"),
        ("⌘D", "Duplicar ítem"),
        ("⌫ / Supr", "Eliminar ítem"),
        ("⌘T", "Insertar pista"),
        ("M", "Insertar marcador"),
        ("1 … 9", "Ir al marcador 1 … 9"),
        ("[ / ]", "Sección / marcador anterior · siguiente"),
        ("Esc", "Quitar selección de tiempo"),
        ("+ / −", "Zoom horizontal"),
        ("← / →", "Mover el cursor un compás"),
        ("⌘Z / ⇧⌘Z", "Deshacer / Rehacer"),
        ("⌘M", "Mezclador"),
        ("⌘I", "Importar audio o MIDI (.mid)"),
        ("⌥⌘E", "Exportar MIDI (ítem o pista seleccionada)"),
        ("⌥⌘R", "Exportar mezcla WAV (Archivo › Exportar tiene MP3, MIDI y multipistas)"),
        ("⌘,", "Preferencias"),
        ("Arrastrar en la regla", "Selección de tiempo (el loop la sigue)"),
        ("Clic derecho en R", "Elegir la entrada de grabación de la pista"),
        ("Doble clic en ítem MIDI", "Abrir el editor MIDI (ventana propia)"),
        ("Editor MIDI: Q", "Cuantizar (seleccionadas o todas)"),
        ("Editor MIDI: ↑ ↓ / ⇧↑ ⇧↓", "Transponer un semitono / una octava"),
        ("Editor MIDI: ← →", "Mover notas un paso de grilla"),
        ("Editor MIDI: D / S", "Lápiz / seleccionar"),
        ("Editor MIDI: clic en la regla", "Colocar el cursor (Play arranca desde ahí; ⇧ = sin grilla)"),
    ]

    var body: some View {
        List {
            Section {
                ForEach(Self.rows, id: \.0) { row in
                    HStack {
                        Text(tr(row.0))
                            .font(Theme.mono(12, weight: .semibold))
                            .frame(width: 150, alignment: .leading)
                        Text(tr(row.1))
                    }
                }
            } footer: {
                Text("Atajos por defecto de REAPER. En Mac, Ctrl de Windows es ⌘.")
            }
        }
    }
}
