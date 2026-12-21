#if os(macOS)
import AppKit
import AVFoundation
import SwiftUI
import WorshipDAWCore

/// Ventanas flotantes de plugins (como las ventanas FX de REAPER).
///
/// Cada plugin abre en su propia ventana, del tamaño real de su interfaz. Si la interfaz es más grande
/// que la pantalla, la ventana se ajusta a la pantalla y aparecen barras de desplazamiento, así que
/// siempre se puede ver el plugin completo. Se pueden tener varias abiertas mientras sigues trabajando.
@MainActor
final class PluginWindowManager {
    static let shared = PluginWindowManager()

    private var controllers: [UUID: PluginWindowController] = [:]

    func open(_ plugin: PluginRef, trackID: UUID, session: Session) {
        if let existing = controllers[plugin.id] {
            // Se había cerrado (oculto): vuelve a aparecer igual, con la misma interfaz.
            existing.bringToFront()
            return
        }
        let trackName = trackID == Session.masterID ? "Master" : (session.project.tracks.first { $0.id == trackID }?.name ?? "")
        let controller = PluginWindowController(plugin: plugin, trackID: trackID, trackName: trackName, session: session,
                                                cascadeIndex: controllers.count) { [weak self] id in
            self?.controllers[id] = nil
        }
        controllers[plugin.id] = controller
        controller.show()
    }

    /// Cierra las ventanas de plugins que ya no existen en el proyecto (se quitó el plugin o la pista).
    func reconcile(with project: Project) {
        guard !controllers.isEmpty else { return }
        var alive = Set(project.masterInserts.map(\.id))
        for track in project.tracks {
            for insert in track.inserts { alive.insert(insert.id) }
            if track.isInstrument, let instrument = track.instrument { alive.insert(instrument.id) }
        }
        for (id, controller) in controllers where !alive.contains(id) { controller.dispose() }
    }

    /// Al cerrar el proyecto: se descartan de verdad todas las ventanas (y las interfaces de los plugins).
    func closeAll() {
        for controller in Array(controllers.values) { controller.dispose() }
    }

    /// Ventana abierta de un plugin, si existe.
    func controller(for pluginID: UUID) -> PluginWindowController? { controllers[pluginID] }

    /// ¿Esta ventana es de un plugin? (para no robarle el teclado).
    func isPluginWindow(_ window: NSWindow) -> Bool {
        controllers.values.contains { $0.window === window }
    }

    /// ¿El plugin de esta ventana tiene el foco del teclado (p. ej. escribiendo el nombre de un preset)?
    func pluginHasKeyboardFocus(in window: NSWindow) -> Bool {
        guard let controller = controllers.values.first(where: { $0.window === window }) else { return false }
        return controller.pluginHasKeyboardFocus
    }
}

/// Contenedor con origen arriba a la izquierda: la interfaz queda anclada a la esquina superior.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

@MainActor
final class PluginWindowController: NSObject, NSWindowDelegate {
    let window: NSPanel
    private let plugin: PluginRef
    private let trackID: UUID
    private weak var session: Session?
    private let onClose: (UUID) -> Void

    private var pluginController: NSViewController?
    private(set) var pluginView: NSView?
    /// La interfaz terminó de cargar (o falló) y la ventana ya tiene su tamaño final.
    private(set) var didFinishLoading = false
    private var container: FlippedView?
    private var scrollView: NSScrollView?
    private var fillsWindow = false
    private var observers: [NSObjectProtocol] = []
    private var occlusionObserver: NSObjectProtocol?
    private var sizeObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?
    private var isAdjusting = false
    private var isClosed = false
    /// Cerrar la ventana solo la oculta (como en REAPER): muchos plugins (Arturia, por ejemplo) no vuelven a dar
    /// su interfaz si se les pide una segunda vez. Se descarta de verdad al quitar el plugin o cerrar el proyecto.
    private var allowsClose = false

    private static let minimumContent = NSSize(width: 260, height: 140)

