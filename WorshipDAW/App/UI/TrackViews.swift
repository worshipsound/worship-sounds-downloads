import Observation
import SwiftUI
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

// MARK: - Cabecera de pista

struct TrackHeaderView: View {
    @Bindable var session: Session
    let track: Track
    var compact = false
    var onShowInspector: () -> Void = {}
    /// Alto y posición de las pistas (para saber adónde se movió al arrastrar la cabecera).
    var layout: TrackLayout? = nil
    var defaultHeight: CGFloat = 76

    @State private var isRenaming = false
    @State private var renameText = ""
    /// Arrastre vertical de la cabecera para cambiar el orden de las pistas.
    @State private var reorderOffset: CGFloat = 0

    private var isSelected: Bool { session.selectedTrackID == track.id }

    /// Alto actual de la pista (el que se está arrastrando, si es esta).
    private var rowHeight: CGFloat {
        if let preview = session.trackHeightPreview, preview.id == track.id { return CGFloat(preview.height) }
        return CGFloat(track.height ?? Double(defaultHeight))
    }
    /// Pista baja: sin el medidor.
    private var isShort: Bool { !compact && rowHeight < 68 }
    /// Pista muy baja: una sola fila (nombre, M, S, R); así nada se sale de la pista y el borde de abajo
    /// siempre se puede agarrar para volver a agrandarla.
    private var isTiny: Bool { !compact && rowHeight < 54 }

