import SwiftUI
import UniformTypeIdentifiers
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

/// Vista principal de arreglo: cabeceras de pista + línea de tiempo con secciones, regla y clips.
struct ArrangementView: View {
    @Bindable var session: Session
    var headerWidth: CGFloat = 230
    var trackHeight: CGFloat = 76
    var compact = false
    var onShowTrackInspector: (UUID) -> Void = { _ in }

    static let sectionBarHeight: CGFloat = 26
    static let rulerHeight: CGFloat = 26

    @State private var visibleRect: CGRect = .zero
    @State private var scrollPosition = ScrollPosition(point: .zero)
    @State private var pinchBase: Double?
    @State private var viewport = ArrangementViewport()

    private var pps: Double { session.pixelsPerSecond }
    /// Nunca más angosto que la vista (con poco zoom el contenido se centraría y se correría de la regla).
    private var contentWidth: CGFloat { max(CGFloat(session.timelineLength * pps), visibleRect.width) }
    /// Tampoco más bajo que la vista: con pocas pistas el contenido se centraba en vertical y los clips quedaban
    /// corridos hacia abajo respecto de sus cabeceras.
    private var contentHeight: CGFloat {
        max(layout.total + 140, visibleRect.height)
    }

    /// Alto y posición de cada pista (cada una puede tener su alto, como en REAPER).
    private var layout: TrackLayout {
        TrackLayout(tracks: session.project.tracks, defaultHeight: trackHeight, preview: session.trackHeightPreview)
    }

    static let lanesSpace = "arrangement-lanes"
    #if os(macOS)
    @State private var wheel = ArrangementWheelMonitor()
    #endif