    init(plugin: PluginRef, trackID: UUID, trackName: String, session: Session, cascadeIndex: Int,
         onClose: @escaping (UUID) -> Void) {
        self.plugin = plugin
        self.trackID = trackID
        self.session = session
        self.onClose = onClose
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 200),
                         styleMask: [.titled, .closable, .resizable],
                         backing: .buffered, defer: true)
        super.init()
        window.title = trackName.isEmpty ? plugin.name : "\(plugin.name) — \(trackName)"
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.hidesOnDeactivate = true
        window.becomesKeyOnlyIfNeeded = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.delegate = self
        window.contentMinSize = Self.minimumContent
        window.contentView = NSHostingView(rootView: PluginLoadingView(name: plugin.name, failed: false))
        position(cascadeIndex: cascadeIndex)
        // Una ventana cerrada (oculta), tapada o escondida porque la app no está al frente sigue teniendo la
        // interfaz del plugin, y muchos plugins se redibujan solos todo el tiempo (medidores, animaciones):
        // con varias ventanas así el hilo principal se llenaba (98 % medido) y el DAW se ponía lento.
        // Mientras no se ve, su contenido queda escondido y no se dibuja.
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateDrawing(occlusionKnown: true) }
        }
    }

    /// ¿La interfaz del plugin se está dibujando? (solo mientras la ventana se ve)
    var isDrawing: Bool { container?.isHidden == false }

    /// Esconde el contenido del plugin mientras la ventana no se ve, y lo vuelve a mostrar al aparecer.
    /// `occlusionKnown`: lo llama el aviso de macOS (el estado de "tapada" ya está al día; justo después de
    /// mostrar la ventana todavía no lo está, y esconderla ahí haría parpadear la interfaz).
    private func updateDrawing(occlusionKnown: Bool = false) {
        guard !isClosed, let box = container else { return }
        let visible = window.isVisible && (!occlusionKnown || window.occlusionState.contains(.visible))
        if box.isHidden == visible { box.isHidden = !visible }
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
        loadTask = Task { [weak self] in await self?.load() }
    }

    func bringToFront() {
        window.makeKeyAndOrderFront(nil)
        updateDrawing()
    }

    /// Cierra la ventana (queda oculta, lista para volver a abrirse igual).
    func close() {
        hide()
    }

    private func hide() {
        guard window.isVisible else { return }
        window.orderOut(nil)
        updateDrawing()
        // Lo que se ajustó en el plugin se guarda con el proyecto.
        session?.pluginStateChanged()
    }

    /// Descarta la ventana y la interfaz del plugin.
    func dispose() {
        allowsClose = true
        window.close()
        if !isClosed { windowWillClose(Notification(name: NSWindow.willCloseNotification)) }
    }

    var pluginHasKeyboardFocus: Bool {
        guard let pluginView, let responder = window.firstResponder as? NSView else { return false }
        return responder === pluginView || responder.isDescendant(of: pluginView)
    }

    // MARK: Carga de la interfaz

    private func load() async {
        // El plugin puede tardar en instanciarse (sobre todo instrumentos con muestras): esperar hasta 20 s.
        var unit: AVAudioUnit?
        for _ in 0..<200 {
            if Task.isCancelled || isClosed { return }
            guard let session else { return }
            if let found = session.audio.pluginUnit(trackID: trackID, pluginID: plugin.id) {
                unit = found
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !isClosed else { return }
        guard let unit, let controller = await PluginCatalog.requestViewController(for: unit), !isClosed else {
            if !isClosed {
                window.contentView = NSHostingView(rootView: PluginLoadingView(name: plugin.name, failed: true))
                didFinishLoading = true
            }
            return
        }
        embed(controller)
        didFinishLoading = true
    }

    private func embed(_ controller: NSViewController) {
        let view = controller.view
        pluginController = controller
        pluginView = view

        var size = controller.preferredContentSize
        if size.width < 40 || size.height < 40 { size = view.frame.size }
        if size.width < 40 || size.height < 40 { size = view.fittingSize }
        if size.width < 40 || size.height < 40 { size = NSSize(width: 640, height: 420) }

        // Interfaces que se adaptan al tamaño de la ventana (redimensionables por el anfitrión).
        fillsWindow = view.autoresizingMask.contains(.width) && view.autoresizingMask.contains(.height)

        let box = FlippedView(frame: NSRect(origin: .zero, size: size))
        view.translatesAutoresizingMaskIntoConstraints = true
        view.frame = NSRect(origin: .zero, size: size)
        box.addSubview(view)
        container = box

        if fillsWindow {
            box.autoresizingMask = [.width, .height]
            box.autoresizesSubviews = true
            window.contentView = box
            window.contentMaxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        } else {
            box.autoresizesSubviews = false
            let scroll = NSScrollView(frame: NSRect(origin: .zero, size: size))
            scroll.hasVerticalScroller = true
            scroll.hasHorizontalScroller = true
            scroll.autohidesScrollers = true
            scroll.borderType = .noBorder
            scroll.drawsBackground = true
            scroll.backgroundColor = NSColor(white: 0.08, alpha: 1)
            scroll.documentView = box
            scrollView = scroll
            window.contentView = scroll
        }
        // Al entrar en la ventana, algunos plugins se acomodan a otro tamaño (p. ej. u-he: informan 1042×460 y
        // al mostrarse piden 1040×500). La ventana se ajusta al tamaño final, no al que informaron antes.
        // (Las interfaces que llenan la ventana ya se estiraron al entrar: ahí vale el tamaño que pidieron.)
        let shown = fillsWindow ? controller.preferredContentSize : view.frame.size
        if shown.width >= 40 && shown.height >= 40, shown != size {
            size = shown
            if !fillsWindow { box.setFrameSize(size) }
        }
        fitWindow(to: size, keepTopLeft: true)

        // Si el plugin cambia su propio tamaño (esquina de redimensionar, cambiar de página), seguirlo.
        view.postsFrameChangedNotifications = true
        observers.append(NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: view, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pluginViewResized() }
        })
        sizeObservation = controller.observe(\.preferredContentSize, options: [.new]) { [weak self] _, change in
            guard let new = change.newValue else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.preferredSizeChanged(new) }
            }
        }
        window.makeFirstResponder(nil)
        updateDrawing()
    }

    private func pluginViewResized() {
        guard !isAdjusting, !isClosed, !fillsWindow, let view = pluginView, let box = container else { return }
        let size = view.frame.size
        guard size.width >= 40, size.height >= 40 else { return }
        isAdjusting = true
        if box.frame.size != size { box.setFrameSize(size) }
        if view.frame.origin != .zero { view.setFrameOrigin(.zero) }
        fitWindow(to: size, keepTopLeft: true)
        isAdjusting = false
    }

    private func preferredSizeChanged(_ size: NSSize) {
        guard !isAdjusting, !isClosed, size.width >= 40, size.height >= 40 else { return }
        if fillsWindow {
            isAdjusting = true
            fitWindow(to: size, keepTopLeft: true)
            isAdjusting = false
        } else if let view = pluginView, view.frame.size != size {
            view.setFrameSize(size)      // dispara pluginViewResized()
        }
    }

    /// Ajusta la ventana al tamaño de la interfaz, sin salirse de la pantalla.
    private func fitWindow(to pluginSize: NSSize, keepTopLeft: Bool) {
        let screen = window.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let chrome = window.frame.height - window.contentLayoutRect.height   // barra de título
        let available = NSSize(width: visible.width - 16, height: visible.height - chrome - 16)
        let content = NSSize(width: max(Self.minimumContent.width, min(pluginSize.width, available.width)),
                             height: max(Self.minimumContent.height, min(pluginSize.height, available.height)))
        if !fillsWindow {
            // No tiene sentido agrandar la ventana más que el plugin; achicarla sí (aparece el scroll).
            window.contentMaxSize = NSSize(width: max(pluginSize.width, Self.minimumContent.width),
                                           height: max(pluginSize.height, Self.minimumContent.height))
        }
        let topLeft = NSPoint(x: window.frame.minX, y: window.frame.maxY)
        window.setContentSize(content)
        var frame = window.frame
        if keepTopLeft { frame.origin = NSPoint(x: topLeft.x, y: topLeft.y - frame.height) }
        // Mantener la ventana completa dentro de la pantalla.
        frame.origin.x = min(max(frame.origin.x, visible.minX), max(visible.minX, visible.maxX - frame.width))
        frame.origin.y = min(max(frame.origin.y, visible.minY), max(visible.minY, visible.maxY - frame.height))
        window.setFrame(frame, display: true)
    }

    private func position(cascadeIndex: Int) {
        let anchor = NSApp.mainWindow ?? NSApp.keyWindow
        let visible = (anchor?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let step = CGFloat(cascadeIndex % 8) * 26
        let base = anchor?.frame ?? visible
        let topLeft = NSPoint(x: min(base.minX + 80 + step, visible.maxX - 200),
                              y: max(base.maxY - 90 - step, visible.minY + 200))
        window.setFrameTopLeftPoint(topLeft)
    }

    // MARK: NSWindowDelegate

    /// El botón rojo de la ventana oculta en vez de cerrar.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowsClose { return true }
        hide()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        loadTask?.cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        sizeObservation?.invalidate()
        sizeObservation = nil
        pluginView?.removeFromSuperview()
        pluginView = nil
        pluginController = nil
        window.contentView = nil
        // Lo que se ajustó en el plugin se guarda con el proyecto.
        session?.pluginStateChanged()
        onClose(plugin.id)
    }
}

private struct PluginLoadingView: View {
    let name: String
    let failed: Bool

    var body: some View {
        VStack(spacing: 10) {
            if failed {
                Image(systemName: "slider.horizontal.3").font(.system(size: 26))
                Text("\(name) no ofrece una interfaz gráfica o no terminó de cargar.")
                    .multilineTextAlignment(.center)
            } else {
                ProgressView()
                Text("Cargando \(name)…")
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.secondary)
        .padding(20)
        .frame(minWidth: 420, minHeight: 200)
        .background(Color(white: 0.08))
        .preferredColorScheme(.dark)
    }
}
#endif