    var body: some View {
        HStack(spacing: 0) {
            RoundedRectangle(cornerRadius: 2)
                .fill(track.color.color)
                .frame(width: 4)
                .padding(.vertical, isTiny ? 5 : 8)
                .shadow(color: track.color.color.opacity(0.7), radius: isSelected ? 6 : 0)
            VStack(alignment: .leading, spacing: compact || isShort ? 5 : 7) {
                HStack(spacing: 6) {
                    Image(systemName: track.symbol)
                        .font(.system(size: compact ? 10 : 12, weight: .semibold))
                        .foregroundStyle(track.isVocalOrGuitar ? HW.gold : HW.blue)
                        .frame(width: compact ? 18 : 22, height: compact ? 18 : 22)
                        .insetDisplay(radius: 4, fill: Color(hex: 0x111317))
                        .help(track.isBus ? tr("Pista de envío") : track.role.displayName)
                    Text(track.name)
                        .font(.system(size: compact ? 12 : 13.5, weight: .semibold))
                        .foregroundStyle(isSelected ? HW.goldHi : Theme.textPrimary.opacity(0.9))
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isTiny {
                        PillToggle(label: "M", isOn: track.isMuted, tint: Theme.mute, size: 18) {
                            session.updateTrack(track.id) { $0.isMuted.toggle() }
                        }
                        PillToggle(label: "S", isOn: track.isSolo, tint: Theme.solo, size: 18) {
                            session.updateTrack(track.id) { $0.isSolo.toggle() }
                        }
                        PillToggle(label: "R", isOn: track.isArmed, tint: Theme.record, size: 18) {
                            session.updateTrack(track.id) { $0.isArmed.toggle() }
                        }
                    }
                    if track.isInstrument && !compact {
                        // Instrumento de la pista MIDI: clic para abrir su interfaz.
                        Button {
                            if let ref = track.instrument { session.openPlugin(ref, trackID: track.id) }
                            else { session.chooseInstrument(for: track.id) }
                        } label: {
                            Text(track.instrument?.name ?? tr("Instrumento…"))
                                .font(.system(size: 9, weight: .bold))
                                .lineLimit(1)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .insetDisplay(radius: 3)
                                .foregroundStyle(Theme.textPrimary)
                                .frame(maxWidth: 84, alignment: .trailing)
                        }
                        .buttonStyle(.plain)
                        .help("Abrir el instrumento (clic derecho para cambiarlo)")
                        .contextMenu {
                            Button("Cambiar instrumento…") { session.chooseInstrument(for: track.id) }
                        }
                    }
                    if !compact {
                        // Prender / apagar todos los efectos de la pista (el botón de bypass de FX de REAPER).
                        FXPowerButton(isOn: !track.fxBypassed, size: 18, isEnabled: !track.inserts.isEmpty,
                                      help: track.fxBypassed ? tr("Prender todos los efectos de la pista")
                                                             : tr("Apagar todos los efectos de la pista")) {
                            session.toggleTrackFX(track.id)
                        }
                        // Plugins de la pista, sin tener que abrir el mezclador.
                        Menu {
                            PluginMenuItems(session: session, track: track)
                        } label: {
                            Text(track.inserts.isEmpty ? "FX" : "FX \(track.inserts.count)")
                                .font(.system(size: 9, weight: .heavy))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2)
                                .background(MetalKeyFace(isOn: false, tint: HW.gold))
                                .foregroundStyle(track.inserts.isEmpty || track.fxBypassed ? HW.dim : HW.gold)
                                .strikethrough(track.fxBypassed && !track.inserts.isEmpty)
                                .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("Plugins de la pista")
                    }
                }
                if !isTiny {
                HStack(spacing: 4) {
                    PillToggle(label: "M", isOn: track.isMuted, tint: Theme.mute, size: 22) {
                        session.updateTrack(track.id) { $0.isMuted.toggle() }
                    }
                    PillToggle(label: "S", isOn: track.isSolo, tint: Theme.solo, size: 22) {
                        session.updateTrack(track.id) { $0.isSolo.toggle() }
                    }
                    PillToggle(label: "R", isOn: track.isArmed, tint: Theme.record, size: 22) {
                        session.updateTrack(track.id) { $0.isArmed.toggle() }
                    }
                    .contextMenu { TrackInputMenu(session: session, track: track) }
                    if !track.isInstrument && !track.isBus {
                        MonitorButton(session: session, track: track, size: 22)
                    }
                    if compact && !track.inserts.isEmpty {
                        // pista baja: el FX va acá
                        FXPowerButton(isOn: !track.fxBypassed, size: 22,
                                      help: track.fxBypassed ? tr("Prender todos los efectos de la pista")
                                                             : tr("Apagar todos los efectos de la pista")) {
                            session.toggleTrackFX(track.id)
                        }
                    }
                    if !compact {
                        // Automatización de volumen (como el botón de envolventes de REAPER).
                        PillToggle(label: "A", isOn: track.volumeEnvelope.isVisible, tint: HW.gold, size: 22) {
                            session.toggleEnvelopeVisible(track.id)
                        }
                        .overlay(alignment: .topTrailing) {
                            if !track.volumeEnvelope.points.isEmpty && !track.volumeEnvelope.isVisible {
                                Circle().fill(track.volumeEnvelope.isActive ? HW.gold : HW.dim).frame(width: 5, height: 5).offset(x: 1, y: -1)
                            }
                        }
                        .help("Automatización de volumen: mostrar u ocultar la línea de volumen de la pista")
                        .contextMenu { EnvelopeMenuItems(session: session, track: track) }
                    }
                    if track.isArmed {
                        Text(track.isInstrument ? "MIDI" : track.input.shortName)
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundStyle(Theme.record)
                            .lineLimit(1)
                    }
                    if !compact {
                        Slider(value: Binding(
                            get: { Fader.position(for: track.volumeDB) },
                            set: { pos in
                                session.updateTrack(track.id, undoable: false) { $0.volumeDB = (Fader.db(for: pos) * 10).rounded() / 10 }
                            }), in: 0...1, onEditingChanged: { began in if began { session.beginGesture() } })
                            .controlSize(.mini)
                            .tint(HW.gold)
                            .padding(.leading, 4)
                        Text(formatDB(track.volumeDB))
                            .font(Theme.mono(9))
                            .foregroundStyle(Theme.textTertiary)
                            .frame(width: 34, alignment: .trailing)
                    }
                    // Paneo: izquierda / derecha (como la perilla de paneo de la cabecera en REAPER)
                    if compact { Spacer(minLength: 0) }
                    MiniPanKnob(pan: Binding(get: { track.pan },
                                             set: { v in session.updateTrack(track.id, undoable: false) { $0.pan = v } }),
                                size: 18, onBegin: { session.beginGesture() })
                }
                }
                if !isShort {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !session.metersRunning)) { _ in
                        MiniMeter(level: session.audio.meters.read(track.id))
                    }
                }
            }
            .padding(.leading, 9)
            .padding(.trailing, 10)
        }
        .frame(maxHeight: .infinity)
        // Nada se sale de la pista (si no, tapaba el borde para estirar de la pista de arriba o de abajo).
        .clipped()
        .background(
            LinearGradient(colors: isSelected ? [Color(hex: 0x353B43), Color(hex: 0x262A30)] : [Color(hex: 0x2A2F36), Color(hex: 0x1E2227)],
                           startPoint: .top, endPoint: .bottom)
        )
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black).frame(height: 1) }
        .contentShape(Rectangle())
        .offset(y: reorderOffset)
        .shadow(color: reorderOffset == 0 ? .clear : .black.opacity(0.6), radius: 10, y: 4)
        .zIndex(reorderOffset == 0 ? 0 : 10)
        .gesture(
            // Arrastrar la cabecera hacia arriba o abajo cambia el orden de las pistas.
            DragGesture(minimumDistance: 8)
                .onChanged { g in
                    if reorderOffset == 0 { session.selectedTrackID = track.id }
                    let index = session.project.trackIndex(track.id) ?? 0
                    let layout = layout ?? TrackLayout(tracks: session.project.tracks, defaultHeight: defaultHeight)
                    let top = -layout.y(index)
                    let bottom = layout.total - layout.y(index) - layout.height(index)
                    reorderOffset = min(bottom, max(top, g.translation.height))
                }
                .onEnded { _ in
                    guard reorderOffset != 0 else { return }
                    let index = session.project.trackIndex(track.id) ?? 0
                    let layout = layout ?? TrackLayout(tracks: session.project.tracks, defaultHeight: defaultHeight)
                    let target = layout.target(from: index, dy: reorderOffset)
                    reorderOffset = 0
                    session.moveTrack(track.id, by: target - index)
                }
        )
        .onTapGesture(count: 2) {
            session.selectedTrackID = track.id
            onShowInspector()
        }
        .onTapGesture {
            endTextEditing()
            session.selectedTrackID = track.id
        }
        .contextMenu {
            Button {
                renameText = track.name
                isRenaming = true
            } label: { Label("Renombrar", systemImage: "pencil") }
            Menu {
                ForEach(TrackColor.allCases, id: \.self) { color in
                    Button(color.displayName) { session.updateTrack(track.id) { $0.color = color } }
                }
            } label: { Label("Color", systemImage: "paintpalette") }
            if track.isInstrument {
                Button { session.createMIDIClip(on: track.id) } label: {
                    Label("Nuevo ítem MIDI en el cursor", systemImage: "pianokeys")
                }
                Button { session.exportMIDI(trackID: track.id) } label: {
                    Label("Exportar MIDI de la pista…", systemImage: "square.and.arrow.up")
                }
                .disabled(track.midiClips.allSatisfy { $0.notes.isEmpty })
            }
            Menu {
                PluginMenuItems(session: session, track: track)
            } label: { Label("Plugins", systemImage: "puzzlepiece.extension") }
            Menu {
                SendTargetsMenu(session: session, track: track)
            } label: { Label("Envíos (\(track.sends.count))", systemImage: "arrow.triangle.branch") }
            if track.isBus {
                Menu {
                    ReceiveFromMenu(session: session, bus: track)
                } label: { Label("Adherir pistas (recibe de)", systemImage: "arrow.triangle.merge") }
            }
            Menu {
                EnvelopeMenuItems(session: session, track: track)
            } label: { Label("Automatización de volumen", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
            if !track.isInstrument {
                Button { session.applyTrackFX(to: Set(track.clips.map(\.id))) } label: {
                    Label("Aplicar los efectos prendidos a todo el audio de la pista", systemImage: "wand.and.stars")
                }
                .disabled(track.clips.isEmpty || !track.inserts.contains { track.isInsertActive($0) })
            }
            Button { onShowInspector() } label: { Label("Inspector", systemImage: "slider.horizontal.3") }
            Menu {
                ForEach(TrackHeightChoice.allCases, id: \.self) { choice in
                    Button(tr(choice.name)) { session.setTrackHeight(track.id, to: choice.height(defaultHeight)) }
                }
            } label: { Label("Alto de la pista", systemImage: "arrow.up.and.down") }
            Divider()
            Button { session.moveTrack(track.id, by: -1) } label: { Label("Subir pista", systemImage: "arrow.up") }
                .disabled(session.project.tracks.first?.id == track.id)
            Button { session.moveTrack(track.id, by: 1) } label: { Label("Bajar pista", systemImage: "arrow.down") }
                .disabled(session.project.tracks.last?.id == track.id)
            Divider()
            Button(role: .destructive) { session.removeTrack(track.id) } label: {
                Label("Eliminar pista", systemImage: "trash")
            }
        }
        .alert("Renombrar pista", isPresented: $isRenaming) {
            TextField("Nombre", text: $renameText)
            Button("Cancelar", role: .cancel) {}
            Button("Guardar") { session.updateTrack(track.id) { $0.name = renameText } }
        }
    }
}

