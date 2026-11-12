import SwiftUI
import UniformTypeIdentifiers
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

/// Editor de proyecto. En Mac/iPad: arreglo + mezclador + inspector.
/// En iPhone: transporte compacto y pestañas (Arreglo / Mezcla / En vivo / Canción).
struct EditorView: View {
    @Bindable var app: AppModel
    @Bindable var session: Session

    @State private var showMixer = false
    @State private var showInspector = true
    @State private var showImporter = false
    @State private var compactTab: CompactTab = .arrange
    @State private var inspectorSheet = false
    @State private var showPreferences = false
    @State private var showAISong = false
    /// Altura del mezclador elegida por el usuario (0 = automática: algo menos de la mitad).
    @AppStorage("editor.mixerHeight") private var storedMixerHeight: Double = 0
    /// Barra lateral izquierda (canciones, plantillas, medios y navegador de plugins).
    @AppStorage("editor.showBrowser") private var showBrowser = true
    @State private var mixerDragStart: CGFloat?
    #if os(macOS)
    @State private var keyboard = EditorKeyboardMonitor()
    #endif
    @FocusState private var editorFocused: Bool

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    private var isCompact: Bool { sizeClass == .compact }
    #else
    private let isCompact = false
    #endif

    enum CompactTab: String, CaseIterable {
        case arrange = "Arreglo"
        case mixer = "Mezcla"
        case live = "En vivo"
        case song = "Canción"

        var symbol: String {
            switch self {
            case .arrange: "rectangle.split.3x1"
            case .mixer: "slider.vertical.3"
            case .live: "square.grid.2x2.fill"
            case .song: "music.note.list"
            }
        }
    }