    /// Rango visible en segundos, redondeado a bloques de 512 px: al desplazar, los clips y sus formas
    /// de onda solo se redibujan al cruzar de bloque (no en cada píxel de scroll).
    private var visibleWindow: (start: Double, end: Double) {
        let tile: CGFloat = 512
        let x0 = (visibleRect.minX / tile).rounded(.down) * tile
        let x1 = (visibleRect.maxX / tile).rounded(.up) * tile
        return (Double(x0) / pps, Double(max(x1, x0 + tile)) / pps)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cornerControls
                    .frame(width: headerWidth, height: Self.sectionBarHeight + Self.rulerHeight)
                    .background(Theme.panel)
                    .overlay(alignment: .trailing) { Rectangle().fill(Theme.stroke).frame(width: 1) }
                // minWidth 0: la cabecera no debe imponer su ancho (si no, al achicar la vista por la barra lateral
                // o el inspector quedaba más ancha y corría las pistas y el mezclador).
                TimelineHeader(session: session, offsetX: visibleRect.minX, width: visibleRect.width)
                    .frame(height: Self.sectionBarHeight + Self.rulerHeight)
                    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
                    .clipped()
            }
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }

            HStack(spacing: 0) {
                // minHeight 0: las cabeceras de muchas pistas no deben agrandar la vista (se recortan y siguen al scroll).
                trackHeaders
                    .frame(width: headerWidth)
                    .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
                    .clipped()
                    .overlay(alignment: .bottom) { if !compact { trackZoomBar } }
                    .background(Theme.panel)
                    .overlay(alignment: .trailing) { Rectangle().fill(Theme.stroke).frame(width: 1) }
                lanesScroll
            }
        }
        .background(Theme.background)
    }

    // MARK: Esquina

    private var cornerControls: some View {
        HStack(spacing: 6) {
            Menu {
                Button { session.addTrack() } label: { Label("Pista de audio", systemImage: "waveform") }
                Button { session.addTrack(role: .instrument) } label: { Label("Pista de instrumento (MIDI)", systemImage: "pianokeys") }
                Button { session.addTrack(role: .guide) } label: { Label("Pista guía", systemImage: "person.wave.2") }
                Divider()
                Button { session.addTrack(role: .bus) } label: {
                    Label("Pista de envío (reverb, delay…)", systemImage: "arrow.triangle.branch")
                }
            } label: {
                Label("Pista", systemImage: "plus")
                    .font(.system(size: 12, weight: .semibold))
            }
            .menuStyle(.button)
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            Spacer(minLength: 0)
            if !compact {
                Button { session.snapEnabled.toggle() } label: {
                    MagnetIcon(isOn: session.snapEnabled)
                        .frame(width: 22, height: 20)
                        .insetDisplay(radius: 4)
                }
                .buttonStyle(.plain)
                .help(session.snapEnabled
                      ? tr("Imán prendido: los ítems, el cursor y los cortes van a la grilla. Clic para moverte libre.")
                      : tr("Imán apagado: te mueves y cortas en cualquier punto. Clic para ajustar a la grilla."))
                Menu {
                    GridMenuItems(session: session)
                } label: {
                    Text(GridChoice.shortLabel(session.project))
                        .font(.system(size: 10, weight: .heavy, design: .rounded))
                        .foregroundStyle(HW.goldHi)
                        .lineLimit(1)
                        .padding(.horizontal, 5)
                        .frame(height: 20)
                        .insetDisplay(radius: 4)
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Grilla: cada cuánto hay una línea (y adónde ajusta el imán)")
                Button { session.followPlayhead.toggle() } label: {
                    Image(systemName: "arrow.right.to.line")
                        .foregroundStyle(session.followPlayhead ? Theme.accent : Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Seguir el cursor")
            }
            Button { session.zoom(by: 1 / 1.4) } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(.plain)
            Button { session.zoom(by: 1.4) } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(.plain)
        }
        .font(.system(size: 13))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10)
    }

    // MARK: Cabeceras

    private var trackHeaders: some View {
        let layout = layout
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(Array(session.project.tracks.enumerated()), id: \.element.id) { index, track in
                    TrackHeaderView(session: session, track: track, compact: compact,
                                    onShowInspector: { onShowTrackInspector(track.id) }, layout: layout,
                                    defaultHeight: trackHeight)
                        .frame(width: headerWidth, height: layout.height(index), alignment: .leading)
                }
                Spacer(minLength: 0)
            }
            if !compact {
                // Bordes para cambiar el alto: una franja sobre la línea entre pistas, por encima de las cabeceras
                // (así se agarra igual aunque la pista esté al mínimo).
                ForEach(Array(session.project.tracks.enumerated()), id: \.element.id) { index, track in
                    TrackResizeHandle(session: session, track: track, defaultHeight: trackHeight)
                        .frame(width: headerWidth)
                        .offset(y: layout.y(index) + layout.height(index) - TrackResizeHandle.thickness / 2)
                }
            }
        }
        .frame(width: headerWidth, alignment: .topLeading)
        .offset(y: -visibleRect.minY)
    }

    /// Zoom vertical: más o menos pistas a la vista (como el zoom vertical de REAPER).
    private var trackZoomBar: some View {
        HStack(spacing: 10) {
            Text("Pistas")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(HW.dim)
            Spacer(minLength: 0)
            Button { session.scaleTrackHeights(by: 1 / 1.25, defaultHeight: Double(trackHeight)) } label: {
                Image(systemName: "rectangle.compress.vertical")
            }
            .help("Pistas más bajas: más pistas a la vista (⌥ + rueda)")
            Button { session.scaleTrackHeights(by: 1.25, defaultHeight: Double(trackHeight)) } label: {
                Image(systemName: "rectangle.expand.vertical")
            }
            .help("Pistas más altas (⌥ + rueda)")
            Button { fitAllTracks() } label: { Image(systemName: "arrow.up.and.down.square") }
                .help("Ver todas las pistas en la pantalla")
            Button { session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = nil } } } label: {
                Image(systemName: "arrow.counterclockwise")
            }
            .help("Alto normal en todas las pistas")
        }
        .buttonStyle(.plain)
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: 24)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }

    /// Todas las pistas del mismo alto, para que entren en lo que se ve (con un mínimo para que se puedan usar).
    private func fitAllTracks() {
        let count = max(1, session.project.tracks.count)
        let available = max(1, visibleRect.height - 30)
        let h = min(Session.maxTrackHeight, max(Session.minTrackHeight, Double(available) / Double(count)))
        session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = h } }
        scrollPosition.scrollTo(point: CGPoint(x: visibleRect.minX, y: 0))
    }

    // MARK: Selección con rectángulo

    /// Recalcula los ítems seleccionados con el rectángulo (al mover el mouse o al desplazarse solo).
    private func applyMarquee() {
        guard let a = session.marqueeAnchor else { return }
        let b = session.marqueePoint
        let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        let layout = layout
        let first = layout.index(atY: rect.minY), last = layout.index(atY: rect.maxY)
        session.updateMarquee(rect, from: Double(rect.minX) / pps, to: Double(rect.maxX) / pps,
                              tracks: min(first, last)...max(first, last))
    }

    /// Si el mouse está en un borde (o afuera) mientras se selecciona, el arreglo se corre hacia ese lado.
    private func autoscrollMarquee() {
        guard session.marqueeAnchor != nil, visibleRect.width > 0 else { return }
        let p = session.marqueePoint
        let margin: CGFloat = 28
        func speed(_ overshoot: CGFloat) -> CGFloat { min(40, max(4, overshoot / 2)) }
        var dx: CGFloat = 0, dy: CGFloat = 0
        if p.y > visibleRect.maxY - margin { dy = speed(p.y - (visibleRect.maxY - margin)) }
        if p.y < visibleRect.minY + margin { dy = -speed(visibleRect.minY + margin - p.y) }
        if p.x > visibleRect.maxX - margin { dx = speed(p.x - (visibleRect.maxX - margin)) }
        if p.x < visibleRect.minX + margin { dx = -speed(visibleRect.minX + margin - p.x) }
        guard dx != 0 || dy != 0 else { return }
        let newX = min(max(0, contentWidth - visibleRect.width), max(0, visibleRect.minX + dx))
        let newY = min(max(0, contentHeight - visibleRect.height), max(0, visibleRect.minY + dy))
        let movedX = newX - visibleRect.minX, movedY = newY - visibleRect.minY
        guard movedX != 0 || movedY != 0 else { return }
        scrollPosition.scrollTo(point: CGPoint(x: newX, y: newY))
        session.marqueePoint = CGPoint(x: p.x + movedX, y: p.y + movedY)
    }

    // MARK: Carriles

    private var lanesScroll: some View {
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: contentWidth, height: contentHeight)

                let layout = layout
                GridCanvas(timeline: session.project.timeline, cell: session.project.gridCell(pixelsPerSecond: pps),
                           pps: pps, offsetX: visibleRect.minX, layout: layout, sections: session.project.sections,
                           drawLines: !session.gridOverItems)
                    .frame(width: max(1, visibleRect.width), height: contentHeight)
                    .offset(x: visibleRect.minX)
                    .allowsHitTesting(false)

                if session.project.loop.isEnabled {
                    Rectangle()
                        .fill(Theme.loop.opacity(0.06))
                        .frame(width: CGFloat(session.project.loop.length * pps), height: contentHeight)
                        .offset(x: CGFloat(session.project.loop.start * pps))
                        .allowsHitTesting(false)
                }

                let window = visibleWindow
                VStack(spacing: 0) {
                    ForEach(Array(session.project.tracks.enumerated()), id: \.element.id) { index, track in
                        TrackLaneView(session: session, track: track, trackIndex: index, trackHeight: layout.height(index),
                                      visibleStart: window.start, visibleEnd: window.end,
                                      sampleRate: session.project.sampleRate, viewport: viewport, layout: layout)
                            .equatable()
                            .frame(width: contentWidth, height: layout.height(index))
                    }
                }

                if session.gridOverItems {
                    // Líneas de compás y tiempo por encima del audio, para ver el tempo sobre las pistas.
                    GridLinesCanvas(timeline: session.project.timeline, cell: session.project.gridCell(pixelsPerSecond: pps),
                                    pps: pps, offsetX: visibleRect.minX, overItems: true)
                        .frame(width: max(1, visibleRect.width), height: max(1, layout.total))
                        .offset(x: visibleRect.minX)
                        .allowsHitTesting(false)
                }

                if session.isPlaying {
                    // Cursor de edición: adonde vuelve la reproducción al detener.
                    Rectangle()
                        .fill(Theme.textTertiary)
                        .frame(width: 1, height: contentHeight)
                        .offset(x: CGFloat(session.editCursor * pps))
                        .allowsHitTesting(false)
                }

                ForEach(session.project.markers) { marker in
                    Rectangle()
                        .fill(Theme.record.opacity(0.45))
                        .frame(width: 1, height: contentHeight)
                        .offset(x: CGFloat(marker.time * pps))
                        .allowsHitTesting(false)
                }

                PlayheadLine(session: session, height: contentHeight)

                MarqueeOverlay(session: session)
            }
            .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
            .contentShape(Rectangle())
            .coordinateSpace(.named(Self.lanesSpace))
            .dropDestination(for: URL.self) { urls, location in
                let time = session.snap(Double(location.x) / pps)
                let index = layout.index(atY: location.y)
                let trackID = session.project.tracks.indices.contains(index) ? session.project.tracks[index].id : nil
                session.importFiles(urls: urls, to: trackID, at: time)
                return true
            }
        }
        .scrollPosition($scrollPosition)
        .scrollIndicators(.visible)
        .onScrollGeometryChange(for: CGRect.self) { geo in
            geo.visibleRect
        } action: { _, rect in
            visibleRect = rect
            if viewport.minX != rect.minX { viewport.minX = rect.minX }
        }
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { value in
                    if pinchBase == nil { pinchBase = session.pixelsPerSecond }
                    session.pixelsPerSecond = min(600, max(6, (pinchBase ?? 48) * value.magnification))
                }
                .onEnded { _ in pinchBase = nil }
        )
        .background {
            // Sigue al cursor sin que todo el arreglo dependa de su posición.
            PlayheadFollower(session: session) { playhead in followIfNeeded(playhead) }
        }
        .onChange(of: session.marqueePoint) { _, _ in applyMarquee() }
        .task(id: session.marqueeAnchor != nil) {
            // Mientras se selecciona con el rectángulo: desplazamiento automático en los bordes.
            while session.marqueeAnchor != nil, !Task.isCancelled {
                autoscrollMarquee()
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        #if os(macOS)
        .background {
            FrameReader { rect, window in
                wheel.area = rect
                wheel.window = window
                ArrangementWheelMonitor.lastArea = rect
            }
        }
        .onAppear { wheel.start { event, x in handleWheel(event, mouseX: x) } }
        .onDisappear { wheel.stop() }
        #endif
    }

    #if os(macOS)
    /// Rueda del mouse como en REAPER: rueda = zoom horizontal donde está el mouse; ⌥ + rueda = alto de las pistas;
    /// ⌘ + rueda = subir y bajar; ⇧ + rueda = izquierda y derecha. En el trackpad: deslizar mueve, ⌘ + deslizar hace zoom.
    private func handleWheel(_ event: NSEvent, mouseX: CGFloat) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let dy = event.scrollingDeltaY
        let isMouseWheel = !event.hasPreciseScrollingDeltas
        guard dy != 0 else { return false }
        if flags == .option {
            let step = isMouseWheel ? (dy > 0 ? 1.12 : 1 / 1.12) : pow(1.01, Double(dy))
            session.scaleTrackHeights(by: step, defaultHeight: Double(trackHeight))
            return true
        }
        if (isMouseWheel && flags.isEmpty) || (!isMouseWheel && flags == .command) {
            let factor = isMouseWheel ? (dy > 0 ? 1.25 : 1 / 1.25) : pow(1.012, Double(dy))
            let time = Double(visibleRect.minX + mouseX) / pps
            let newPPS = min(600, max(6, pps * factor))
            guard newPPS != pps else { return true }
            session.pixelsPerSecond = newPPS
            // El punto bajo el mouse queda en su lugar (como en REAPER).
            scrollPosition.scrollTo(point: CGPoint(x: max(0, CGFloat(time * newPPS) - mouseX), y: visibleRect.minY))
            return true
        }
        if isMouseWheel && flags == .command {
            let y = max(0, min(contentHeight - visibleRect.height, visibleRect.minY - dy * 12))
            scrollPosition.scrollTo(point: CGPoint(x: visibleRect.minX, y: y))
            return true
        }
        return false
    }
    #endif

    private func followIfNeeded(_ playhead: TimeInterval) {
        guard session.isPlaying, session.followPlayhead, visibleRect.width > 0 else { return }
        let x = CGFloat(playhead * pps)
        if x > visibleRect.maxX - visibleRect.width * 0.1 || x < visibleRect.minX {
            scrollPosition.scrollTo(point: CGPoint(x: max(0, x - visibleRect.width * 0.15), y: visibleRect.minY))
        }
    }
}

