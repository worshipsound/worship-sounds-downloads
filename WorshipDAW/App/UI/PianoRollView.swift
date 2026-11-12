import SwiftUI
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

/// Editor MIDI (piano roll), al estilo del MIDI Editor de REAPER:
/// teclado a la izquierda, notas en la grilla, carril de velocidad abajo y cuantización.
struct PianoRollView: View {
    @Bindable var session: Session
    let clipID: UUID
    @Environment(\.dismiss) private var dismiss

    enum Tool: String, CaseIterable, Identifiable {
        case select, draw
        #if os(iOS)
        case hand
        #endif
        var id: String { rawValue }
        var label: String {
            switch self {
            case .select: tr("Seleccionar")
            case .draw: tr("Dibujar")
            #if os(iOS)
            case .hand: tr("Mover vista")
            #endif
            }
        }
        var symbol: String {
            switch self {
            case .select: "cursorarrow"
            case .draw: "pencil"
            #if os(iOS)
            case .hand: "hand.draw"
            #endif
            }
        }
    }

    /// Gesto en curso (para mostrar la vista previa antes de confirmar).
    enum DragAction {
        case move(ids: Set<UUID>, dt: TimeInterval, semitones: Int)
        case resize(ids: Set<UUID>, dt: TimeInterval)
        case draw(pitch: Int, start: TimeInterval, end: TimeInterval)
        case marquee(CGRect)
    }

    static let rowH: CGFloat = 14
    static let keyW: CGFloat = 64
    static let velocityH: CGFloat = 86
    static let rulerH: CGFloat = 22

    /// Selección, herramienta, grilla y zoom viven en `state` para que el teclado y los menús de la ventana
    /// del editor actúen sobre ellos aunque el foco no esté en la grilla.
    @State private var state: PianoRollState
    private var selection: Set<UUID> {
        get { state.selection }
        nonmutating set { state.selection = newValue }
    }
    private var tool: Tool { state.tool }
    private var grid: MIDIGrid { state.grid }
    private var pps: Double { state.pps }
    @State private var visibleRect: CGRect = .zero
    @State private var scrollPosition: ScrollPosition
    /// Tamaño visible de la grilla: el contenido nunca es más angosto (si no, la grilla se centra y se corre de la regla).
    @State private var viewportSize: CGSize = .zero
    @State private var didScrollToNotes = false
    @State private var action: DragAction?
    /// Nota que se arrastra: suena en cada tono nuevo al moverla arriba o abajo (como en REAPER).
    @State private var draggedNote: (pitch: Int, velocity: Int)?
    @State private var lastTap: (id: UUID, time: Date)?
    /// Último clic en un espacio vacío (para reconocer el doble clic que crea una nota).
    @State private var lastEmptyTap: (point: CGPoint, time: Date)?
    @State private var velocityDragging = false
    @FocusState private var focused: Bool

    init(session: Session, clipID: UUID, state: PianoRollState? = nil) {
        _session = Bindable(wrappedValue: session)
        self.clipID = clipID
        _state = State(initialValue: state ?? PianoRollState(session: session, clipID: clipID))
        // Centrar verticalmente en las notas del ítem (o en Do4).
        let center = session.midiClip(clipID).map { ($0.clip.pitchRange.lowerBound + $0.clip.pitchRange.upperBound) / 2 } ?? 60
        let y = max(0, CGFloat(127 - center) * Self.rowH - 220)
        _scrollPosition = State(initialValue: ScrollPosition(point: CGPoint(x: 0, y: y)))
    }

    private var located: (track: Track, clip: MIDIClip)? { session.midiClip(clipID) }
    private var gridSeconds: TimeInterval { state.gridSeconds }