/// Altos rápidos de una pista (clic derecho en la cabecera).
enum TrackHeightChoice: CaseIterable {
    case small, normal, large, huge

    var name: String {
        switch self {
        case .small: "Chica"
        case .normal: "Normal"
        case .large: "Grande"
        case .huge: "Muy grande"
        }
    }

    func height(_ normal: CGFloat) -> Double {
        switch self {
        case .small: 46
        case .normal: Double(normal)
        case .large: 140
        case .huge: 240
        }
    }
}

/// Borde para cambiar el alto de una pista (como en REAPER): arrastrar la línea de abajo de la cabecera.
/// Doble clic: alto normal.
struct TrackResizeHandle: View {
    let session: Session
    let track: Track
    let defaultHeight: CGFloat

    static let thickness: CGFloat = 12
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(maxWidth: .infinity)
            .frame(height: Self.thickness)
            .overlay {
                if start != nil { Rectangle().fill(HW.gold.opacity(0.8)).frame(height: 2) }
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        if start == nil { start = track.height ?? Double(defaultHeight) }
                        let h = min(Session.maxTrackHeight, max(Session.minTrackHeight, (start ?? 76) + g.translation.height))
                        session.trackHeightPreview = (track.id, h)
                    }
                    .onEnded { _ in
                        if let preview = session.trackHeightPreview { session.setTrackHeight(track.id, to: preview.height) }
                        session.trackHeightPreview = nil
                        start = nil
                    }
            )
            .onTapGesture(count: 2) {
                session.setTrackHeight(track.id, to: Double(defaultHeight))
            }
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            #endif
            .help("Arrastra para cambiar el alto de la pista (doble clic: alto normal)")
    }
}

// MARK: - Carril de pista

struct TrackLaneView: View, Equatable {
    @Bindable var session: Session
    let track: Track
    let trackIndex: Int
    let trackHeight: CGFloat
    let visibleStart: Double
    let visibleEnd: Double
    let sampleRate: Double
    let viewport: ArrangementViewport
    let layout: TrackLayout