// MARK: - Cursor de reproducción (vistas mínimas: son lo único que se redibuja en cada cuadro al sonar)

struct PlayheadLine: View {
    let session: Session
    let height: CGFloat

    var body: some View {
        Rectangle()
            .fill(Theme.playhead)
            .frame(width: 1.5, height: height)
            .shadow(color: Theme.accent.opacity(0.8), radius: 4)
            .offset(x: CGFloat(session.playhead * session.pixelsPerSecond))
            .allowsHitTesting(false)
    }
}

struct PlayheadFollower: View {
    let session: Session
    let onMove: (TimeInterval) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: session.playhead) { _, playhead in onMove(playhead) }
    }
}

/// Triángulo del cursor sobre la regla.
struct RulerCursor: View {
    let session: Session
    let offsetX: CGFloat

    var body: some View {
        let x = CGFloat(session.playhead * session.pixelsPerSecond) - offsetX
        Canvas { ctx, size in
            var tri = Path()
            tri.move(to: CGPoint(x: x - 6, y: size.height - 10))
            tri.addLine(to: CGPoint(x: x + 6, y: size.height - 10))
            tri.addLine(to: CGPoint(x: x, y: size.height))
            tri.closeSubpath()
            ctx.fill(tri, with: .color(Theme.playhead))
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Grilla (dibuja solo el rango visible)

struct GridCanvas: View {
    let timeline: Timeline
    /// Celda de la grilla en negras.
    let cell: Double
    let pps: Double
    let offsetX: CGFloat
    let layout: TrackLayout
    let sections: [SongSection]
    var drawLines = true

    var body: some View {
        Canvas { ctx, size in
            // Bandas de carril alternadas (cada pista con su alto)
            for i in 0..<layout.count {
                let rect = CGRect(x: 0, y: layout.y(i), width: size.width, height: layout.height(i))
                ctx.fill(Path(rect), with: .color(i.isMultiple(of: 2) ? Theme.lane : Theme.laneAlt))
                ctx.fill(Path(CGRect(x: 0, y: rect.maxY - 1, width: size.width, height: 1)), with: .color(Theme.stroke))
            }
            // Tinte suave de cada sección
            for section in sections {
                let x0 = CGFloat(section.start * pps) - offsetX
                let x1 = CGFloat(section.end * pps) - offsetX
                guard x1 > 0, x0 < size.width else { continue }
                ctx.fill(Path(CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)),
                         with: .color(section.kind.color.opacity(0.025)))
                ctx.fill(Path(CGRect(x: x0, y: 0, width: 1, height: size.height)),
                         with: .color(section.kind.color.opacity(0.35)))
            }
            if drawLines {
                GridLinesCanvas.draw(in: &ctx, size: size, timeline: timeline, cell: cell, pps: pps,
                                     offsetX: offsetX, overItems: false)
            }
        }
    }
}

/// Líneas de la grilla: compás (fuerte), tiempo (media) y subdivisión (suave). Es la misma grilla a la que
/// ajusta el imán. Si las líneas quedan muy juntas para el zoom, se dibujan solo las de tiempo o compás.
struct GridLinesCanvas: View {
    let timeline: Timeline
    let cell: Double
    let pps: Double
    let offsetX: CGFloat
    var overItems = false

    var body: some View {
        Canvas { ctx, size in
            Self.draw(in: &ctx, size: size, timeline: timeline, cell: cell, pps: pps, offsetX: offsetX, overItems: overItems)
        }
    }

    static func draw(in ctx: inout GraphicsContext, size: CGSize, timeline: Timeline, cell: Double, pps: Double,
                     offsetX: CGFloat, overItems: Bool) {
        let beatPx = timeline.secondsPerBeat * pps
        guard beatPx > 0, cell > 0 else { return }
        // No dibujar líneas a menos de 5 px: se pasa a una celda mayor (tiempo, compás…).
        var step = cell
        while step * beatPx < 5 { step *= 2 }
        let stepPx = step * beatPx
        let first = Int(floor(Double(offsetX) / stepPx))
        let last = Int(ceil(Double(offsetX + size.width) / stepPx))
        guard last >= first else { return }
        let bar = Double(timeline.beatsPerBar)
        // Sobre los clips: líneas oscuras con borde claro, para que se vean sobre el audio y sobre el fondo.
        let barColor = overItems ? Color.white.opacity(0.30) : Color.white.opacity(0.085)
        let beatColor = overItems ? Color.white.opacity(0.15) : Color.white.opacity(0.04)
        let subColor = overItems ? Color.white.opacity(0.07) : Color.white.opacity(0.02)
        for i in max(0, first)...max(0, last) {
            let beats = Double(i) * step
            let x = CGFloat(beats * beatPx) - offsetX
            let isBar = abs(beats / bar - (beats / bar).rounded()) < 1e-6
            let isBeat = abs(beats - beats.rounded()) < 1e-6
            let color = isBar ? barColor : (isBeat ? beatColor : subColor)
            if overItems && isBar {
                ctx.fill(Path(CGRect(x: x - 0.5, y: 0, width: 2, height: size.height)), with: .color(Color.black.opacity(0.25)))
            }
            ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(color))
        }
    }
}

/// Opciones de la grilla (como "Grid" en REAPER).
enum GridChoice {
    /// (nombre, división en negras); nil = automática.
    static let options: [(String, Double?)] = [
        ("Automática (según el zoom)", nil),
        ("Compás", -1),
        ("1/2  (blanca)", 2),
        ("1/4  (negra)", 1),
        ("1/8  (corchea)", 0.5),
        ("1/16  (semicorchea)", 0.25),
        ("1/32", 0.125),
        ("1/64", 0.0625),
    ]