    var body: some View {
        Group {
            if isCompact { compactLayout } else { regularLayout }
        }
        .background(Theme.background)
        .preferredColorScheme(.dark)
        .tint(Theme.accent)
        .focusable()
        .focusEffectDisabled()
        .focused($editorFocused)
        .onAppear {
            editorFocused = true
            PluginCatalog.warmUp()
            #if os(macOS)
            keyboard.start { key in handleShortcut(key) }
            #endif
        }
        #if os(macOS)
        .onDisappear { keyboard.stop() }
        .background { WindowReader { window in keyboard.editorWindow = window } }
        #endif
        .onKeyPress(phases: .down) { press in handleKey(press) }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio, .midi], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                session.importFiles(urls: urls)
            }
        }
        .alert("Atención", isPresented: Binding(
            get: { session.errorMessage != nil },
            set: { if !$0 { session.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(session.errorMessage ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: .worshipImportAudio)) { _ in showImporter = true }
        .onReceive(NotificationCenter.default.publisher(for: .worshipToggleMixer)) { _ in
            showMixer.toggle()
        }
        .onReceive(NotificationCenter.default.publisher(for: .worshipShowPreferences)) { _ in showPreferences = true }
        .onChange(of: session.selectedTrackID) { _, _ in session.refreshLiveMIDI() }
        #if os(iOS)
        .sheet(item: Binding(get: { session.editingMIDIClipID.map(IdentifiedUUID.init) },
                             set: { session.editingMIDIClipID = $0?.id })) { item in
            PianoRollView(session: session, clipID: item.id)
        }
        #endif
        .sheet(item: $session.pluginPicker) { request in
            PluginBrowser(kind: request.kind) { plugin in session.pick(plugin, for: request) }
        }
        #if os(iOS)
        .sheet(item: $session.editingPlugin) { target in
            PluginEditorView(session: session, target: target)
        }
        #endif
        .overlay(alignment: .bottom) { MIDILearnBanner(midi: app.midi) }
        .onReceive(NotificationCenter.default.publisher(for: .worshipNewAISong)) { _ in
            // Esperar a que se cierre el panel de ideas (no se pueden mostrar dos hojas a la vez).
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { showAISong = true }
        }
        .sheet(isPresented: $showAISong) { NewAISongView(app: app) }
        .sheet(isPresented: $session.showIdeas) {
            IdeasView(session: session)
        }
        .sheet(isPresented: $showPreferences) {
            NavigationStack {
                PreferencesView(app: app)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Listo") { showPreferences = false } }
                    }
            }
        }
    }

    // MARK: Mac / iPad

    private var regularLayout: some View {
        VStack(spacing: 0) {
            TransportBar(session: session, midi: app.midi, showMixer: $showMixer, showInspector: $showInspector,
                         showBrowser: $showBrowser,
                         onClose: { app.closeSession() }, onImport: { showImporter = true })
            HStack(spacing: 0) {
                if showBrowser {
                    BrowserSidebar(app: app, session: session)
                        .frame(width: 236)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                }
                GeometryReader { geo in
                    let mixerHeight = showMixer ? resolvedMixerHeight(available: geo.size.height) : 0
                    VStack(spacing: 0) {
                        // El arreglo siempre conserva espacio: las pistas no desaparecen al abrir el mezclador.
                        ArrangementView(session: session, onShowTrackInspector: { _ in
                            withAnimation(.snappy) { showInspector = true }
                        })
                        .frame(height: max(0, geo.size.height - mixerHeight - (showMixer ? Self.dividerHeight : 0)))
                        .clipped()
                        if showMixer {
                            mixerDivider(available: geo.size.height, current: mixerHeight)
                            MixerView(session: session, midi: app.midi)
                                .frame(height: mixerHeight)
                                .clipped()
                        }
                    }
                    .frame(width: geo.size.width, alignment: .leading)
                }
                if showInspector {
                    InspectorView(session: session)
                        .frame(width: 300)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
        }
    }

    // MARK: Mezclador redimensionable

    private static let dividerHeight: CGFloat = 9
    /// Lo mínimo que conserva el arreglo: regla + unas dos pistas.
    private static let minimumArrangementHeight: CGFloat = 210

    private func mixerRange(available: CGFloat) -> ClosedRange<CGFloat> {
        let upper = max(120, available - Self.minimumArrangementHeight - Self.dividerHeight)
        let lower = min(MixerDensity.minimumMixerHeight, upper)
        return lower...upper
    }

    private func resolvedMixerHeight(available: CGFloat) -> CGFloat {
        let range = mixerRange(available: available)
        let wanted = storedMixerHeight > 0 ? CGFloat(storedMixerHeight) : available * 0.46
        return min(max(wanted, range.lowerBound), range.upperBound)
    }

    /// Barra entre el arreglo y el mezclador: arrástrala para repartir el espacio (doble clic = automático).
    private func mixerDivider(available: CGFloat, current: CGFloat) -> some View {
        ZStack {
            Theme.panel
            Capsule().fill(Theme.textTertiary.opacity(0.7)).frame(width: 44, height: 3)
        }
        .frame(height: Self.dividerHeight)
        .overlay(alignment: .top) { Rectangle().fill(Theme.strokeStrong).frame(height: 1) }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if mixerDragStart == nil { mixerDragStart = current }
                    let range = mixerRange(available: available)
                    let wanted = (mixerDragStart ?? current) - g.translation.height
                    storedMixerHeight = Double(min(max(wanted, range.lowerBound), range.upperBound))
                }
                .onEnded { _ in mixerDragStart = nil }
        )
        .onTapGesture(count: 2) { storedMixerHeight = 0 }
        #if os(macOS)
        .onHover { inside in
            if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        #endif
        .help("Arrastra para cambiar la altura del mezclador")
    }

    // MARK: iPhone

    private var compactLayout: some View {
        VStack(spacing: 0) {
            CompactTransportBar(session: session, onClose: { app.closeSession() }, onImport: { showImporter = true })
            Group {
                switch compactTab {
                case .arrange:
                    ArrangementView(session: session, headerWidth: 128, trackHeight: 64, compact: true,
                                    onShowTrackInspector: { _ in inspectorSheet = true })
                case .mixer:
                    MixerView(session: session, midi: app.midi)
                case .live:
                    LivePadsView(session: session)
                case .song:
                    ScrollView {
                        VStack(alignment: .leading, spacing: 24) {
                            SongSettingsForm(session: session)
                            Divider()
                            StructureEditor(session: session)
                        }
                        .padding(16)
                    }
                }
            }
            .frame(maxHeight: .infinity)
            compactTabBar
        }
        .sheet(isPresented: $inspectorSheet) {
            NavigationStack {
                ScrollView { TrackInspector(session: session).padding(16) }
                    .navigationTitle("Pista")
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) { Button("Listo") { inspectorSheet = false } }
                    }
            }
            .presentationDetents([.medium, .large])
            .preferredColorScheme(.dark)
        }
    }

    private var compactTabBar: some View {
        HStack(spacing: 0) {
            ForEach(CompactTab.allCases, id: \.self) { tab in
                Button {
                    withAnimation(.snappy) { compactTab = tab }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 17, weight: .semibold))
                        Text(tr(tab.rawValue))
                            .font(.system(size: 10, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .foregroundStyle(compactTab == tab ? Theme.accent : Theme.textTertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .background(Theme.panel.ignoresSafeArea(edges: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    // MARK: Atajos de teclado por defecto de REAPER (teclas sin ⌘; los de ⌘ están en los menús)

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        if press.modifiers == .command {
            // Teclado del iPad: ⌘C, ⌘X, ⌘V, ⌘A sobre los ítems.
            switch press.characters.lowercased() {
            case "c": return handleShortcut(.copy) ? .handled : .ignored
            case "x": return handleShortcut(.cut) ? .handled : .ignored
            case "v": return handleShortcut(.paste) ? .handled : .ignored
            case "a": return handleShortcut(.selectAll) ? .handled : .ignored
            default: return .ignored
            }
        }
        guard press.modifiers.isEmpty || press.modifiers == .shift else { return .ignored }
        let key: ShortcutKey
        switch press.key {
        case .space: key = .space
        case .home: key = .home
        case .end: key = .end
        case .delete, .deleteForward: key = .delete
        case .escape: key = .escape
        case .leftArrow: key = .left
        case .rightArrow: key = .right
        default: key = .character(press.characters.lowercased())
        }
        return handleShortcut(key) ? .handled : .ignored
    }

    /// Ejecuta un atajo; devuelve `false` si la tecla no es un atajo del editor.
    @discardableResult
    private func handleShortcut(_ key: ShortcutKey) -> Bool {
        let timeline = session.project.timeline
        switch key {
        case .space: session.togglePlay()
        case .home: session.returnToStart()
        case .end: session.goToEnd()
        case .delete: session.deleteSelection()
        case .escape:
            session.clearTimeSelection()
            session.selectedClipID = nil
        case .copy:
            guard !session.selectedClipIDs.isEmpty else { return false }
            session.copySelection()
        case .cut:
            guard !session.selectedClipIDs.isEmpty else { return false }
            session.cutSelection()
        case .paste:
            guard session.clipboard != nil else { return false }
            session.paste()
        case .selectAll: session.selectAllItems()
        case .left: session.seek(to: max(0, session.editCursor - timeline.secondsPerBar))
        case .right: session.seek(to: session.editCursor + timeline.secondsPerBar)
        case .character(let ch):
            if let digit = Int(ch), (1...9).contains(digit) {
                session.goToMarker(digit)
                return true
            }
            switch ch {
            case "r": session.toggleLoop()            // Repetir
            case "s": session.splitAtPlayhead()       // Dividir
            case "m": session.insertMarker()          // Marcador
            case "[": session.goToPreviousMarker()
            case "]": session.goToNextMarker()
            case "+", "=": session.zoom(by: 1.4)
            case "-": session.zoom(by: 1 / 1.4)
            default: return false
            }
        }
        return true
    }
}

/// Termina la edición de texto en curso (p. ej. el nombre de la pista en el inspector) para que
/// las teclas vuelvan a ser atajos al hacer clic en el arreglo.
@MainActor
func endTextEditing() {
    #if os(macOS)
    if let window = NSApp.keyWindow, window.firstResponder is NSTextView {
        window.makeFirstResponder(nil)
    }
    #endif
}

/// Tecla de atajo del editor, independiente de la plataforma.
enum ShortcutKey {
    case space, home, end, delete, escape, left, right
    /// ⌘C, ⌘X, ⌘V y ⌘A sobre los ítems del arreglo (en los campos de texto siguen copiando texto).
    case copy, cut, paste, selectAll
    case character(String)
}

#if os(macOS)
/// Atajos de una sola tecla (Espacio, S, M, R…) que funcionan aunque el foco esté en un botón, un fader
/// o la ventana de un plugin. No intervienen mientras se escribe en un campo de texto ni con hojas abiertas.
@MainActor
final class EditorKeyboardMonitor {
    weak var editorWindow: NSWindow?
    private var monitor: Any?
    private var handler: ((ShortcutKey) -> Bool)?

    func start(_ handler: @escaping (ShortcutKey) -> Bool) {
        self.handler = handler
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Los monitores locales siempre se llaman en el hilo principal.
            nonisolated(unsafe) let keyEvent = event
            let handled = MainActor.assumeIsolated { self?.handle(keyEvent) ?? false }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        handler = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard let handler, let window = event.window, window.isKeyWindow else { return false }
        let isSpace = event.keyCode == 49
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, !PluginWindowManager.shared.isPluginWindow(window),
           window === editorWindow, window.attachedSheet == nil, !(window.firstResponder is NSTextView) {
            // ⌘C / ⌘X / ⌘V / ⌘A: copiar, cortar, pegar y seleccionar ítems (como Ctrl+C/V en REAPER).
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": return handler(.copy)
            case "x": return handler(.cut)
            case "v": return handler(.paste)
            case "a": return handler(.selectAll)
            default: return false
            }
        }
        // Con ⌘, ⌃ o ⌥ es un atajo de menú (o del sistema), no uno de estos.
        guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return false }

        if PluginWindowManager.shared.isPluginWindow(window) {
            // En la ventana de un plugin solo Espacio controla el transporte,
            // y nunca si el plugin está usando el teclado (p. ej. nombre de un preset).
            guard isSpace, !PluginWindowManager.shared.pluginHasKeyboardFocus(in: window) else { return false }
            return handler(.space)
        }
        guard window === editorWindow, window.attachedSheet == nil else { return false }
        // Escribiendo en un campo de texto: dejar pasar la tecla.
        if window.firstResponder is NSTextView { return false }

        switch event.keyCode {
        case 49: return handler(.space)
        case 115: return handler(.home)
        case 119: return handler(.end)
        case 51, 117: return handler(.delete)
        case 53: return handler(.escape)
        case 123: return handler(.left)
        case 124: return handler(.right)
        default:
            guard let ch = event.charactersIgnoringModifiers?.lowercased(), ch.count == 1 else { return false }
            // «+» se escribe con Mayúsculas en muchos teclados.
            let typed = event.characters ?? ch
            return handler(.character(typed == "+" ? "+" : ch))
        }
    }
}

/// Entrega la ventana que contiene la vista (para saber cuál es la ventana del editor).
struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in onWindow(view?.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { [weak nsView] in onWindow(nsView?.window) }
    }
}
#endif

extension Notification.Name {
    static let worshipImportAudio = Notification.Name("worship.importAudio")
    static let worshipToggleMixer = Notification.Name("worship.toggleMixer")
    static let worshipShowPreferences = Notification.Name("worship.showPreferences")
}