    /// Un carril solo se redibuja si cambió su pista o el bloque visible (no al mover faders de otras pistas).
    nonisolated static func == (lhs: TrackLaneView, rhs: TrackLaneView) -> Bool {
        lhs.track == rhs.track && lhs.trackIndex == rhs.trackIndex && lhs.trackHeight == rhs.trackHeight
            && lhs.visibleStart == rhs.visibleStart && lhs.visibleEnd == rhs.visibleEnd
            && lhs.sampleRate == rhs.sampleRate && lhs.layout == rhs.layout
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(count: 2, coordinateSpace: .local) { location in
                    // Doble clic en una pista de instrumento: nuevo ítem MIDI para dibujar notas.
                    if track.isInstrument {
                        session.createMIDIClip(on: track.id, at: Double(location.x) / session.pixelsPerSecond)
                    }
                }
                .onTapGesture(coordinateSpace: .local) { location in
                    endTextEditing()
                    session.selectedTrackID = track.id
                    session.selectedClipID = nil
                    session.seek(to: session.snap(Double(location.x) / session.pixelsPerSecond))
                }
                .gesture(marqueeGesture)
            LiveRecordingOverlay(session: session, trackID: track.id, isInstrument: track.isInstrument,
                                 trackHeight: trackHeight, tint: track.color.color)
            ForEach(track.midiClips) { clip in
                if clip.end >= visibleStart - 1 && clip.start <= visibleEnd + 1 {
                    MIDIClipView(session: session, clip: clip, track: track, trackIndex: trackIndex, trackHeight: trackHeight,
                                 layout: layout)
                }
            }
            ForEach(track.clips) { clip in
                if clip.end >= visibleStart - 1 && clip.start <= visibleEnd + 1 {
                    ClipView(session: session, clip: clip, track: track, trackIndex: trackIndex,
                             trackHeight: trackHeight, visibleStart: visibleStart, visibleEnd: visibleEnd,
                             sampleRate: sampleRate, viewport: viewport, layout: layout)
                }
            }
            if track.volumeEnvelope.isVisible {
                VolumeEnvelopeOverlay(session: session, track: track, trackHeight: trackHeight,
                                      visibleStart: visibleStart, visibleEnd: visibleEnd)
            }
        }
    }
}

extension TrackLaneView {
    /// Arrastrar en una zona vacía dibuja un rectángulo y selecciona los ítems que toca (de varias pistas).
    var marqueeGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(ArrangementView.lanesSpace))
            .onChanged { g in
                if session.marqueeAnchor == nil {
                    endTextEditing()
                    session.beginMarquee(adding: selectionModifierHeld())
                    session.marqueeAnchor = g.startLocation
                }
                // El arreglo calcula la selección (y se desplaza solo si el mouse llega a un borde).
                session.marqueePoint = g.location
            }
            .onEnded { _ in session.endMarquee() }
    }
}

// MARK: - Clip

struct ClipView: View {
    @Bindable var session: Session
    let clip: Clip
    let track: Track
    let trackIndex: Int
    let trackHeight: CGFloat
    let visibleStart: Double
    let visibleEnd: Double
    let sampleRate: Double
    let viewport: ArrangementViewport
    let layout: TrackLayout

    @State private var moveDelta: Double = 0
    @State private var laneDelta: Int = 0
    @State private var trimStartDelta: Double = 0
    @State private var trimEndDelta: Double = 0
    @State private var isDragging = false
    @State private var isStretching = false

    private var isSelected: Bool { session.selectedClipIDs.contains(clip.id) }
    private var pps: Double { session.pixelsPerSecond }
    private var tint: Color { track.regionTint }

    /// Corrimiento mientras se arrastra este clip o, si está seleccionado, otro de la selección.
    private var effectiveMove: Double { isDragging ? moveDelta : (isSelected ? session.itemDrag?.dt ?? 0 : 0) }
    private var effectiveLanes: Int {
        guard !isDragging, isSelected, let drag = session.itemDrag else { return laneDelta }
        return max(-trackIndex, min(session.project.tracks.count - 1 - trackIndex, drag.lanes))
    }
    private var previewStart: Double { clip.start + trimStartDelta + effectiveMove }
    private var previewDuration: Double { max(0.01, clip.duration - trimStartDelta + trimEndDelta) }
    private var previewOffset: Double { clip.offset + trimStartDelta }

    private var canDirectDrag: Bool {
        #if os(macOS)
        true
        #else
        isSelected
        #endif
    }