    static func shortLabel(_ project: Project) -> String {
        let base: String
        switch project.gridDivision {
        case nil: base = tr("Auto")
        case let d? where abs(d - Double(project.beatsPerBar)) < 1e-9: base = tr("Compás")
        case let d?:
            let denominator = Int((4 / d).rounded())
            base = "1/\(denominator)"
        }
        return project.gridTriplet ? base + "T" : base
    }
}

struct GridMenuItems: View {
    let session: Session

    var body: some View {
        let current = session.project.gridDivision
        ForEach(Array(GridChoice.options.enumerated()), id: \.offset) { _, option in
            let value = option.1.map { $0 < 0 ? Double(session.project.beatsPerBar) : $0 }
            Button {
                session.setGrid(value)
            } label: {
                if current == value { Label(tr(option.0), systemImage: "checkmark") } else { Text(tr(option.0)) }
            }
        }
        Divider()
        Button { session.toggleGridTriplet() } label: {
            if session.project.gridTriplet { Label("Tresillos", systemImage: "checkmark") } else { Text("Tresillos") }
        }
        Button { session.gridOverItems.toggle() } label: {
            if session.gridOverItems { Label("Líneas sobre los clips", systemImage: "checkmark") } else { Text("Líneas sobre los clips") }
        }
    }
}

/// Alto y posición vertical de cada pista en el arreglo.
struct TrackLayout: Equatable {
    let heights: [CGFloat]
    let offsets: [CGFloat]
    let total: CGFloat

