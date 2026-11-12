#if os(macOS)
import AppKit
import SwiftUI
import WorshipDAWCore

/// Ventanas del editor MIDI (como el MIDI Editor de REAPER): ventanas normales que se pueden mover,
/// agrandar, minimizar o cerrar mientras sigues editando el audio en la ventana principal.
@MainActor
final class MIDIEditorWindowManager {
    static let shared = MIDIEditorWindowManager()

    private var controllers: [UUID: MIDIEditorWindowController] = [:]

    func open(clipID: UUID, session: Session) {
        if let existing = controllers[clipID] {
            existing.bringToFront()
            return
        }
        let controller = MIDIEditorWindowController(clipID: clipID, session: session,
                                                    cascadeIndex: controllers.count) { [weak self] id in
            self?.controllers[id] = nil
        }
        controllers[clipID] = controller
        controller.show()
    }

    func close(clipID: UUID) {
        controllers[clipID]?.close()
    }

    /// Cierra los editores de ítems que ya no existen (se borró el ítem o la pista) y actualiza los títulos.
    func reconcile(with project: Project, session: Session) {
        for (id, controller) in controllers where controller.session === session {
            if let loc = project.midiClipLocation(id) {
                controller.updateTitle(clip: project.tracks[loc.track].midiClips[loc.clip].name,
                                       track: project.tracks[loc.track].name)
            } else {
                controller.close()
            }
        }
    }

    func closeAll(for session: Session) {
        for controller in controllers.values where controller.session === session { controller.close() }
    }

    func isEditorWindow(_ window: NSWindow) -> Bool {
        controllers.values.contains { $0.window === window }
    }

    /// Editor abierto de un ítem (lo usan las pruebas automáticas).
    func controller(for clipID: UUID) -> MIDIEditorWindowController? { controllers[clipID] }
}

@MainActor
final class MIDIEditorWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let clipID: UUID
    let state: PianoRollState
    private(set) weak var session: Session?
    private let onClose: (UUID) -> Void
    private var keyMonitor: Any?
    private var isClosed = false

    init(clipID: UUID, session: Session, cascadeIndex: Int, onClose: @escaping (UUID) -> Void) {
        self.clipID = clipID
        self.session = session
        self.onClose = onClose
        state = PianoRollState(session: session, clipID: clipID)
        let hosting = NSHostingController(rootView: PianoRollView(session: session, clipID: clipID, state: state))
        hosting.sizingOptions = []
        window = NSWindow(contentViewController: hosting)
        super.init()
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.contentMinSize = NSSize(width: 760, height: 420)
        window.delegate = self
        if let loc = session.project.midiClipLocation(clipID) {
            updateTitle(clip: session.project.tracks[loc.track].midiClips[loc.clip].name,
                        track: session.project.tracks[loc.track].name)
        }
        place(cascadeIndex: cascadeIndex)
        installKeyMonitor()
    }

    func show() {
        window.makeKeyAndOrderFront(nil)
    }

    func bringToFront() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window.close()
    }

    func updateTitle(clip: String, track: String) {
        let title = "Editor MIDI — \(clip)"
        if window.title != title { window.title = title }
        if window.subtitle != track { window.subtitle = track }
    }

    /// Tamaño inicial grande pero dentro de la pantalla, en cascada si hay varios abiertos.
    private func place(cascadeIndex: Int) {
        let anchor = NSApp.mainWindow ?? NSApp.keyWindow
        let visible = (anchor?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(width: min(1180, visible.width - 40), height: min(720, visible.height - 40))
        window.setContentSize(size)
        let step = CGFloat(cascadeIndex % 6) * 28
        var frame = window.frame
        frame.origin = NSPoint(x: visible.midX - frame.width / 2 + step, y: visible.midY - frame.height / 2 - step)
        frame.origin.x = min(max(frame.origin.x, visible.minX), visible.maxX - frame.width)
        frame.origin.y = min(max(frame.origin.y, visible.minY), visible.maxY - frame.height)
        window.setFrame(frame, display: false)
    }

    /// Atajos del editor (Q, ↑↓, ←→, ⌫, Espacio, ⌘A, ⌘D…) sin depender de dónde esté el foco.
    /// Van antes que los menús, así ⌘D duplica notas aquí y no el ítem del arreglo.
    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let keyEvent = event
            let handled = MainActor.assumeIsolated { self?.handle(keyEvent) ?? false }
            return handled ? nil : event
        }
    }

    private func handle(_ event: NSEvent) -> Bool {
        guard !isClosed, event.window === window, window.isKeyWindow, window.attachedSheet == nil else { return false }
        if window.firstResponder is NSTextView { return false }
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        // ⌃ y ⌥ quedan para el sistema; ⌘ solo para ⌘A / ⌘D (⌘Z, ⌘W… siguen yendo a los menús).
        guard flags.intersection([.control, .option]).isEmpty else { return false }
        let command = flags.contains(.command)
        let shift = flags.contains(.shift)
        let key: PianoRollKey
        switch event.keyCode {
        case 49: key = .space
        case 51, 117: key = .delete
        case 53: key = .escape
        case 126: key = .up
        case 125: key = .down
        case 123: key = .left
        case 124: key = .right
        default:
            guard let ch = event.charactersIgnoringModifiers?.lowercased(), ch.count == 1 else { return false }
            let typed = event.characters ?? ch
            key = .character(typed == "+" ? "+" : ch)
        }
        return state.handle(key, shift: shift, command: command)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        // Desmontar la vista: si no, el editor cerrado sigue actualizándose con cada cambio del proyecto
        // (y macOS puede fallar al recalcular una ventana que ya no está en pantalla).
        DispatchQueue.main.async { [window] in window.contentViewController = nil }
        onClose(clipID)
    }
}
#endif