    var body: some View {
        let width = max(3, CGFloat(previewDuration * pps))
        let height = trackHeight - 8
        let clipX = CGFloat(previewStart * pps)
        // Porción visible del clip en coordenadas locales.
        let visX0 = max(0, CGFloat(visibleStart * pps) - clipX)
        let visX1 = min(width, CGFloat(visibleEnd * pps) - clipX)

        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(
                    LinearGradient(colors: [tint.mix(.white, isSelected ? 0.22 : 0.1), tint.mix(.black, 0.22)],
                                   startPoint: .top, endPoint: .bottom)
                )
                // Traslúcido: se ve la grilla y el carril a través del clip.
                .opacity(0.86)
            // franja del título
            Rectangle().fill(Color.black.opacity(0.18)).frame(height: 16)

            if visX1 > visX0 {
                WaveformView(session: session, fileName: clip.fileName, sourceOffset: previewOffset + Double(visX0) / pps,
                             pps: pps, tint: tint.mix(.white, 0.72), sampleRate: sampleRate)
                    .frame(width: visX1 - visX0, height: height - 18)
                    .offset(x: visX0, y: 16)
                    .allowsHitTesting(false)
            }

            ClipNameLabel(viewport: viewport, name: clip.name + clip.processingBadge, clipX: clipX, clipWidth: width)

            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(isSelected ? Color.white.opacity(0.9) : Color.black.opacity(0.7), lineWidth: isSelected ? 1.5 : 1)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .overlay(alignment: .leading) { if isSelected { trimHandle(leading: true) } }
        .overlay(alignment: .trailing) { if isSelected { trimHandle(leading: false) } }
        .shadow(color: isDragging ? .black.opacity(0.5) : .clear, radius: 8, y: 4)
        .contentShape(Rectangle())
        .onTapGesture(coordinateSpace: .local) { location in
            endTextEditing()
            if selectionModifierHeld() {
                session.toggleClipSelection(clip.id)
            } else {
                // Clic en el audio: lo selecciona y lleva el cursor ahí (como en REAPER); con S se corta en ese punto.
                session.selectedClipID = clip.id
                session.seek(to: session.snap(previewStart + Double(location.x) / pps))
            }
            session.selectedTrackID = track.id
        }
        .gesture(canDirectDrag ? moveGesture : nil)
        .contextMenu { ClipContextMenu(session: session, clip: clip) }
        .offset(x: clipX, y: 4 + layout.distance(from: trackIndex, to: trackIndex + effectiveLanes))
        .zIndex(isDragging ? 10 : 0)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { g in
                if !isDragging {
                    isDragging = true
                    // Arrastrar un ítem de la selección mueve todos los seleccionados.
                    if !isSelected { session.selectedClipID = clip.id }
                    session.selectedTrackID = track.id
                }
                let raw = clip.start + Double(g.translation.width) / pps
                moveDelta = session.snap(raw) - clip.start
                laneDelta = layout.target(from: trackIndex, dy: g.translation.height) - trackIndex
                if session.selectedClipIDs.count > 1 {
                    let drag = Session.ItemDrag(dt: moveDelta, lanes: laneDelta)
                    if session.itemDrag != drag { session.itemDrag = drag }
                }
            }
            .onEnded { _ in
                let tracks = session.project.tracks
                if session.selectedClipIDs.count > 1 {
                    session.moveItems(session.selectedClipIDs, by: moveDelta, lanes: laneDelta)
                } else {
                    let newStart = clip.start + moveDelta
                    let targetIndex = trackIndex + laneDelta
                    let targetID = tracks.indices.contains(targetIndex) ? tracks[targetIndex].id : track.id
                    if abs(moveDelta) > 0.0001 || targetID != track.id {
                        session.edit { $0.moveClip(clip.id, to: newStart, trackID: targetID) }
                    }
                }
                session.itemDrag = nil
                moveDelta = 0
                laneDelta = 0
                isDragging = false
            }
    }

    private func trimHandle(leading: Bool) -> some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: 12)
            .overlay(
                Capsule()
                    .fill(Color.white.opacity(0.9))
                    .frame(width: 3, height: 22)
            )
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        // Con ⌥ el borde estira o comprime el audio en el tiempo (como en REAPER), sin cambiar la afinación.
                        isStretching = optionKeyHeld()
                        let dt = Double(g.translation.width) / pps
                        if leading {
                            let earliest = isStretching ? 0 : clip.start - clip.offset
                            let target = session.snap(clip.start + dt)
                            let clamped = min(max(target, earliest, 0), clip.end - 0.05)
                            trimStartDelta = clamped - clip.start
                        } else {
                            let maxEnd = isStretching ? .infinity : clip.start + (clip.sourceDuration - clip.offset)
                            let target = session.snap(clip.end + dt)
                            let clamped = min(max(target, clip.start + 0.05), maxEnd)
                            trimEndDelta = clamped - clip.end
                        }
                    }
                    .onEnded { _ in
                        let newStart = clip.start + trimStartDelta
                        let newEnd = clip.end + trimEndDelta
                        if isStretching {
                            session.stretchClip(clip.id, start: newStart, end: newEnd)
                        } else if leading {
                            session.edit { $0.trimClipStart(clip.id, to: newStart) }
                        } else {
                            session.edit { $0.trimClipEnd(clip.id, to: newEnd) }
                        }
                        trimStartDelta = 0
                        trimEndDelta = 0
                        isStretching = false
                    }
            )
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            #endif
            .help("Arrastra para recortar; con ⌥ estira o comprime el audio sin cambiar el tono")
    }
}

/// ¿⌥ apretada?
@MainActor
func optionKeyHeld() -> Bool {
    #if os(macOS)
    return NSEvent.modifierFlags.contains(.option)
    #else
    return false
    #endif
}

/// Toma en curso dibujada en vivo: región roja que crece con el cursor y, en pistas MIDI, las notas que vas tocando.
struct LiveRecordingOverlay: View {
    let session: Session
    let trackID: UUID
    let isInstrument: Bool
    let trackHeight: CGFloat
    let tint: Color

    var body: some View {
        if let live = session.liveRecording,
           isInstrument ? live.midiTrackIDs.contains(trackID) : live.audioTrackIDs.contains(trackID) {
            let pps = session.pixelsPerSecond
            let elapsed = max(0, session.playhead - live.start)
            let width = max(2, CGFloat(elapsed * pps))
            let height = trackHeight - 8
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Theme.record.opacity(0.18))
                if isInstrument {
                    let notes = live.notes
                    Canvas { ctx, size in
                        guard !notes.isEmpty else { return }
                        let lo = notes.map(\.pitch).min() ?? 48
                        let hi = max(notes.map(\.pitch).max() ?? 72, lo + 11)
                        let rowH = max(1.5, (size.height - 20) / CGFloat(hi - lo + 1))
                        for n in notes {
                            let x = CGFloat(n.start * pps)
                            guard x < size.width else { continue }
                            let w = max(2, min(CGFloat(n.duration * pps), size.width - x))
                            let y = 16 + CGFloat(hi - n.pitch) * rowH
                            ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: max(1.5, rowH - 0.5)), cornerRadius: 1),
                                     with: .color(tint.opacity(0.45 + 0.55 * Double(n.velocity) / 127)))
                        }
                    }
                }
                HStack(spacing: 4) {
                    Circle().fill(Theme.record).frame(width: 6, height: 6)
                    Text(isInstrument ? String(format: tr("Grabando MIDI · %@ notas"), "\(live.notes.count)") : tr("Grabando…"))
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .lineLimit(1)
                }
                .foregroundStyle(Color.white.opacity(0.9))
                .padding(.horizontal, 6)
                .padding(.top, 3)
                .frame(width: width, alignment: .leading)
                .clipped()
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Theme.record.opacity(0.8), lineWidth: 1)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .offset(x: CGFloat(live.start * pps), y: 4)
            .allowsHitTesting(false)
            .zIndex(5)
        }
    }
}