    init(tracks: [Track], defaultHeight: CGFloat, preview: (id: UUID, height: Double)? = nil) {
        var heights: [CGFloat] = []
        var offsets: [CGFloat] = []
        var y: CGFloat = 0
        for track in tracks {
            let h = CGFloat(preview?.id == track.id ? preview!.height : (track.height ?? Double(defaultHeight)))
            offsets.append(y)
            heights.append(h)
            y += h
        }
        self.heights = heights
        self.offsets = offsets
        total = y
    }

    var count: Int { heights.count }
    func height(_ i: Int) -> CGFloat { heights.indices.contains(i) ? heights[i] : (heights.last ?? 76) }
    func y(_ i: Int) -> CGFloat { offsets.indices.contains(i) ? offsets[i] : total }

    /// Pista que está a la altura `y` (la primera o la última si queda afuera).
    func index(atY y: CGFloat) -> Int {
        guard !heights.isEmpty else { return 0 }
        for i in heights.indices where y < offsets[i] + heights[i] { return max(0, i) }
        return heights.count - 1
    }

    /// Pista destino al arrastrar desde la pista `i` un desplazamiento vertical `dy`.
    func target(from i: Int, dy: CGFloat) -> Int { index(atY: y(i) + height(i) / 2 + dy) }

    /// Distancia vertical entre dos pistas (para dibujar un clip arrastrado sobre otra pista).
    func distance(from i: Int, to j: Int) -> CGFloat { y(j) - y(i) }
}

/// Rectángulo de selección (arrastrar en una zona vacía de las pistas).
struct MarqueeOverlay: View {
    let session: Session

