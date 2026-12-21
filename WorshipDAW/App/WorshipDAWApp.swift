import SwiftUI
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

struct WorshipDAWApp: App {
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView(app: app)
                #if os(macOS)
                .frame(minWidth: 1000, minHeight: 640)
                #endif
        }
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button("Deshacer") { app.session?.undo() }
                    .keyboardShortcut("z", modifiers: .command)
                    .disabled(app.session?.canUndo != true)
                Button("Rehacer") { app.session?.redo() }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
                    .disabled(app.session?.canRedo != true)
            }
            CommandGroup(after: .newItem) {
                Button("Importar audio o MIDI…") {
                    NotificationCenter.default.post(name: .worshipImportAudio, object: nil)
                }
                .keyboardShortcut("i", modifiers: .command)
                .disabled(app.session == nil)
                Menu("Exportar") {
                    Button("Mezcla WAV") { app.session?.export(.wav) }
                        .keyboardShortcut("r", modifiers: [.command, .option])
                    Button("Mezcla MP3") { app.session?.export(.mp3) }
                    Button("MIDI por separado (cada pista)") { app.session?.export(.midi) }
                    Button("Multipistas (cada pista en WAV)") { app.session?.export(.stems) }
                    Divider()
                    Button("MIDI del ítem o pista seleccionada…") { app.session?.exportSelectedMIDI() }
                        .keyboardShortcut("e", modifiers: [.command, .option])
                    Button("Abrir la carpeta de exportaciones") { app.session?.showExportsFolder() }
                }
                .disabled(app.session == nil || app.session?.exportProgress != nil)
                Button("Guardar proyecto") { app.session?.saveNow() }
                    .keyboardShortcut("s", modifiers: .command)
                    .disabled(app.session == nil)
                Button("Cerrar proyecto") { app.closeSession() }
                    .keyboardShortcut("w", modifiers: [.command, .shift])
                    .disabled(app.session == nil)
            }
            #if os(macOS)
            // ⌘M abre el mezclador, como en REAPER (reemplaza "Minimizar").
            CommandGroup(replacing: .windowSize) {
                Button("Mezclador") {
                    NotificationCenter.default.post(name: .worshipToggleMixer, object: nil)
                }
                .keyboardShortcut("m", modifiers: .command)
            }
            #else
            CommandGroup(replacing: .appSettings) {
                Button("Preferencias…") {
                    NotificationCenter.default.post(name: .worshipShowPreferences, object: nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            #endif
            CommandMenu("Transporte") {
                Button("Reproducir / Detener   (Espacio)") { app.session?.togglePlay() }
                    .disabled(app.session == nil)
                Button("Grabar") { app.session?.toggleRecord() }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(app.session == nil)
                Button("Repetir   (R)") { app.session?.toggleLoop() }
                    .disabled(app.session == nil)
                Button("Metrónomo") { app.session?.edit { $0.isClickEnabled.toggle() } }
                    .disabled(app.session == nil)
                Divider()
                Button("Ir al inicio   (Inicio)") { app.session?.returnToStart() }
                Button("Ir al final   (Fin)") { app.session?.goToEnd() }
                Button("Marcador anterior   ([)") { app.session?.goToPreviousMarker() }
                Button("Marcador siguiente   (])") { app.session?.goToNextMarker() }
                Button("Insertar marcador   (M)") { app.session?.insertMarker() }
            }
            CommandMenu("Pista") {
                Button("Crear canción con IA…") { NotificationCenter.default.post(name: .worshipNewAISong, object: nil) }
                    .disabled(app.session == nil)
                Button("Ideas para el arreglo…") { app.session?.showIdeas = true }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(app.session == nil)
                Divider()
                Button("Insertar pista nueva") { app.session?.addTrack() }
                    .keyboardShortcut("t", modifiers: .command)
                    .disabled(app.session == nil)
                Button("Insertar pista de instrumento (MIDI)") { app.session?.addTrack(role: .instrument) }
                    .keyboardShortcut("t", modifiers: [.command, .shift])
                    .disabled(app.session == nil)
                Button("Insertar pista de envío (reverb, delay…)") { app.session?.addTrack(role: .bus) }
                    .keyboardShortcut("t", modifiers: [.command, .option])
                    .disabled(app.session == nil)
                Button("Enviar la pista seleccionada a una pista de envío nueva") {
                    if let s = app.session, let id = s.selectedTrackID { s.createSendTrack(from: id) }
                }
                .disabled(app.session?.selectedTrackID == nil)
                Divider()
                Button("Agregar plugin al master…") { app.session?.chooseMasterInsert() }
                    .disabled(app.session == nil)
                Button("Armar / desarmar pista seleccionada") {
                    if let s = app.session, let id = s.selectedTrackID { s.updateTrack(id) { $0.isArmed.toggle() } }
                }
                .disabled(app.session?.selectedTrackID == nil)
            }
            CommandMenu("Ítem") {
                Button("Dividir en el cursor   (S)") { app.session?.splitAtPlayhead() }
                Button("Dividir en la selección de tiempo") { app.session?.splitAtTimeSelection() }
                    .disabled(app.session?.hasTimeSelection != true)
                Divider()
                // Sin atajo de menú: ⌘C/⌘X/⌘V los atiende el editor (así en los campos de texto siguen copiando texto).
                Button("Copiar ítems   (⌘C)") { app.session?.copySelection() }
                    .disabled(app.session?.selectedClipIDs.isEmpty != false)
                Button("Cortar ítems   (⌘X)") { app.session?.cutSelection() }
                    .disabled(app.session?.selectedClipIDs.isEmpty != false)
                Button("Pegar en el cursor   (⌘V)") { app.session?.paste() }
                    .disabled(app.session?.clipboard == nil)
                Button("Seleccionar todos los ítems   (⌘A)") { app.session?.selectAllItems() }
                Divider()
                Button("Invertir (reversa)") {
                    if let s = app.session { s.reverseClips(s.selectedClipIDs.filter { s.project.clipLocation($0) != nil }) }
                }
                .disabled(app.session?.selectedClipIDs.isEmpty != false)
                Menu("Canales") {
                    ForEach(ClipChannelMode.allCases, id: \.self) { mode in
                        Button(mode.displayName) {
                            if let s = app.session {
                                s.setChannelMode(mode, for: s.selectedClipIDs.filter { s.project.clipLocation($0) != nil })
                            }
                        }
                    }
                }
                .disabled(app.session?.selectedClipIDs.isEmpty != false)
                Button("Aplicar los efectos prendidos de la pista") {
                    if let s = app.session { s.applyTrackFX(to: s.selectedClipIDs.filter { s.project.clipLocation($0) != nil }) }
                }
                .disabled(app.session?.selectedClipIDs.isEmpty != false)
                Divider()
                Toggle("Imán (ajustar a la grilla)", isOn: Binding(get: { app.session?.snapEnabled ?? false },
                                                                   set: { app.session?.snapEnabled = $0 }))
                    .disabled(app.session == nil)
                Divider()
                Button("Duplicar") { app.session?.duplicateSelection() }
                    .keyboardShortcut("d", modifiers: .command)
                Button("Eliminar   (⌫)") { app.session?.deleteSelection() }
                Divider()
                Button("Acercar   (+)") { app.session?.zoom(by: 1.4) }
                Button("Alejar   (−)") { app.session?.zoom(by: 1 / 1.4) }
            }
        }

        #if os(macOS)
        Settings {
            PreferencesView(app: app)
        }
        #endif
    }
}

struct RootView: View {
    @Bindable var app: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if let session = app.session {
                EditorView(app: app, session: session)
                    .id(session.url)
                    .transition(.opacity)
            } else {
                HomeView(app: app)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: app.session?.url)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        #if os(macOS)
        .worshipLicense()                     // prueba de 3 meses / licencia (UI/LicenseViews.swift)
        #endif
        .alert("Error", isPresented: Binding(
            get: { app.errorMessage != nil },
            set: { if !$0 { app.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.errorMessage ?? "")
        }
        .onChange(of: scenePhase) { _, phase in
            // Al pasar a segundo plano se guarda de inmediato; al perder el foco (p. ej. al usar la ventana
            // de un plugin), basta con el autoguardado en segundo plano.
            switch phase {
            case .background: app.session?.saveNow()
            case .inactive: app.session?.scheduleSave()
            default: break
            }
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            app.session?.saveNow()
        }
        #endif
    }
}