/// Nombre del clip, pegado al borde izquierdo visible aunque el clip empiece fuera de pantalla.
/// Es lo único del clip que sigue el desplazamiento píxel a píxel.
struct ClipNameLabel: View {
    let viewport: ArrangementViewport
    let name: String
    let clipX: CGFloat
    let clipWidth: CGFloat

    var body: some View {
        let x0 = min(max(0, viewport.minX - clipX), max(0, clipWidth - 24))
        Text(name)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(Color.white.opacity(0.95))
            .shadow(color: .black.opacity(0.5), radius: 1, y: 1)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.top, 3)
            .frame(maxWidth: max(0, clipWidth - x0), alignment: .leading)
            .offset(x: x0)
            .allowsHitTesting(false)
    }
}

/// Desplazamiento horizontal exacto del arreglo (lo leen solo las vistas que deben seguirlo).
@Observable
@MainActor
final class ArrangementViewport {
    var minX: CGFloat = 0
}

// MARK: - Forma de onda

struct WaveformView: View {
    let session: Session
    let fileName: String
    /// Segundo del archivo fuente que corresponde al borde izquierdo de esta vista.
    let sourceOffset: Double
    let pps: Double
    let tint: Color
    let sampleRate: Double

    var body: some View {
        let _ = session.waveformRevision
        let peaks = session.waveforms.peaks(for: fileName, projectURL: session.url, sampleRate: sampleRate)
        Canvas { ctx, size in
            guard let peaks else { return }
            let mid = size.height / 2
            let step: CGFloat = 2
            var path = Path()
            var x: CGFloat = 0
            while x < size.width {
                let t0 = sourceOffset + Double(x) / pps
                let t1 = t0 + Double(step) / pps
                let p = CGFloat(pow(peaks.peak(from: t0, to: t1), 0.75))
                let h = max(0.5, p * mid * 0.95)
                path.addRect(CGRect(x: x, y: mid - h, width: step * 0.7, height: h * 2))
                x += step
            }
            ctx.fill(path, with: .color(tint.opacity(0.95)))
        }
    }
}


/// Menú de entrada de grabación (clic derecho en el botón de armar, como en REAPER).
struct TrackInputMenu: View {
    let session: Session
    let track: Track

    var body: some View {
        if track.isInstrument {
            Section("Entrada de grabación") {
                Label("MIDI: todos los controladores", systemImage: "pianokeys")
            }
            Button {
                session.updateTrack(track.id) { $0.isArmed.toggle() }
            } label: {
                Label(track.isArmed ? tr("Desarmar") : tr("Armar para grabar MIDI"), systemImage: "record.circle")
            }
        } else {
            audioMenu
        }
    }

    @ViewBuilder private var audioMenu: some View {
        let channels = max(1, session.audio.settings.inputChannelCount)
        Section("Entrada de grabación") {
            Button { set(.off) } label: { label("Sin entrada", .off) }
            Menu("Mono") {
                ForEach(0..<channels, id: \.self) { c in
                    Button { set(.mono(c)) } label: { label(TrackInput.mono(c).displayName, .mono(c)) }
                }
            }
            if channels > 1 {
                Menu("Estéreo") {
                    ForEach(Array(stride(from: 0, to: channels - 1, by: 2)), id: \.self) { c in
                        Button { set(.stereo(c)) } label: { label(TrackInput.stereo(c).displayName, .stereo(c)) }
                    }
                }
            }
        }
        Section("Monitoreo de entrada") {
            ForEach(MonitorMode.allCases, id: \.self) { mode in
                Button {
                    session.updateTrack(track.id) { $0.monitor = mode }
                } label: {
                    if track.monitor == mode { Label(mode.displayName, systemImage: "checkmark") } else { Text(mode.displayName) }
                }
            }
        }
        Button {
            session.updateTrack(track.id) { $0.isArmed.toggle() }
        } label: {
            Label(track.isArmed ? tr("Desarmar") : tr("Armar para grabar"), systemImage: "record.circle")
        }
    }

    private func set(_ input: TrackInput) {
        session.updateTrack(track.id) { t in
            t.input = input
            if input != .off { t.isArmed = true }
        }
    }

    @ViewBuilder private func label(_ text: String, _ input: TrackInput) -> some View {
        if track.input == input {
            Label(tr(text), systemImage: "checkmark")
        } else {
            Text(tr(text))
        }
    }
}


// MARK: - Ítem MIDI

struct MIDIClipView: View {
    @Bindable var session: Session
    let clip: MIDIClip
    let track: Track
    let trackIndex: Int
    let trackHeight: CGFloat
    let layout: TrackLayout