    var body: some View {
        if let rect = session.marquee {
            Rectangle()
                .fill(Theme.accent.opacity(0.12))
                .overlay(Rectangle().strokeBorder(Theme.accent.opacity(0.8), lineWidth: 1))
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
                .allowsHitTesting(false)
        }
    }
}

/// Ícono de imán (prendido = dorado).
struct MagnetIcon: View {
    let isOn: Bool

    var body: some View {
        Canvas { ctx, size in
            let w = size.width, h = size.height
            let side = min(w, h) * 0.8
            let rect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
            let thick = side * 0.28
            var u = Path()
            // Herradura: dos patas arriba y la curva abajo.
            u.move(to: CGPoint(x: rect.minX, y: rect.minY))
            u.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            u.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: side / 2, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            u.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            u.addLine(to: CGPoint(x: rect.maxX - thick, y: rect.minY))
            u.addLine(to: CGPoint(x: rect.maxX - thick, y: rect.midY))
            u.addArc(center: CGPoint(x: rect.midX, y: rect.midY), radius: side / 2 - thick, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            u.addLine(to: CGPoint(x: rect.minX + thick, y: rect.minY))
            u.closeSubpath()
            let body = isOn ? HW.gold : HW.dim
            ctx.fill(u, with: .color(body))
            // Puntas plateadas.
            let tip = side * 0.22
            ctx.fill(Path(CGRect(x: rect.minX, y: rect.minY, width: thick, height: tip)), with: .color(isOn ? Color.white : HW.faint))
            ctx.fill(Path(CGRect(x: rect.maxX - thick, y: rect.minY, width: thick, height: tip)), with: .color(isOn ? Color.white : HW.faint))
        }
        .accessibilityLabel(isOn ? tr("Imán prendido") : tr("Imán apagado"))
    }
}

#if os(macOS)
/// Rueda del mouse sobre las pistas (zoom como en REAPER). Solo actúa con el mouse encima del arreglo.
@MainActor
final class ArrangementWheelMonitor {
    /// Zona de las pistas en coordenadas de la ventana (la usa también la prueba automática).
    static var lastArea: CGRect = .zero
    var area: CGRect = .zero
    weak var window: NSWindow?
    private var monitor: Any?