    var body: some View {
        VStack(spacing: 0) {
            if let located {
                toolbar(located)
                editor(located)
            } else {
                ContentUnavailableView("El ítem MIDI ya no existe", systemImage: "pianokeys")
                Button("Cerrar") { closeEditor() }.padding()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.background)
        .preferredColorScheme(.dark)
        #if os(macOS)
        .frame(minWidth: 760, minHeight: 420)
        #else
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onKeyPress(phases: .down) { handleKey($0) }
        #endif
    }

    private func closeEditor() {
        session.closeMIDIEditor(clipID)
        #if os(iOS)
        dismiss()
        #endif
    }

    // MARK: - Barra de herramientas

    private func toolbar(_ located: (track: Track, clip: MIDIClip)) -> some View {
        VStack(spacing: 0) {
            // Fila 1: ítem, herramientas, vista y transporte
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(located.clip.name).font(Theme.display(14, weight: .bold)).lineLimit(1)
                    Text("\(located.track.instrument?.name ?? located.track.name) · \(located.clip.notes.count) notas")
                        .font(.system(size: 11)).foregroundStyle(Theme.textSecondary).lineLimit(1)
                }
                .frame(minWidth: 110, maxWidth: 220, alignment: .leading)

                Picker("Herramienta", selection: $state.tool) {
                    ForEach(Tool.allCases) { t in Label(t.label, systemImage: t.symbol).tag(t) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .help("Seleccionar (S) o dibujar notas (D)")

                Picker("Grilla", selection: $state.grid) {
                    ForEach(MIDIGrid.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                .help("Grilla para dibujar, mover y cuantizar")

                Spacer(minLength: 0)

                Button { state.zoom(by: 1 / 1.4) } label: { Image(systemName: "minus.magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Alejar (−)")
                Button { state.zoom(by: 1.4) } label: { Image(systemName: "plus.magnifyingglass") }
                    .buttonStyle(.borderless)
                    .help("Acercar (+)")
                Button { state.togglePlayFromClip() } label: {
                    Image(systemName: session.isPlaying ? "stop.fill" : "play.fill")
                        .frame(width: 18)
                }
                .buttonStyle(.bordered)
                .help("Reproducir desde el cursor (Espacio). Clic en la regla para colocarlo.")
                Button { session.exportMIDI(clipID: clipID) } label: {
                    Label("Exportar MIDI…", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .help("Guardar este ítem como archivo .mid")
                Button(tr(closeLabel)) { closeEditor() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Rectangle().fill(Theme.stroke).frame(height: 1)

            // Fila 2: edición, siempre a la vista
            HStack(spacing: 8) {
                Button { state.quantize() } label: { Label("Cuantizar", systemImage: "metronome") }
                    .buttonStyle(.bordered)
                    .help("Lleva las notas a la grilla (\(grid.rawValue)). Atajo: Q")
                Picker("Intensidad", selection: $state.strength) {
                    Text("100 %").tag(1.0)
                    Text("75 %").tag(0.75)
                    Text("50 %").tag(0.5)
                    Text("25 %").tag(0.25)
                }
                .labelsHidden()
                .fixedSize()
                .help("Intensidad de la cuantización")
                Toggle("Duración", isOn: $state.quantizeLengths)
                    .toggleStyle(.button)
                    .help("Cuantizar también el largo de las notas")

                Divider().frame(height: 18)

                Text("Transponer").foregroundStyle(Theme.textSecondary)
                HStack(spacing: 2) {
                    transposeButton("−8va", -12, help: "Bajar una octava (⇧↓)")
                    transposeButton("−1", -1, help: "Bajar un semitono (↓)")
                    transposeButton("+1", 1, help: "Subir un semitono (↑)")
                    transposeButton("+8va", 12, help: "Subir una octava (⇧↑)")
                }

                Divider().frame(height: 18)

                Button("Legato") { state.legato() }
                    .buttonStyle(.bordered)
                    .help("Alarga cada nota hasta la siguiente")
                Button { state.duplicate() } label: { Image(systemName: "plus.square.on.square") }
                    .buttonStyle(.bordered)
                    .disabled(selection.isEmpty)
                    .help("Duplicar notas seleccionadas (⌘D)")
                Button(role: .destructive) { state.deleteSelected() } label: { Image(systemName: "trash") }
                    .buttonStyle(.bordered)
                    .disabled(selection.isEmpty)
                    .help("Eliminar notas seleccionadas (⌫)")

                Spacer(minLength: 0)

                Text(selection.isEmpty ? tr("Sin selección: se aplica a todas las notas")
                                       : String(format: tr(selection.count == 1 ? "%@ seleccionada" : "%@ seleccionadas"),
                                                "\(selection.count)"))
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .font(.system(size: 12, weight: .medium))
        .controlSize(.small)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    private var closeLabel: String {
        #if os(macOS)
        "Cerrar"
        #else
        "Listo"
        #endif
    }

    private func transposeButton(_ title: String, _ semitones: Int, help: String) -> some View {
        Button(tr(title)) { state.transpose(semitones) }
            .buttonStyle(.bordered)
            .help(tr(help))
    }

    // MARK: - Editor

    private func editor(_ located: (track: Track, clip: MIDIClip)) -> some View {
        let clip = located.clip
        let contentWidth = max(CGFloat((clip.duration + session.project.timeline.secondsPerBar * 2) * pps), viewportSize.width)
        let contentHeight = CGFloat(128) * Self.rowH
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: Self.keyW, height: Self.rulerH)
                ruler(clip)
                    .frame(height: Self.rulerH)
                    .frame(maxWidth: .infinity)
                    .clipped()
            }
            .background(Theme.panel)
            HStack(spacing: 0) {
                // minHeight 0: el teclado mide 128 teclas; sin esto empuja la barra y el carril de velocidad fuera de la ventana.
                keyboard(trackID: located.track.id)
                    .frame(width: Self.keyW)
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
                ScrollView([.horizontal, .vertical]) {
                    ZStack(alignment: .topLeading) {
                        Color.clear.frame(width: contentWidth, height: contentHeight)
                        gridAndNotes(clip, trackColor: located.track.color.color)
                            .frame(width: max(1, visibleRect.width), height: max(1, visibleRect.height))
                            .offset(x: visibleRect.minX, y: visibleRect.minY)
                            .allowsHitTesting(false)
                    }
                    .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
                    .contentShape(Rectangle())
                    .modifier(EditGestures(enabled: isEditTool, onDrag: { dragChanged($0, clip: clip, trackID: located.track.id) },
                                           onEnd: { dragEnded($0, clip: clip, trackID: located.track.id) },
                                           onTap: { tap(at: $0, clip: clip, trackID: located.track.id) }))
                }
                .scrollPosition($scrollPosition)
                .onScrollGeometryChange(for: CGRect.self) { $0.visibleRect } action: { _, r in visibleRect = r }
                .onScrollGeometryChange(for: CGSize.self) { $0.containerSize } action: { _, size in
                    viewportSize = size
                    scrollToNotesOnce(clip, viewportHeight: size.height)
                }
            }
            velocityLane(clip)
                .frame(height: Self.velocityH)
        }
    }

    /// Al abrir, centra la vista en las notas del ítem (o en Do4 si está vacío).
    private func scrollToNotesOnce(_ clip: MIDIClip, viewportHeight: CGFloat) {
        guard !didScrollToNotes, viewportHeight > 0 else { return }
        didScrollToNotes = true
        let range = clip.notes.isEmpty ? 60...60 : clip.pitchRange
        let center = CGFloat(127 - (range.lowerBound + range.upperBound) / 2) * Self.rowH
        let y = min(max(0, center - viewportHeight / 2), CGFloat(128) * Self.rowH - viewportHeight)
        DispatchQueue.main.async { scrollPosition.scrollTo(point: CGPoint(x: 0, y: max(0, y))) }
    }

    private var isEditTool: Bool {
        #if os(iOS)
        tool != .hand
        #else
        true
        #endif
    }

    /// Notas como se ven ahora (incluye la vista previa del gesto en curso).
    private func displayedNotes(_ clip: MIDIClip) -> [MIDINote] {
        var notes = clip.notes
        switch action {
        case .move(let ids, let dt, let semis):
            for i in notes.indices where ids.contains(notes[i].id) {
                notes[i].start = max(0, notes[i].start + dt)
                notes[i].pitch = max(0, min(127, notes[i].pitch + semis))
            }
        case .resize(let ids, let dt):
            for i in notes.indices where ids.contains(notes[i].id) {
                notes[i].duration = max(minimumLength, notes[i].duration + dt)
            }
        case .draw(let pitch, let start, let end):
            notes.append(MIDINote(id: UUID(), pitch: pitch, velocity: 100, start: start, duration: end - start))
        default:
            break
        }
        return notes
    }

    private var minimumLength: TimeInterval { max(0.01, gridSeconds / 4) }

    private func gridAndNotes(_ clip: MIDIClip, trackColor: Color) -> some View {
        let notes = displayedNotes(clip)
        let rect = visibleRect
        let timeline = session.project.timeline
        let pps = self.pps
        let grid = gridSeconds
        let selection = self.selection
        let action = self.action
        let playheadX = CGFloat((session.playhead - clip.start) * pps)
        let editCursorX = CGFloat((session.editCursor - clip.start) * pps)
        let isPlaying = session.isPlaying
        return Canvas { ctx, size in
            ctx.translateBy(x: -rect.minX, y: -rect.minY)
            // Filas: teclas negras más oscuras, línea en cada Do
            let firstRow = max(0, Int(rect.minY / Self.rowH))
            let lastRow = min(127, Int(rect.maxY / Self.rowH) + 1)
            if firstRow <= lastRow {
                for row in firstRow...lastRow {
                    let pitch = 127 - row
                    let y = CGFloat(row) * Self.rowH
                    let r = CGRect(x: rect.minX, y: y, width: rect.width, height: Self.rowH)
                    ctx.fill(Path(r), with: .color(MIDINote.isBlackKey(pitch) ? Theme.lane : Theme.laneAlt))
                    if pitch % 12 == 0 {
                        ctx.fill(Path(CGRect(x: rect.minX, y: y + Self.rowH - 1, width: rect.width, height: 1)),
                                 with: .color(Color.white.opacity(0.12)))
                    }
                }
            }
            // Fin del ítem
            let endX = CGFloat(clip.duration * pps)
            if endX < rect.maxX {
                ctx.fill(Path(CGRect(x: endX, y: rect.minY, width: rect.maxX - endX, height: rect.height)),
                         with: .color(Color.black.opacity(0.35)))
            }
            // Grilla alineada al proyecto (el ítem puede empezar fuera de la grilla)
            let cell = max(0.001, grid)
            let firstCell = Int(floor((clip.start + Double(rect.minX) / pps) / cell))
            let lastCell = Int(ceil((clip.start + Double(rect.maxX) / pps) / cell))
            if lastCell >= firstCell, (lastCell - firstCell) < 4000 {
                for k in firstCell...lastCell {
                    let absolute = Double(k) * cell
                    let x = CGFloat((absolute - clip.start) * pps)
                    let beats = timeline.beats(at: absolute)
                    let isBar = abs(beats / Double(timeline.beatsPerBar) - (beats / Double(timeline.beatsPerBar)).rounded()) < 1e-6
                    let isBeat = abs(beats - beats.rounded()) < 1e-6
                    let alpha = isBar ? 0.16 : (isBeat ? 0.08 : 0.035)
                    ctx.fill(Path(CGRect(x: x, y: rect.minY, width: 1, height: rect.height)), with: .color(Color.white.opacity(alpha)))
                }
            }
            // Notas
            for n in notes {
                let r = CGRect(x: CGFloat(n.start * pps), y: CGFloat(127 - n.pitch) * Self.rowH + 1,
                               width: max(4, CGFloat(n.duration * pps)), height: Self.rowH - 2)
                guard r.intersects(rect) else { continue }
                let selected = selection.contains(n.id)
                let alpha = 0.45 + 0.55 * Double(n.velocity) / 127
                ctx.fill(Path(roundedRect: r, cornerRadius: 3), with: .color(trackColor.opacity(alpha)))
                if selected {
                    ctx.stroke(Path(roundedRect: r, cornerRadius: 3), with: .color(.white), lineWidth: 1.5)
                }
                if r.width > 34 {
                    ctx.draw(Text(MIDINote.name(for: n.pitch)).font(.system(size: 8, weight: .bold)).foregroundStyle(Color.black.opacity(0.7)),
                             at: CGPoint(x: r.minX + 3, y: r.midY), anchor: .leading)
                }
            }
            // Selección por rectángulo
            if case .marquee(let m) = action {
                ctx.fill(Path(m), with: .color(Theme.accent2.opacity(0.12)))
                ctx.stroke(Path(m), with: .color(Theme.accent2), lineWidth: 1)
            }
            // Cursor de edición (desde donde arranca Play); mientras suena se ve gris, como en el arreglo.
            if isPlaying, editCursorX >= rect.minX && editCursorX <= rect.maxX {
                ctx.fill(Path(CGRect(x: editCursorX, y: rect.minY, width: 1, height: rect.height)),
                         with: .color(Color.white.opacity(0.35)))
            }
            // Cursor de reproducción
            if playheadX >= rect.minX && playheadX <= rect.maxX {
                ctx.fill(Path(CGRect(x: playheadX, y: rect.minY, width: 1.5, height: rect.height)), with: .color(.white))
            }
        }
    }

    /// Regla: clic o arrastre para colocar el cursor (Play arranca desde ahí). Ajusta a la grilla; con ⇧, libre.
    private func ruler(_ clip: MIDIClip) -> some View {
        let timeline = session.project.timeline
        let pps = self.pps
        let offset = visibleRect.minX
        let cursorX = CGFloat((session.editCursor - clip.start) * pps) - offset
        let playheadX = CGFloat((session.playhead - clip.start) * pps) - offset
        let isPlaying = session.isPlaying
        return Canvas { ctx, size in
            let barSec = timeline.secondsPerBar
            let beatSec = timeline.secondsPerBeat
            let first = Int(floor((clip.start + Double(offset) / pps) / barSec))
            let last = Int(ceil((clip.start + Double(offset + size.width) / pps) / barSec))
            if last >= first {
                for bar in max(0, first)...max(0, last) {
                    let x = CGFloat((Double(bar) * barSec - clip.start) * pps) - offset
                    ctx.fill(Path(CGRect(x: x, y: 8, width: 1, height: size.height - 8)), with: .color(Color.white.opacity(0.35)))
                    ctx.draw(Text("\(bar + 1)").font(.system(size: 10, weight: .semibold, design: .rounded)).foregroundStyle(Theme.textSecondary),
                             at: CGPoint(x: x + 4, y: 11), anchor: .leading)
                    // Marcas de cada tiempo
                    if beatSec * pps >= 12 {
                        for beat in 1..<timeline.beatsPerBar {
                            let bx = x + CGFloat(Double(beat) * beatSec * pps)
                            ctx.fill(Path(CGRect(x: bx, y: size.height - 6, width: 1, height: 6)), with: .color(Color.white.opacity(0.2)))
                        }
                    }
                }
            }
            // Cursor de edición: triángulo (mientras suena, el triángulo sigue a la reproducción).
            let x = isPlaying ? playheadX : cursorX
            if x > -8 && x < size.width + 8 {
                var tri = Path()
                tri.move(to: CGPoint(x: x - 6, y: size.height - 10))
                tri.addLine(to: CGPoint(x: x + 6, y: size.height - 10))
                tri.addLine(to: CGPoint(x: x, y: size.height))
                tri.closeSubpath()
                ctx.fill(tri, with: .color(Theme.playhead))
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    // Detenido: el cursor sigue al mouse. Sonando: salta al soltar (no reiniciar el audio a cada paso).
                    if !session.isPlaying {
                        state.placeCursor(atClipTime: Double(g.location.x + offset) / pps, snap: !shiftHeld)
                    }
                }
                .onEnded { g in
                    state.placeCursor(atClipTime: Double(g.location.x + offset) / pps, snap: !shiftHeld)
                }
        )
        #if os(macOS)
        .onHover { inside in
            if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        #endif
        .help("Clic para colocar el cursor: Play (Espacio) arranca desde ahí")
    }

    private func keyboard(trackID: UUID) -> some View {
        VStack(spacing: 0) {
            ForEach(0..<128, id: \.self) { row in
                let pitch = 127 - row
                let black = MIDINote.isBlackKey(pitch)
                Button {
                    session.audio.previewNote(trackID: trackID, pitch: pitch)
                } label: {
                    HStack {
                        Spacer()
                        if pitch % 12 == 0 {
                            Text(MIDINote.name(for: pitch))
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(Color.black.opacity(0.6))
                                .padding(.trailing, 3)
                        }
                    }
                    .frame(height: Self.rowH)
                    .background(black ? Color(white: 0.16) : Color(white: 0.88))
                    .overlay(alignment: .bottom) { Rectangle().fill(Color.black.opacity(0.25)).frame(height: 0.5) }
                }
                .buttonStyle(.plain)
            }
        }
        .offset(y: -visibleRect.minY)
    }

    private func velocityLane(_ clip: MIDIClip) -> some View {
        let notes = displayedNotes(clip)
        let pps = self.pps
        let offset = visibleRect.minX
        let selection = self.selection
        let tint = located?.track.color.color ?? Theme.accent
        return HStack(spacing: 0) {
            Text("Velocidad")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: Self.keyW)
            Canvas { ctx, size in
                for n in notes {
                    let x = CGFloat(n.start * pps) - offset
                    guard x > -6, x < size.width + 6 else { continue }
                    let h = (size.height - 8) * CGFloat(n.velocity) / 127
                    let sel = selection.contains(n.id)
                    ctx.fill(Path(CGRect(x: x, y: size.height - h, width: 3, height: h)),
                             with: .color(sel ? Color.white : tint.opacity(0.8)))
                    ctx.fill(Path(ellipseIn: CGRect(x: x - 2, y: size.height - h - 3, width: 7, height: 7)),
                             with: .color(sel ? Color.white : tint))
                }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if !velocityDragging {
                            velocityDragging = true
                            session.beginGesture()
                        }
                        setVelocity(at: g.location, laneHeight: Self.velocityH, clip: clip)
                    }
                    .onEnded { _ in velocityDragging = false }
            )
        }
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    // MARK: - Gestos

    private func row(at y: CGFloat) -> Int { 127 - max(0, min(127, Int(y / Self.rowH))) }

    private func time(at x: CGFloat) -> TimeInterval { max(0, Double(x) / pps) }

    /// Ajusta un tiempo relativo al ítem a la grilla del proyecto.
    private func snapped(_ t: TimeInterval, clip: MIDIClip, mode: (Double) -> Double = { $0.rounded() }) -> TimeInterval {
        let g = gridSeconds
        guard g > 0 else { return t }
        return max(0, mode((clip.start + t) / g) * g - clip.start)
    }

    private func hit(_ p: CGPoint, clip: MIDIClip) -> (note: MIDINote, edge: Bool)? {
        for n in clip.notes.reversed() {
            let r = CGRect(x: CGFloat(n.start * pps), y: CGFloat(127 - n.pitch) * Self.rowH,
                           width: max(4, CGFloat(n.duration * pps)), height: Self.rowH)
            if r.contains(p) {
                return (n, p.x > r.maxX - min(8, r.width / 3))
            }
        }
        return nil
    }

    private var shiftHeld: Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.shift)
        #else
        false
        #endif
    }

    private func dragChanged(_ g: DragGesture.Value, clip: MIDIClip, trackID: UUID) {
        if action == nil {
            // Decidir qué hace el gesto según dónde empezó.
            if let h = hit(g.startLocation, clip: clip) {
                if !selection.contains(h.note.id) {
                    selection = shiftHeld ? selection.union([h.note.id]) : [h.note.id]
                }
                action = h.edge ? .resize(ids: selection, dt: 0) : .move(ids: selection, dt: 0, semitones: 0)
                if !h.edge {
                    draggedNote = (h.note.pitch, h.note.velocity)
                    session.audio.previewNote(trackID: trackID, pitch: h.note.pitch, velocity: h.note.velocity)
                }
            } else if tool == .draw {
                let start = snapped(time(at: g.startLocation.x), clip: clip, mode: { $0.rounded(.down) })
                action = .draw(pitch: row(at: g.startLocation.y), start: start, end: start + gridSeconds)
                session.audio.previewNote(trackID: trackID, pitch: row(at: g.startLocation.y))
            } else {
                action = .marquee(.zero)
            }
        }
        switch action {
        case .move(let ids, _, let previousSemis):
            guard let anchor = clip.notes.first(where: { ids.contains($0.id) }) else { return }
            let raw = anchor.start + Double(g.translation.width) / pps
            let dt = snapped(raw, clip: clip) - anchor.start
            let semis = -Int((g.translation.height / Self.rowH).rounded())
            action = .move(ids: ids, dt: dt, semitones: semis)
            // Al pasar a otro tono, se escucha la nota en su tono nuevo.
            if semis != previousSemis, let note = draggedNote {
                session.audio.previewNote(trackID: trackID, pitch: note.pitch + semis, velocity: note.velocity, length: 0.3)
            }
        case .resize(let ids, _):
            guard let anchor = clip.notes.first(where: { ids.contains($0.id) }) else { return }
            let newEnd = max(anchor.start + minimumLength, snapped(anchor.end + Double(g.translation.width) / pps, clip: clip))
            action = .resize(ids: ids, dt: newEnd - anchor.end)
        case .draw(let pitch, let start, _):
            let end = max(start + gridSeconds, snapped(time(at: g.location.x), clip: clip, mode: { $0.rounded(.up) }))
            action = .draw(pitch: pitch, start: start, end: end)
        case .marquee:
            let a = g.startLocation, b = g.location
            action = .marquee(CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)))
        case nil:
            break
        }
    }

    private func dragEnded(_ g: DragGesture.Value, clip: MIDIClip, trackID: UUID) {
        draggedNote = nil
        let moved = abs(g.translation.width) > 3 || abs(g.translation.height) > 3
        let current = action
        action = nil
        guard moved else {
            tap(at: g.startLocation, clip: clip, trackID: trackID)
            return
        }
        switch current {
        case .move(let ids, let dt, let semis):
            if dt != 0 || semis != 0 { session.updateMIDIClip(clipID) { $0.move(ids, by: dt, semitones: semis) } }
        case .resize(let ids, let dt):
            if dt != 0 { session.updateMIDIClip(clipID) { $0.resize(ids, by: dt, minimum: minimumLength) } }
        case .draw(let pitch, let start, let end):
            var newID: UUID?
            session.updateMIDIClip(clipID) { newID = $0.addNote(pitch: pitch, at: start, length: end - start) }
            if let newID { selection = [newID] }
        case .marquee(let rect):
            let hits = clip.notes.filter {
                CGRect(x: CGFloat($0.start * pps), y: CGFloat(127 - $0.pitch) * Self.rowH,
                       width: max(4, CGFloat($0.duration * pps)), height: Self.rowH).intersects(rect)
            }.map(\.id)
            selection = shiftHeld ? selection.union(hits) : Set(hits)
        case nil:
            break
        }
    }

    /// Clic: seleccionar nota; doble clic en una nota la borra (REAPER); clic en vacío dibuja (lápiz) o deselecciona.
    private func tap(at p: CGPoint, clip: MIDIClip, trackID: UUID) {
        if let h = hit(p, clip: clip) {
            if let last = lastTap, last.id == h.note.id, Date().timeIntervalSince(last.time) < 0.35 {
                session.updateMIDIClip(clipID) { $0.removeNotes([h.note.id]) }
                selection.remove(h.note.id)
                lastTap = nil
                return
            }
            lastTap = (h.note.id, Date())
            if shiftHeld {
                if selection.contains(h.note.id) { selection.remove(h.note.id) } else { selection.insert(h.note.id) }
            } else {
                selection = [h.note.id]
            }
            session.audio.previewNote(trackID: trackID, pitch: h.note.pitch, velocity: h.note.velocity)
        } else if tool == .draw {
            addNote(at: p, clip: clip, trackID: trackID)
        } else if let last = lastEmptyTap, Date().timeIntervalSince(last.time) < 0.35,
                  abs(last.point.x - p.x) < 6, abs(last.point.y - p.y) < 6 {
            // Doble clic en un espacio vacío: crea una nota (el doble clic sobre una nota la borra).
            lastEmptyTap = nil
            addNote(at: p, clip: clip, trackID: trackID)
        } else {
            // Clic en un espacio vacío: quita la selección y coloca el cursor ahí (como en el arreglo).
            lastEmptyTap = (p, Date())
            selection.removeAll()
            state.placeCursor(atClipTime: Double(p.x) / pps, snap: !shiftHeld)
        }
    }

    /// Nota nueva del largo de la grilla en el punto tocado (el inicio se ajusta a la grilla).
    private func addNote(at p: CGPoint, clip: MIDIClip, trackID: UUID) {
        let start = snapped(time(at: p.x), clip: clip, mode: { $0.rounded(.down) })
        let pitch = row(at: p.y)
        var newID: UUID?
        session.updateMIDIClip(clipID) { newID = $0.addNote(pitch: pitch, at: start, length: gridSeconds) }
        if let newID { selection = [newID] }
        lastTap = nil
        session.audio.previewNote(trackID: trackID, pitch: pitch)
    }

    private func setVelocity(at p: CGPoint, laneHeight: CGFloat, clip: MIDIClip) {
        let x = Double(p.x + visibleRect.minX) / pps
        let value = Int(((1 - (p.y - 8) / (laneHeight - 8)) * 127).rounded())
        // Notas bajo el cursor (las seleccionadas tienen prioridad); si no hay, las seleccionadas.
        let tolerance = 6 / pps
        var ids = Set(clip.notes.filter { abs($0.start - x) < tolerance }.map(\.id))
        if !selection.isEmpty, !ids.isDisjoint(with: selection) { ids = selection }
        guard !ids.isEmpty else { return }
        session.updateMIDIClip(clipID, undoable: false) { $0.setVelocity(ids, to: value) }
    }

    // MARK: - Teclado (iPhone/iPad con teclado; en Mac lo maneja la ventana del editor)

    private func handleKey(_ press: KeyPress) -> KeyPress.Result {
        let key: PianoRollKey
        switch press.key {
        case .space: key = .space
        case .delete, .deleteForward: key = .delete
        case .escape: key = .escape
        case .upArrow: key = .up
        case .downArrow: key = .down
        case .leftArrow: key = .left
        case .rightArrow: key = .right
        default: key = .character(press.characters.lowercased())
        }
        return state.handle(key, shift: press.modifiers.contains(.shift), command: press.modifiers.contains(.command))
            ? .handled : .ignored
    }
}

/// Tecla para el editor MIDI, independiente de la plataforma.
enum PianoRollKey {
    case space, delete, escape, up, down, left, right
    case character(String)
}

/// Estado y comandos del editor MIDI (selección, herramienta, grilla, zoom).
/// Los comandos sin notas seleccionadas se aplican a todas las notas del ítem (como en REAPER).
@Observable
@MainActor
final class PianoRollState {
    let session: Session
    let clipID: UUID

    var selection: Set<UUID> = []
    var tool: PianoRollView.Tool
    var grid: MIDIGrid = .sixteenth
    var strength: Double = 1
    var quantizeLengths = false
    var pps: Double = 140

    init(session: Session, clipID: UUID) {
        self.session = session
        self.clipID = clipID
        #if os(iOS)
        tool = .hand
        #else
        tool = .select
        #endif
    }

    var located: (track: Track, clip: MIDIClip)? { session.midiClip(clipID) }
    var gridSeconds: TimeInterval { grid.seconds(in: session.project.timeline) }

    /// Notas a las que se aplica un comando: las seleccionadas o, si no hay, todas.
    private var targetIDs: Set<UUID> {
        selection.isEmpty ? Set(located?.clip.notes.map(\.id) ?? []) : selection
    }

    func zoom(by factor: Double) {
        pps = min(1200, max(20, pps * factor))
    }

    /// Coloca el cursor de edición en un punto del ítem (segundos desde su inicio), ajustado a la grilla.
    func placeCursor(atClipTime t: TimeInterval, snap: Bool = true) {
        guard let clip = located?.clip else { return }
        var time = clip.start + max(-clip.start, t)
        if snap, gridSeconds > 0 { time = (time / gridSeconds).rounded() * gridSeconds }
        session.seek(to: max(0, time))
    }

    /// Reproduce desde el cursor de edición. Si el cursor quedó lejos de este ítem, arranca desde el inicio del ítem.
    func togglePlayFromClip() {
        if !session.isPlaying, let clip = located?.clip {
            let cursor = session.editCursor
            let visibleEnd = clip.end + session.project.timeline.secondsPerBar * 2
            if cursor < clip.start - 0.001 || cursor > visibleEnd { session.seek(to: clip.start) }
        }
        session.togglePlay()
    }

    func quantize() {
        let g = gridSeconds, s = strength, lengths = quantizeLengths
        let ids: Set<UUID>? = selection.isEmpty ? nil : selection
        session.updateMIDIClip(clipID) { $0.quantize(ids, grid: g, strength: s, lengths: lengths) }
    }

    func legato() {
        let ids: Set<UUID>? = selection.isEmpty ? nil : selection
        session.updateMIDIClip(clipID) { $0.legato(ids) }
    }

    func transpose(_ semis: Int) {
        let ids = targetIDs
        guard !ids.isEmpty else { return }
        session.updateMIDIClip(clipID) { $0.transpose(ids, semitones: semis) }
        if let trackID = located?.track.id, let first = located?.clip.notes.first(where: { ids.contains($0.id) }) {
            session.audio.previewNote(trackID: trackID, pitch: first.pitch)
        }
    }

    func nudge(_ direction: Double) {
        let ids = targetIDs
        guard !ids.isEmpty else { return }
        let dt = gridSeconds * direction
        session.updateMIDIClip(clipID) { $0.move(ids, by: dt, semitones: 0) }
    }

    func duplicate() {
        guard !selection.isEmpty else { return }
        let ids = selection
        var created = Set<UUID>()
        session.updateMIDIClip(clipID) { created = $0.duplicateNotes(ids) }
        selection = created
    }

    func deleteSelected() {
        guard !selection.isEmpty else { return }
        let ids = selection
        session.updateMIDIClip(clipID) { $0.removeNotes(ids) }
        selection.removeAll()
    }

    func selectAll() {
        selection = Set(located?.clip.notes.map(\.id) ?? [])
    }

    /// Atajos del editor MIDI (los de REAPER). Devuelve `false` si la tecla no es un atajo.
    func handle(_ key: PianoRollKey, shift: Bool, command: Bool) -> Bool {
        if command {
            guard case .character(let ch) = key else { return false }
            switch ch {
            case "a": selectAll()
            case "d": duplicate()
            default: return false
            }
            return true
        }
        switch key {
        case .space: togglePlayFromClip()
        case .delete: deleteSelected()
        case .escape: selection.removeAll()
        case .up: transpose(shift ? 12 : 1)
        case .down: transpose(shift ? -12 : -1)
        case .left: nudge(-1)
        case .right: nudge(1)
        case .character(let ch):
            switch ch {
            case "q": quantize()
            case "d": tool = .draw
            case "s": tool = .select
            case "+", "=": zoom(by: 1.4)
            case "-": zoom(by: 1 / 1.4)
            default: return false
            }
        }
        return true
    }
}

/// En Mac: un solo gesto (clic y arrastre). En iPhone: toque + arrastre solo con las herramientas de edición,
/// para que con "Mover vista" el dedo desplace la grilla.
private struct EditGestures: ViewModifier {
    let enabled: Bool
    let onDrag: (DragGesture.Value) -> Void
    let onEnd: (DragGesture.Value) -> Void
    let onTap: (CGPoint) -> Void

    func body(content: Content) -> some View {
        #if os(macOS)
        content.gesture(
            DragGesture(minimumDistance: 0)
                .onChanged(onDrag)
                .onEnded(onEnd)
        )
        #else
        content
            .onTapGesture(coordinateSpace: .local) { onTap($0) }
            .gesture(enabled ? DragGesture(minimumDistance: 4).onChanged(onDrag).onEnded(onEnd) : nil)
        #endif
    }
}