    @State private var moveDelta: Double = 0
    @State private var laneDelta = 0
    @State private var isDragging = false
    @State private var trimDelta: Double = 0
    @State private var trimStartDelta: Double = 0

    private var isSelected: Bool { session.selectedClipIDs.contains(clip.id) }
    private var pps: Double { session.pixelsPerSecond }

    private var canDirectDrag: Bool {
        #if os(macOS)
        true
        #else
        isSelected
        #endif
    }

    private var effectiveMove: Double { isDragging ? moveDelta : (isSelected ? session.itemDrag?.dt ?? 0 : 0) }
    private var effectiveLanes: Int {
        guard !isDragging, isSelected, let drag = session.itemDrag else { return laneDelta }
        return max(-trackIndex, min(session.project.tracks.count - 1 - trackIndex, drag.lanes))
    }

    /// Borde izquierdo: arrastrar para recortar o alargar el principio (las notas no se mueven en la canción).
    private var leadingTrimHandle: some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: 12)
            .overlay(Capsule().fill(Color.white.opacity(0.9)).frame(width: 3, height: 22))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        let minimum = session.project.timeline.secondsPerBeat / 4
                        let start = session.snap(clip.start + Double(g.translation.width) / pps)
                        trimStartDelta = min(max(0, start), clip.end - minimum) - clip.start
                    }
                    .onEnded { _ in
                        let start = clip.start + trimStartDelta
                        trimStartDelta = 0
                        session.trimMIDIClipStart(clip.id, to: start)
                    }
            )
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            #endif
            .help("Arrastra para recortar o alargar el principio del ítem")
    }

    /// Borde derecho: arrastrar para alargar o acortar el ítem (ajusta a la grilla).
    private var trimHandle: some View {
        Rectangle()
            .fill(Color.white.opacity(0.001))
            .frame(width: 12)
            .overlay(Capsule().fill(Color.white.opacity(0.9)).frame(width: 3, height: 22))
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { g in
                        let minimum = session.project.timeline.secondsPerBeat / 4
                        let end = session.snap(clip.end + Double(g.translation.width) / pps)
                        trimDelta = max(clip.start + minimum, end) - clip.end
                    }
                    .onEnded { _ in
                        let duration = clip.duration + trimDelta
                        trimDelta = 0
                        session.resizeMIDIClip(clip.id, to: duration)
                    }
            )
            #if os(macOS)
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            #endif
            .help("Arrastra para alargar o acortar el ítem")
    }

    var body: some View {
        let width = max(3, CGFloat((clip.duration + trimDelta - trimStartDelta) * pps))
        let height = trackHeight - 8
        let tint = track.regionTint
        let noteShift = CGFloat(trimStartDelta * pps)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .fill(LinearGradient(colors: [tint.mix(.white, isSelected ? 0.22 : 0.1), tint.mix(.black, 0.22)],
                                     startPoint: .top, endPoint: .bottom))
                .opacity(0.86)
            // Mini piano roll
            Canvas { ctx, size in
                let range = clip.pitchRange
                let rows = CGFloat(range.upperBound - range.lowerBound + 1)
                let rowH = max(1.5, (size.height - 20) / rows)
                for n in clip.notes {
                    let x = CGFloat(n.start * pps) - noteShift
                    guard x + CGFloat(n.duration * pps) > 0 else { continue }
                    guard x < size.width else { continue }
                    let w = max(2, min(CGFloat(n.duration * pps), size.width - x))
                    let y = 16 + CGFloat(range.upperBound - n.pitch) * rowH
                    ctx.fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: max(1.5, rowH - 0.5)), cornerRadius: 1),
                             with: .color(Color.white.opacity(0.45 + 0.5 * Double(n.velocity) / 127)))
                }
            }
            .allowsHitTesting(false)
            HStack(spacing: 4) {
                Image(systemName: "pianokeys").font(.system(size: 8, weight: .bold))
                Text(clip.name).font(.system(size: 10, weight: .semibold, design: .rounded)).lineLimit(1)
            }
            .foregroundStyle(Color.white.opacity(0.9))
            .padding(.horizontal, 6)
            .padding(.top, 3)
            RoundedRectangle(cornerRadius: 3, style: .continuous)
                .strokeBorder(isSelected ? Color.white.opacity(0.9) : Color.black.opacity(0.7), lineWidth: isSelected ? 1.5 : 1)
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
        .contentShape(Rectangle())
        .overlay(alignment: .leading) { if isSelected { leadingTrimHandle } }
        .overlay(alignment: .trailing) { if isSelected { trimHandle } }
        .onTapGesture(count: 2) {
            // Doble clic: abrir en el editor MIDI (como en REAPER).
            session.openMIDIEditor(clip.id)
        }
        .onTapGesture(coordinateSpace: .local) { location in
            endTextEditing()
            if selectionModifierHeld() {
                session.toggleClipSelection(clip.id)
            } else {
                session.selectedClipID = clip.id
                session.seek(to: session.snap(clip.start + Double(location.x) / pps))
            }
            session.selectedTrackID = track.id
        }
        .gesture(canDirectDrag ? moveGesture : nil)
        .contextMenu {
            Button { session.openMIDIEditor(clip.id) } label: {
                Label("Abrir en el editor MIDI", systemImage: "pianokeys")
            }
            ItemEditMenuItems(session: session, itemID: clip.id)
            Button { session.exportMIDI(clipID: clip.id) } label: {
                Label("Exportar MIDI…", systemImage: "square.and.arrow.up")
            }
            .disabled(clip.notes.isEmpty)
            Divider()
            Button(role: .destructive) { session.ensureSelected(clip.id); session.deleteSelection() } label: {
                Label("Eliminar", systemImage: "trash")
            }
        }
        .offset(x: CGFloat((clip.start + effectiveMove + trimStartDelta) * pps), y: 4 + layout.distance(from: trackIndex, to: trackIndex + effectiveLanes))
        .zIndex(isDragging ? 10 : 0)
    }

    private var moveGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { g in
                if !isDragging {
                    isDragging = true
                    if !isSelected { session.selectedClipID = clip.id }
                    session.selectedTrackID = track.id
                }
                moveDelta = session.snap(clip.start + Double(g.translation.width) / pps) - clip.start
                laneDelta = layout.target(from: trackIndex, dy: g.translation.height) - trackIndex
                if session.selectedClipIDs.count > 1 {
                    let drag = Session.ItemDrag(dt: moveDelta, lanes: laneDelta)
                    if session.itemDrag != drag { session.itemDrag = drag }
                }
            }
            .onEnded { _ in
                if session.selectedClipIDs.count > 1 {
                    session.moveItems(session.selectedClipIDs, by: moveDelta, lanes: laneDelta)
                } else {
                    let tracks = session.project.tracks
                    let target = trackIndex + laneDelta
                    let targetID = tracks.indices.contains(target) ? tracks[target].id : track.id
                    let newStart = clip.start + moveDelta
                    session.edit { $0.moveMIDIClip(clip.id, to: newStart, trackID: targetID) }
                }
                session.itemDrag = nil
                moveDelta = 0
                laneDelta = 0
                isDragging = false
            }
    }
}

