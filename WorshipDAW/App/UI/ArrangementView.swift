import SwiftUI
import UniformTypeIdentifiers
import WorshipDAWCore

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
        max(CGFloat(session.project.tracks.count) * trackHeight + 140, visibleRect.height)
    }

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
                    Image(systemName: "squareshape.split.3x3")
                        .foregroundStyle(session.snapEnabled ? Theme.accent : Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Ajustar a la grilla")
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
        VStack(spacing: 0) {
            ForEach(session.project.tracks) { track in
                TrackHeaderView(session: session, track: track, compact: compact,
                                onShowInspector: { onShowTrackInspector(track.id) }, rowHeight: trackHeight)
                    .frame(height: trackHeight)
            }
            Spacer(minLength: 0)
        }
        .offset(y: -visibleRect.minY)
    }

    // MARK: Carriles

    private var lanesScroll: some View {
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                Color.clear.frame(width: contentWidth, height: contentHeight)

                GridCanvas(timeline: session.project.timeline, pps: pps, offsetX: visibleRect.minX,
                           trackCount: session.project.tracks.count, trackHeight: trackHeight,
                           sections: session.project.sections)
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
                        TrackLaneView(session: session, track: track, trackIndex: index, trackHeight: trackHeight,
                                      visibleStart: window.start, visibleEnd: window.end,
                                      sampleRate: session.project.sampleRate, viewport: viewport)
                            .equatable()
                            .frame(width: contentWidth, height: trackHeight)
                    }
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
            }
            .frame(width: contentWidth, height: contentHeight, alignment: .topLeading)
            .contentShape(Rectangle())
            .dropDestination(for: URL.self) { urls, location in
                let time = session.snap(Double(location.x) / pps)
                let index = Int(location.y / trackHeight)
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
    }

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
    let pps: Double
    let offsetX: CGFloat
    let trackCount: Int
    let trackHeight: CGFloat
    let sections: [SongSection]

    var body: some View {
        Canvas { ctx, size in
            // Bandas de carril alternadas
            for i in 0..<trackCount {
                let rect = CGRect(x: 0, y: CGFloat(i) * trackHeight, width: size.width, height: trackHeight)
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
            // Líneas de compás y tiempo
            let beatPx = timeline.secondsPerBeat * pps
            let showBeats = beatPx >= 14
            let firstBeat = Int(floor(Double(offsetX) / beatPx))
            let lastBeat = Int(ceil(Double(offsetX + size.width) / beatPx))
            guard lastBeat >= firstBeat else { return }
            for beat in max(0, firstBeat)...max(0, lastBeat) {
                let isBar = beat % timeline.beatsPerBar == 0
                if !isBar && !showBeats { continue }
                let x = CGFloat(Double(beat) * beatPx) - offsetX
                ctx.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)),
                         with: .color(Color.white.opacity(isBar ? 0.075 : 0.03)))
            }
        }
    }
}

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
        .alert(renamingMarker != nil ? "Renombrar marcador" : "Renombrar sección", isPresented: Binding(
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