    func start(_ handler: @escaping (NSEvent, CGFloat) -> Bool) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            nonisolated(unsafe) let e = event
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, let window = self.window, window.attachedSheet == nil else { return false }
                let p: NSPoint
                if e.window === window {
                    p = e.locationInWindow
                } else if e.window == nil, window.isKeyWindow, window.frame.contains(e.locationInWindow) {
                    // Eventos sin ventana (generados por otra app o utilidad): la posición viene en la pantalla.
                    p = window.convertPoint(fromScreen: e.locationInWindow)
                } else {
                    return false
                }
                guard self.area.contains(p) else { return false }
                return handler(e, p.x - self.area.minX)
            }
            return handled ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Entrega el rectángulo de la vista en coordenadas de la ventana (y la ventana).
struct FrameReader: NSViewRepresentable {
    let onChange: (CGRect, NSWindow?) -> Void

    func makeNSView(context: Context) -> FrameReportingView {
        let view = FrameReportingView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: FrameReportingView, context: Context) {
        nsView.onChange = onChange
        nsView.report()
    }

    final class FrameReportingView: NSView {
        var onChange: ((CGRect, NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { report() }
        override func setFrameSize(_ newSize: NSSize) {
            super.setFrameSize(newSize)
            report()
        }
        override func setFrameOrigin(_ newOrigin: NSPoint) {
            super.setFrameOrigin(newOrigin)
            report()
        }
        func report() {
            let rect = window == nil ? .zero : convert(bounds, to: nil)
            let window = self.window
            DispatchQueue.main.async { [weak self] in self?.onChange?(rect, window) }
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
#endif

// MARK: - Encabezado de línea de tiempo: secciones + regla

struct TimelineHeader: View {
    @Bindable var session: Session
    let offsetX: CGFloat
    let width: CGFloat

    @State private var renamingSection: SongSection?
    @State private var renamingMarker: Marker?
    @State private var renameText = ""

    private var pps: Double { session.pixelsPerSecond }

    var body: some View {
        VStack(spacing: 0) {
            sectionBar
                .frame(height: ArrangementView.sectionBarHeight)
            ruler
                .frame(height: ArrangementView.rulerHeight)
        }
        .background(Theme.panel)
        .alert(renamingMarker != nil ? tr("Renombrar marcador") : tr("Renombrar sección"), isPresented: Binding(
            get: { renamingSection != nil || renamingMarker != nil },
            set: { if !$0 { renamingSection = nil; renamingMarker = nil } })) {
            TextField("Nombre", text: $renameText)
            Button("Cancelar", role: .cancel) { renamingSection = nil; renamingMarker = nil }
            Button("Guardar") {
                if let id = renamingMarker?.id {
                    session.edit { p in
                        if let i = p.markers.firstIndex(where: { $0.id == id }) { p.markers[i].name = renameText }
                    }
                }
                if let id = renamingSection?.id {
                    session.edit { p in
                        if let i = p.sections.firstIndex(where: { $0.id == id }) { p.sections[i].name = renameText }
                    }
                }
                renamingSection = nil
                renamingMarker = nil
            }
        }
    }

    private var sectionBar: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(session.project.sections) { section in
                let x = CGFloat(section.start * pps) - offsetX
                let w = CGFloat(section.length * pps)
                if x + w > 0 && x < max(width, 1) + 200 {
                    sectionChip(section, width: w)
                        .offset(x: x)
                }
            }
        }
        // Una sección larga (con mucho zoom) no debe ensanchar la barra: se recorta al ancho visible.
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .clipped()
    }

    private func sectionChip(_ section: SongSection, width: CGFloat) -> some View {
        let isCurrent = session.currentSectionID == section.id
        return Button {
            session.seek(to: section.start)
        } label: {
            HStack(spacing: 4) {
                Text(width > 60 ? section.name : section.kind.shortName)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(width: max(2, width - 2), height: ArrangementView.sectionBarHeight - 6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(section.kind.color.opacity(isCurrent ? 0.42 : 0.2))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(section.kind.color.opacity(isCurrent ? 0.95 : 0.4), lineWidth: 1)
            )
            .foregroundStyle(isCurrent ? Color.white : section.kind.color)
        }
        .buttonStyle(.plain)
        .padding(.top, 3)
        .contextMenu {
            Button { session.loopSection(section.id) } label: { Label("Repetir esta sección", systemImage: "repeat") }
            Button {
                renameText = section.name
                renamingSection = section
            } label: { Label("Renombrar", systemImage: "pencil") }
            Menu("Tipo") {
                ForEach(SectionKind.allCases, id: \.self) { kind in
                    Button(kind.displayName) {
                        session.edit { p in
                            if let i = p.sections.firstIndex(where: { $0.id == section.id }) {
                                p.sections[i].kind = kind
                                p.sections[i].name = kind.displayName
                            }
                        }
                    }
                }
            }
            Menu("Largo") {
                ForEach([2, 4, 8, 12, 16], id: \.self) { bars in
                    Button("\(bars) compases") {
                        session.edit { p in
                            if let i = p.sections.firstIndex(where: { $0.id == section.id }) {
                                p.sections[i].length = p.timeline.seconds(atBar: Double(bars))
                            }
                        }
                    }
                }
            }
            Divider()
            Button(role: .destructive) { session.edit { $0.removeSection(section.id) } } label: {
                Label("Eliminar", systemImage: "trash")
            }
        }
    }

    private var ruler: some View {
        Canvas { ctx, size in
            let timeline = session.project.timeline
            let barPx = timeline.secondsPerBar * pps
            // Etiquetas cada N compases para que no se encimen.
            var labelEvery = 1
            while Double(labelEvery) * barPx < 44 { labelEvery *= 2 }

            let loop = session.project.loop
            if loop.length > 0.05 {
                let x0 = CGFloat(loop.start * pps) - offsetX
                let x1 = CGFloat(loop.end * pps) - offsetX
                let color = Theme.loop.opacity(loop.isEnabled ? 0.35 : 0.12)
                ctx.fill(Path(roundedRect: CGRect(x: x0, y: 3, width: x1 - x0, height: 6), cornerRadius: 3), with: .color(color))
            }

            let firstBar = max(0, Int(floor(Double(offsetX) / barPx)))
            let lastBar = Int(ceil(Double(offsetX + size.width) / barPx))
            if lastBar >= firstBar {
                for bar in firstBar...lastBar {
                    let x = CGFloat(Double(bar) * barPx) - offsetX
                    let labeled = bar % labelEvery == 0
                    ctx.fill(Path(CGRect(x: x, y: labeled ? 10 : 18, width: 1, height: labeled ? 16 : 8)),
                             with: .color(Color.white.opacity(labeled ? 0.35 : 0.15)))
                    if labeled {
                        ctx.draw(Text("\(bar + 1)").font(.system(size: 10, weight: .semibold, design: .rounded))
                                    .foregroundStyle(Theme.textSecondary),
                                 at: CGPoint(x: x + 4, y: 15), anchor: .leading)
                    }
                }
            }
        }
        .overlay { RulerCursor(session: session, offsetX: offsetX) }
        .contentShape(Rectangle())
        .gesture(
            // Clic: mueve el cursor. Arrastre: selección de tiempo (el loop la sigue), como en REAPER.
            DragGesture(minimumDistance: 0)
                .onChanged { g in
                    guard abs(g.translation.width) > 4 else { return }
                    let a = session.snap(Double(g.startLocation.x + offsetX) / pps)
                    let b = session.snap(Double(g.location.x + offsetX) / pps)
                    session.setTimeSelection(a, b)
                }
                .onEnded { g in
                    if abs(g.translation.width) <= 4 {
                        session.seek(to: session.snap(Double(g.location.x + offsetX) / pps))
                    }
                }
        )
        .overlay(alignment: .topLeading) { markerFlags }
    }

    /// Banderas de marcadores numerados sobre la regla.
    private var markerFlags: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.allowsHitTesting(false)
            ForEach(session.project.markers) { marker in
                let x = CGFloat(marker.time * pps) - offsetX
                if x > -40 && x < max(width, 1) + 40 {
                    Button { session.seek(to: marker.time) } label: {
                        Text(marker.name.isEmpty ? "\(marker.number)" : "\(marker.number) \(marker.name)")
                            .font(.system(size: 9, weight: .heavy, design: .rounded))
                            .lineLimit(1)
                            .padding(.horizontal, 4)
                            .frame(height: 13)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Theme.record))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .offset(x: x, y: 0)
                    .contextMenu {
                        Button {
                            renameText = marker.name
                            renamingMarker = marker
                        } label: { Label("Renombrar", systemImage: "pencil") }
                        Button(role: .destructive) { session.edit { $0.removeMarker(marker.id) } } label: {
                            Label("Eliminar marcador", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}