// MARK: - Menús de ítems (clic derecho)

/// ¿Mayúsculas o ⌘ apretada? (suma o quita un ítem de la selección, como Ctrl + clic en REAPER).
@MainActor
func selectionModifierHeld() -> Bool {
    #if os(macOS)
    return !NSEvent.modifierFlags.intersection([.shift, .command]).isEmpty
    #else
    return false
    #endif
}

/// Dividir, copiar, cortar, pegar y duplicar: comunes a ítems de audio y MIDI.
struct ItemEditMenuItems: View {
    let session: Session
    let itemID: UUID

    var body: some View {
        Divider()
        Button { session.ensureSelected(itemID); session.splitAtPlayhead() } label: {
            Label("Dividir en el cursor   (S)", systemImage: "scissors")
        }
        if session.hasTimeSelection {
            Button { session.ensureSelected(itemID); session.splitAtTimeSelection() } label: {
                Label("Dividir en la selección de tiempo", systemImage: "scissors.badge.ellipsis")
            }
        }
        Divider()
        Button { session.ensureSelected(itemID); session.copySelection() } label: {
            Label("Copiar   (⌘C)", systemImage: "doc.on.doc")
        }
        Button { session.ensureSelected(itemID); session.cutSelection() } label: {
            Label("Cortar   (⌘X)", systemImage: "scissors")
        }
        Button { session.paste() } label: {
            Label("Pegar en el cursor   (⌘V)", systemImage: "doc.on.clipboard")
        }
        .disabled(session.clipboard == nil)
        Button { session.selectedClipID = itemID; session.duplicateSelection() } label: {
            Label("Duplicar", systemImage: "plus.square.on.square")
        }
    }
}

/// Clic derecho en un clip de audio: editar, invertir y cambiar los canales (actúa sobre todos los seleccionados).
struct ClipContextMenu: View {
    let session: Session
    let clip: Clip

    var body: some View {
        Button {
            session.reverseClips(session.audioClipTargets(for: clip.id))
        } label: {
            Label(clip.isReversed ? tr("Quitar reversa (volver al derecho)") : tr("Invertir (reversa)"),
                  systemImage: "arrow.uturn.backward")
        }
        Menu {
            ForEach(ClipChannelMode.allCases, id: \.self) { mode in
                Button {
                    session.setChannelMode(mode, for: session.audioClipTargets(for: clip.id))
                } label: {
                    if clip.channelMode == mode { Label(mode.displayName, systemImage: "checkmark") } else { Text(mode.displayName) }
                }
            }
        } label: { Label("Estéreo / mono", systemImage: "speaker.wave.2") }
        Button {
            session.applyTrackFX(to: session.audioClipTargets(for: clip.id))
        } label: {
            Label("Aplicar los efectos prendidos de la pista", systemImage: "wand.and.stars")
        }
        ItemEditMenuItems(session: session, itemID: clip.id)
        Divider()
        Button(role: .destructive) { session.ensureSelected(clip.id); session.deleteSelection() } label: {
            Label("Eliminar", systemImage: "trash")
        }
    }
}

extension Clip {
    /// Marca en el nombre del clip cuando suena procesado.
    var processingBadge: String {
        var parts: [String] = []
        if isReversed { parts.append(tr("reversa")) }
        switch channelMode {
        case .normal: break
        case .mono: parts.append(tr("mono"))
        case .left: parts.append(tr("solo izq."))
        case .right: parts.append(tr("solo der."))
        case .swap: parts.append("L↔R")
        case .wide: parts.append(tr("estéreo ancho"))
        }
        return parts.isEmpty ? "" : "  · " + parts.joined(separator: " · ")
    }
}
