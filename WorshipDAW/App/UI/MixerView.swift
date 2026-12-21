import SwiftUI
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

/// Cuánto muestra cada canal según la altura disponible del mezclador.
enum MixerDensity: Equatable {
    /// Inserts, EQ, paneo y fader.
    case full
    /// Sin las perillas de EQ (siguen en el inspector).
    case medium
    /// Solo lo esencial: plugins en un menú, fader y M/S/R.
    case compact

    init(stripHeight: CGFloat) {
        if stripHeight >= 540 { self = .full } else if stripHeight >= 360 { self = .medium } else { self = .compact }
    }

    /// Altura mínima del mezclador para que el canal compacto entre completo.
    static let minimumMixerHeight: CGFloat = 270
}

struct MixerView: View {
    @Bindable var session: Session
    let midi: MIDIManager

    /// Zoom del mezclador: más chico = más canales a la vista.
    @AppStorage("mixer.zoom") private var zoom: Double = 1
    @State private var scrollPosition = ScrollPosition(edge: .leading)
    @State private var scrollGeometry = MixerScrollGeometry()
    #if os(macOS)
    @State private var wheel = ArrangementWheelMonitor()
    #endif

    static let stripPitch: CGFloat = 100      // ancho de cada canal (92) + separación (8)
    /// Zona de los canales y desplazamiento (los usa la prueba automática).
    static var lastArea: CGRect = .zero
    static var lastGeometry = MixerScrollGeometry()
    static let barHeight: CGFloat = 22
    static let zoomRange: ClosedRange<Double> = 0.55...1.3

    var body: some View {
        GeometryReader { geo in
            let z = CGFloat(zoom)
            let tracks = session.project.tracks
            // Se arma a tamaño normal y se escala: con zoom chico entran más canales.
            let logicalHeight = max(1, (geo.size.height - Self.barHeight) / z)
            let logicalWidth = CGFloat(tracks.count + 1) * Self.stripPitch + 12
            let density = MixerDensity(stripHeight: logicalHeight - 20)
            let hasSlotRow = tracks.contains { $0.isInstrument || $0.isBus }
            let names = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0.name) })
            VStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(Array(tracks.enumerated()), id: \.element.id) { index, track in
                            ChannelStrip(session: session, track: track, index: index, midi: midi,
                                         density: density, reserveInstrumentRow: hasSlotRow,
                                         sendNames: track.sends.map { names[$0.destinationID] ?? "—" },
                                         receiveCount: track.isBus ? session.project.sources(of: track.id).count : 0)
                                .equatable()
                        }
                        MasterStrip(session: session, midi: midi, density: density)
                    }
                    .padding(10)
                    .frame(width: logicalWidth, height: logicalHeight, alignment: .topLeading)
                    .scaleEffect(z, anchor: .topLeading)
                    .frame(width: logicalWidth * z, height: logicalHeight * z, alignment: .topLeading)
                }
                .scrollIndicators(.never)
                .scrollPosition($scrollPosition)
                .onScrollGeometryChange(for: MixerScrollGeometry.self) { g in
                    MixerScrollGeometry(offset: g.contentOffset.x, content: g.contentSize.width, viewport: g.containerSize.width)
                } action: { _, g in
                    scrollGeometry = g
                    Self.lastGeometry = g
                }
                #if os(macOS)
                .background {
                    FrameReader { rect, window in
                        wheel.area = rect
                        wheel.window = window
                        Self.lastArea = rect
                    }
                }
                #endif
                MixerBottomBar(zoom: $zoom, geometry: scrollGeometry) { x in
                    scrollPosition.scrollTo(x: x)
                }
                .frame(height: Self.barHeight)
            }
        }
        .background(Theme.background)
        #if os(macOS)
        .onAppear { wheel.start { event, _ in handleWheel(event) } }
        .onDisappear { wheel.stop() }
        #endif
    }

    #if os(macOS)
    /// Rueda del mouse sobre el mezclador: corre los canales a los lados; ⌥ o ⌘ + rueda = zoom.
    private func handleWheel(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
        let dy = event.scrollingDeltaY
        if !flags.intersection([.command, .option]).isEmpty, dy != 0 {
            let step = event.hasPreciseScrollingDeltas ? Double(dy) * 0.004 : (dy > 0 ? 0.1 : -0.1)
            zoom = min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, zoom + step))
            return true
        }
        // Rueda vertical (o con ⇧): se convierte en desplazamiento horizontal. El trackpad hacia los lados ya funciona solo.
        guard abs(dy) > abs(event.scrollingDeltaX) else { return false }
        let amount = event.hasPreciseScrollingDeltas ? dy : dy * 24
        let g = scrollGeometry
        let x = min(max(0, g.content - g.viewport), max(0, g.offset - amount))
        scrollPosition.scrollTo(x: x)
        return true
    }
    #endif
}

/// Posición del desplazamiento horizontal del mezclador.
struct MixerScrollGeometry: Equatable {
    var offset: CGFloat = 0
    var content: CGFloat = 0
    var viewport: CGFloat = 0
}

/// Barra de abajo del mezclador: zoom (más o menos canales a la vista) y barra para correr a los lados.
struct MixerBottomBar: View {
    @Binding var zoom: Double
    let geometry: MixerScrollGeometry
    let onScroll: (CGFloat) -> Void

    @State private var dragStart: CGFloat?

    var body: some View {
        HStack(spacing: 8) {
            Button { zoom = max(MixerView.zoomRange.lowerBound, zoom - 0.15) } label: { Image(systemName: "minus.magnifyingglass") }
                .buttonStyle(.plain)
                .help("Alejar el mezclador: más canales a la vista (⌥ + rueda)")
            Button { zoom = min(MixerView.zoomRange.upperBound, zoom + 0.15) } label: { Image(systemName: "plus.magnifyingglass") }
                .buttonStyle(.plain)
                .help("Acercar el mezclador: canales más grandes (⌥ + rueda)")
            Button { zoom = 1 } label: {
                Text("\(Int((zoom * 100).rounded())) %").font(Theme.mono(9)).frame(width: 38)
            }
            .buttonStyle(.plain)
            .help("Tamaño normal")
            scrollBar
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.textSecondary)
        .padding(.horizontal, 10)
        .background(Color.black.opacity(0.25))
    }

    /// Barra para correr el mezclador a los lados (siempre visible, como en REAPER).
    private var scrollBar: some View {
        GeometryReader { g in
            let track = g.size.width
            let g0 = geometry
            let maxOffset = max(0, g0.content - g0.viewport)
            let ratio = g0.content > 0 ? min(1, g0.viewport / g0.content) : 1
            let thumb = max(36, track * ratio)
            let travel = max(1, track - thumb)
            let x = maxOffset > 0 ? travel * min(1, g0.offset / maxOffset) : 0
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.black.opacity(0.55))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.06), lineWidth: 0.5))
                    .frame(height: 10)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        // Clic en la barra: salta una pantalla hacia ese lado.
                        let page = g0.viewport * 0.9
                        onScroll(location.x < x ? max(0, g0.offset - page) : min(maxOffset, g0.offset + page))
                    }
                Capsule()
                    .fill(maxOffset > 0 ? HW.gold.opacity(0.8) : HW.dim.opacity(0.4))
                    .frame(width: thumb, height: 10)
                    .offset(x: x)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { d in
                                if dragStart == nil { dragStart = g0.offset }
                                let delta = d.translation.width / travel * maxOffset
                                onScroll(min(maxOffset, max(0, (dragStart ?? 0) + delta)))
                            }
                            .onEnded { _ in dragStart = nil }
                    )
            }
            .frame(maxHeight: .infinity)
        }
        .help("Arrastra para ver los demás canales")
    }
}

struct IdentifiedUUID: Identifiable {
    let id: UUID
}

struct PluginEditorTarget: Identifiable {
    let trackID: UUID
    let plugin: PluginRef
    var id: UUID { plugin.id }
}

struct ChannelStrip: View, Equatable {
    @Bindable var session: Session
    let track: Track
    let index: Int
    let midi: MIDIManager
    var density: MixerDensity = .full
    var reserveInstrumentRow = false
    /// Nombres de las pistas destino de cada envío (en el orden de `track.sends`).
    var sendNames: [String] = []
    /// Pistas adheridas (si es una pista de envío).
    var receiveCount = 0

    /// Solo se redibuja el canal cuya pista cambió (mover un fader no redibuja todo el mezclador).
    nonisolated static func == (lhs: ChannelStrip, rhs: ChannelStrip) -> Bool {
        lhs.track == rhs.track && lhs.index == rhs.index && lhs.density == rhs.density
            && lhs.reserveInstrumentRow == rhs.reserveInstrumentRow && lhs.sendNames == rhs.sendNames
            && lhs.receiveCount == rhs.receiveCount
    }

    private var isSelected: Bool { session.selectedTrackID == track.id }

    var body: some View {
        VStack(spacing: 8) {
            // Nombre
            VStack(spacing: 4) {
                Rectangle().fill(track.color.color).frame(height: 2)
                    .shadow(color: track.color.color.opacity(0.8), radius: 3)
                HStack(spacing: 3) {
                    Image(systemName: track.symbol).font(.system(size: 8, weight: .bold))
                        .foregroundStyle(track.isVocalOrGuitar ? HW.gold : HW.blue)
                    Text(track.name.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.3)
                        .lineLimit(1)
                        .foregroundStyle(isSelected ? HW.goldHi : HW.text)
                }
            }
            .frame(height: 22)

            // Instrumento (pistas MIDI): primer slot, como el VSTi en REAPER.
            // Pista de envío: las pistas que recibe ("adheridas").
            if track.isInstrument {
                instrumentSlot
            } else if track.isBus {
                receiveSlot
            } else if reserveInstrumentRow {
                Color.clear.frame(height: 22)
            }

            if density == .compact {
                compactInserts
                HStack(spacing: 4) {
                    Text("PAN")
                        .font(.system(size: 8, weight: .heavy))
                        .foregroundStyle(HW.dim)
                    MiniPanKnob(pan: Binding(get: { track.pan },
                                             set: { v in session.updateTrack(track.id, undoable: false) { $0.pan = v } }),
                                size: 20, onBegin: { session.beginGesture() })
                }
                .frame(height: 22)
            } else {
                insertList
                sendList
            }

            if density == .full {
                VStack(spacing: 6) {
                    eqKnob("EQ Agudos", value: \.highGain, tint: Theme.accent2)
                    eqKnob("EQ Medios", value: \.midGain, tint: Theme.accent)
                    eqKnob("EQ Graves", value: \.lowGain, tint: Color(red: 1, green: 0.6, blue: 0.4))
                }
            }

            if density != .compact {
                Knob(value: Binding(get: { track.pan },
                                    set: { v in session.updateTrack(track.id, undoable: false) { $0.pan = (v * 100).rounded() / 100 } }),
                     range: -1...1, defaultValue: 0, label: formatPan(track.pan), tint: Theme.textSecondary,
                     size: 30, format: formatPan, onBegin: { session.beginGesture() })
            }

            // Fader + medidor
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !session.metersRunning)) { _ in
                Fader(db: Binding(get: { track.volumeDB },
                                  set: { v in session.updateTrack(track.id, undoable: false) { $0.volumeDB = v } }),
                      meterLevel: session.audio.meters.read(track.id), tint: track.color.color,
                      onBegin: { session.beginGesture() })
            }
            .frame(minHeight: 56, maxHeight: .infinity)

            Readout(text: formatDB(track.volumeDB) + " dB", size: 9.5, minWidth: 64)
                .frame(height: 16)

            HStack(spacing: 4) {
                StripKey(label: "MUTE", isOn: track.isMuted, tint: Theme.mute) {
                    session.updateTrack(track.id) { $0.isMuted.toggle() }
                }
                StripKey(label: "SOLO", isOn: track.isSolo, tint: Theme.solo) {
                    session.updateTrack(track.id) { $0.isSolo.toggle() }
                }
            }
            // Grabar, escucharse con los plugins y entrada de grabación (línea fija para que los faders no salten).
            HStack(spacing: 4) {
                PillToggle(label: "R", isOn: track.isArmed, tint: Theme.record, size: 22) {
                    session.updateTrack(track.id) { $0.isArmed.toggle() }
                }
                .contextMenu { TrackInputMenu(session: session, track: track) }
                if !track.isInstrument && !track.isBus {
                    MonitorButton(session: session, track: track, size: 22)
                }
                Text(track.isArmed ? (track.isInstrument ? "MIDI" : track.input.shortName) : " ")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(Theme.record)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .frame(height: 20)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .frame(width: 92)
        .frame(maxHeight: .infinity)
        .metalPlate(radius: 4, base: isSelected ? Color(hex: 0x343A42) : HW.plate)
        .overlay(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .strokeBorder(isSelected ? HW.gold.opacity(0.7) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { session.selectedTrackID = track.id }
        .contextMenu { midiLearnMenu }
    }

    private var instrumentSlot: some View {
        Button {
            if let ref = track.instrument { session.openPlugin(ref, trackID: track.id) } else { session.chooseInstrument(for: track.id) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "pianokeys").font(.system(size: 9, weight: .bold))
                Text(track.instrument?.name ?? tr("Elegir instrumento"))
                    .font(.system(size: 9.5, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .insetDisplay(radius: 3)
            .foregroundStyle(HW.goldHi)
        }
        .buttonStyle(.plain)
        .help("Abrir el instrumento (clic derecho para cambiarlo)")
        .contextMenu {
            Button("Cambiar instrumento…") { session.chooseInstrument(for: track.id) }
            if let ref = track.instrument { Button("Abrir interfaz") { session.openPlugin(ref, trackID: track.id) } }
        }
    }

    /// Pista de envío: botón con las pistas adheridas (tildar o destildar).
    private var receiveSlot: some View {
        Menu {
            ReceiveFromMenu(session: session, bus: track)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.triangle.merge").font(.system(size: 9, weight: .bold))
                Text(receiveCount == 0 ? tr("Adherir pistas") : String(format: tr("Recibe %@"), "\(receiveCount)"))
                    .font(.system(size: 9.5, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .insetDisplay(radius: 3)
            .foregroundStyle(HW.blue)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("Pistas que se envían a esta pista (como los envíos de REAPER)")
    }

    /// Envíos de la pista: nivel arrastrable y menú para agregar.
    private var sendList: some View {
        ScrollView(.vertical) {
            VStack(spacing: 3) {
                ForEach(Array(track.sends.enumerated()), id: \.element.id) { i, send in
                    SendRow(session: session, sourceID: track.id, send: send,
                            name: i < sendNames.count ? sendNames[i] : "—", tint: track.color.color)
                }
                Menu {
                    SendTargetsMenu(session: session, track: track)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch").font(.system(size: 8, weight: .bold))
                        Text("Envío").font(.system(size: 9, weight: .bold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 18)
                    .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                    .foregroundStyle(Theme.textTertiary)
                    .contentShape(Rectangle())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .help("Enviar a una pista de envío (reverb, delay…)")
            }
        }
        .scrollIndicators(.never)
        .frame(height: density == .full ? 48 : 46)
    }

    /// Lista de inserts con altura fija (si hay más, se desplaza) para que los faders queden alineados.
    /// Arriba, el botón que apaga toda la cadena; al lado de cada plugin, su propio botón de encendido.
    private var insertList: some View {
        VStack(spacing: 3) {
            HStack(spacing: 4) {
                FXPowerButton(isOn: !track.fxBypassed, size: 15, isEnabled: !track.inserts.isEmpty,
                              help: track.fxBypassed ? tr("Prender todos los efectos de la pista")
                                                     : tr("Apagar todos los efectos de la pista")) {
                    session.toggleTrackFX(track.id)
                }
                Text(track.fxBypassed && !track.inserts.isEmpty ? tr("FX APAGADOS") : "FX")
                    .font(.system(size: 8.5, weight: .heavy))
                    .foregroundStyle(track.fxBypassed && !track.inserts.isEmpty ? Theme.mute : Theme.textTertiary)
                Spacer(minLength: 0)
            }
            .frame(height: 15)
        ScrollView(.vertical) {
            VStack(spacing: 3) {
                ForEach(track.inserts) { ref in
                    HStack(spacing: 3) {
                    FXPowerButton(isOn: !ref.isBypassed, size: 18,
                                  help: ref.isBypassed ? tr("Prender este plugin") : tr("Apagar este plugin")) {
                        session.toggleBypass(ref.id, trackID: track.id)
                    }
                    Button { session.openPlugin(ref, trackID: track.id) } label: {
                        HStack(spacing: 4) {
                            Text(ref.name)
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .insetDisplay(radius: 3, fill: Color(hex: 0x15181C))
                        .foregroundStyle(track.isInsertActive(ref) ? Theme.textPrimary : Theme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Abrir la interfaz del plugin")
                    .contextMenu {
                        Button("Abrir interfaz") { session.openPlugin(ref, trackID: track.id) }
                        Button(ref.isBypassed ? tr("Activar") : tr("Bypass")) { session.toggleBypass(ref.id, trackID: track.id) }
                        Button("Quitar", role: .destructive) { session.removeInsert(ref.id, trackID: track.id) }
                    }
                    }
                }
                Button { session.chooseInsert(for: track.id) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.stroke, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        .foregroundStyle(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Agregar plugin (AU)")
            }
        }
        .scrollIndicators(.never)
        }
        .frame(height: density == .full ? 89 : 66)
    }

    /// Mezclador bajo: los plugins de la pista en un solo botón con menú.
    private var compactInserts: some View {
        HStack(spacing: 3) {
        FXPowerButton(isOn: !track.fxBypassed, size: 20, isEnabled: !track.inserts.isEmpty,
                      help: track.fxBypassed ? tr("Prender todos los efectos de la pista")
                                             : tr("Apagar todos los efectos de la pista")) {
            session.toggleTrackFX(track.id)
        }
        Menu {
            PluginMenuItems(session: session, track: track)
            Menu("Envíos (\(track.sends.count))") { SendTargetsMenu(session: session, track: track) }
        } label: {
            HStack(spacing: 4) {
                HWLED(on: track.inserts.contains { track.isInsertActive($0) }, color: HW.green, size: 5)
                Text(track.inserts.isEmpty ? "FX +" : "FX \(track.inserts.count)")
                    .font(.system(size: 9.5, weight: .bold))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 22)
            .insetDisplay(radius: 3, fill: Color(hex: 0x15181C))
            .foregroundStyle(Theme.textPrimary)
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        }
        .help("Plugins de la pista")
    }

    /// "Aprender MIDI" (Learn en REAPER): el próximo control que muevas queda asignado.
    @ViewBuilder private var midiLearnMenu: some View {
        let targets = [MIDITarget.trackVolume(index), .trackPan(index), .trackMute(index), .trackSolo(index), .trackArm(index)]
        Section("Aprender MIDI") {
            ForEach(targets, id: \.self) { target in
                Button {
                    midi.learning = target
                } label: {
                    if let m = midi.mapping(for: target) {
                        Text("\(target.displayName) — \(m.sourceLabel)")
                    } else {
                        Text(target.displayName)
                    }
                }
            }
        }
        Section {
            Button("Quitar asignaciones MIDI de esta pista") {
                for t in targets { midi.clearMapping(for: t) }
            }
        }
    }

    private func eqKnob(_ label: String, value: WritableKeyPath<ChannelEQ, Double>, tint: Color) -> some View {
        Knob(value: Binding(get: { track.eq[keyPath: value] },
                            set: { v in session.updateTrack(track.id, undoable: false) { $0.eq[keyPath: value] = (v * 10).rounded() / 10 } }),
             range: -12...12, defaultValue: 0, label: label, tint: tint, size: 30,
             format: { String(format: "%+.1f dB", $0) }, onBegin: { session.beginGesture() })
    }
}

/// Entradas de menú para abrir, agregar, desactivar o quitar los plugins de una pista.
struct PluginMenuItems: View {
    let session: Session
    let track: Track

    var body: some View {
        if track.isInstrument {
            Section("Instrumento") {
                if let ref = track.instrument {
                    Button { session.openPlugin(ref, trackID: track.id) } label: { Label(ref.name, systemImage: "pianokeys") }
                }
                Button("Cambiar instrumento…") { session.chooseInstrument(for: track.id) }
            }
        }
        if !track.inserts.isEmpty {
            Section("Prender / apagar") {
                Toggle(tr("Todos los efectos"), isOn: Binding(get: { !track.fxBypassed },
                                                            set: { _ in session.toggleTrackFX(track.id) }))
                ForEach(track.inserts) { ref in
                    Toggle(ref.name, isOn: Binding(get: { !ref.isBypassed },
                                                   set: { _ in session.toggleBypass(ref.id, trackID: track.id) }))
                }
            }
        }
        Section("Efectos") {
            ForEach(track.inserts) { ref in
                Menu(ref.isBypassed ? "\(ref.name) (bypass)" : ref.name) {
                    Button("Abrir interfaz") { session.openPlugin(ref, trackID: track.id) }
                    Button(ref.isBypassed ? tr("Activar") : tr("Bypass")) { session.toggleBypass(ref.id, trackID: track.id) }
                    Button("Quitar", role: .destructive) { session.removeInsert(ref.id, trackID: track.id) }
                }
            }
            Button { session.chooseInsert(for: track.id) } label: { Label("Agregar plugin…", systemImage: "plus") }
        }
    }
}

struct MasterStrip: View {
    @Bindable var session: Session
    var midi: MIDIManager?
    var density: MixerDensity = .full

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 8) {
                VStack(spacing: 4) {
                    Rectangle().fill(Theme.accentGradient).frame(height: 2)
                    Text("MASTER")
                        .font(.system(size: 10.5, weight: .heavy))
                        .tracking(0.6)
                        .foregroundStyle(HW.goldHi)
                }
                .frame(height: 22)
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !session.metersRunning)) { _ in
                    Fader(db: Binding(get: { session.project.masterVolumeDB },
                                      set: { v in session.edit(undoable: false) { $0.masterVolumeDB = v } }),
                          meterLevel: session.audio.meters.read(MeterBank.masterID), tint: Theme.accent,
                          onBegin: { session.beginGesture() })
                }
                .frame(minHeight: 56, maxHeight: .infinity)
                Readout(text: formatDB(session.project.masterVolumeDB) + " dB", color: HW.goldHi, size: 9.5, minWidth: 64)
                    .frame(height: 16)
                if session.isRecording {
                    TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
                        VStack(spacing: 2) {
                            Text("ENTRADA").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.textTertiary)
                            MiniMeter(level: session.audio.meters.read(MeterBank.inputID))
                        }
                    }
                }
            }
            .padding(8)
            .frame(width: 92)
            .frame(maxHeight: .infinity)
            .metalPlate(radius: 4, base: Color(hex: 0x30353C))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(HW.gold.opacity(0.45), lineWidth: 1))
            .contextMenu {
                if let midi {
                    Button("Aprender MIDI: volumen master") { midi.learning = .masterVolume }
                }
            }

            // Rack del master: medidor de salida y los plugins del master como módulos.
            VStack(spacing: 8) {
                MasterLevelModule(session: session)
                RackModule(title: "Master FX",
                           led: !session.project.masterFXBypassed && session.project.masterInserts.contains { !$0.isBypassed }) {
                    masterInserts
                }
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(width: 236)
        }
    }
}

/// Medidor de salida del master: barra de segmentos, pico retenido y nivel en dB (datos reales del medidor).
struct MasterLevelModule: View {
    let session: Session
    @State private var hold = PeakHold()

    var body: some View {
        RackModule(title: "Salida master", led: session.isPlaying, screws: true) {
            TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !session.metersRunning)) { context in
                let level = session.audio.meters.read(MeterBank.masterID)
                let peak = hold.update(Decibels.fromLinear(level), at: context.date)
                let db = Decibels.fromLinear(level)
                VStack(alignment: .leading, spacing: 5) {
                    SegmentBar(level: Fader.position(for: db), segmentWidth: 4)
                        .frame(height: 9)
                    HStack(spacing: 0) {
                        ForEach(["-48", "-24", "-12", "-6", "0"], id: \.self) { mark in
                            Text(mark).font(.system(size: 7, weight: .semibold, design: .monospaced)).foregroundStyle(HW.faint)
                            if mark != "0" { Spacer(minLength: 0) }
                        }
                    }
                    HStack(spacing: 6) {
                        labelled("NIVEL", formatDB(db), color: HW.green)
                        labelled("PICO", formatDB(peak), color: peak > -0.3 ? HW.red : HW.amber)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 4)
            }
        }
        .help("Nivel de salida del master. El pico queda retenido 3 segundos; en rojo si llega a 0 dB.")
    }

    private func labelled(_ title: String, _ value: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Text(tr(title)).font(.system(size: 8, weight: .bold)).foregroundStyle(HW.dim)
            Readout(text: value + " dB", color: color, size: 9.5, minWidth: 62)
        }
    }
}

/// Retiene el pico de un medidor unos segundos.
@MainActor
final class PeakHold {
    private var peak = Decibels.silence
    private var since = Date.distantPast

    func update(_ db: Double, at date: Date) -> Double {
        if db >= peak || date.timeIntervalSince(since) > 3 {
            peak = db
            since = date
        }
        return peak
    }
}

extension MasterStrip {
    /// Plugins del master (limitador, EQ general…): en orden, de la mezcla al fader master.
    @ViewBuilder var masterInserts: some View {
        let inserts = session.project.masterInserts
        let masterOff = session.project.masterFXBypassed
        HStack(spacing: 4) {
            FXPowerButton(isOn: !masterOff, size: 15, isEnabled: !inserts.isEmpty,
                          help: masterOff ? tr("Prender todos los plugins del master") : tr("Apagar todos los plugins del master")) {
                session.toggleTrackFX(Session.masterID)
            }
            Text(masterOff && !inserts.isEmpty ? tr("FX APAGADOS") : tr("Todos"))
                .font(.system(size: 8.5, weight: .heavy))
                .foregroundStyle(masterOff && !inserts.isEmpty ? Theme.mute : Theme.textTertiary)
            Spacer(minLength: 0)
        }
        ScrollView(.vertical) {
            VStack(spacing: 3) {
                ForEach(inserts) { ref in
                    HStack(spacing: 3) {
                    FXPowerButton(isOn: !ref.isBypassed, size: 18,
                                  help: ref.isBypassed ? tr("Prender este plugin") : tr("Apagar este plugin")) {
                        session.toggleBypass(ref.id, trackID: Session.masterID)
                    }
                    Button { session.openPlugin(ref, trackID: Session.masterID) } label: {
                        HStack(spacing: 4) {
                            Text(ref.name)
                                .font(.system(size: 9.5, weight: .semibold))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 6)
                        .frame(height: 20)
                        .insetDisplay(radius: 3, fill: Color(hex: 0x15181C))
                        .foregroundStyle(ref.isBypassed || masterOff ? Theme.textTertiary : Theme.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Abrir interfaz") { session.openPlugin(ref, trackID: Session.masterID) }
                        Button(ref.isBypassed ? tr("Activar") : tr("Bypass")) { session.toggleBypass(ref.id, trackID: Session.masterID) }
                        Button("Quitar", role: .destructive) { session.removeInsert(ref.id, trackID: Session.masterID) }
                    }
                    }
                }
                Button { session.chooseMasterInsert() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .frame(height: 20)
                        .background(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.accent.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        .foregroundStyle(Theme.accent)
                }
                .buttonStyle(.plain)
                .help("Agregar plugin al master (limitador, EQ, reverb general…)")
            }
        }
        .scrollIndicators(.never)
        .frame(minHeight: 46, maxHeight: .infinity)
    }
}

/// Auriculares: escucharte con los plugins de la pista (amplificador de guitarra, rack de voz…) mientras tocas o cantas.
/// Un clic arma la pista y enciende el monitoreo; clic derecho para elegir el modo.
struct MonitorButton: View {
    let session: Session
    let track: Track
    var size: CGFloat = 22

    private var isOn: Bool { track.isArmed && track.monitor != .off }

    var body: some View {
        Button { session.toggleMonitoring(track.id) } label: {
            Image(systemName: "headphones")
                .font(.system(size: size * 0.5, weight: .bold))
                .frame(width: size, height: size * 0.86)
                .foregroundStyle(isOn ? Color.black.opacity(0.85) : HW.text.opacity(0.85))
                .background(MetalKeyFace(isOn: isOn, tint: Theme.accent2))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .help(isOn
              ? String(format: tr("Te estás escuchando con los plugins de la pista (%@, %@). Usa auriculares para que no acople."), "\(track.monitor.displayName)", "\(track.input.displayName)")
              : tr("Escucharte con los plugins de esta pista mientras tocas o cantas (arma la pista)"))
        .contextMenu {
            Section("Escuchar la entrada") {
                ForEach(MonitorMode.allCases, id: \.self) { mode in
                    Button {
                        session.updateTrack(track.id) { t in
                            t.monitor = mode
                            if mode != .off { t.isArmed = true }
                        }
                    } label: {
                        if track.monitor == mode { Label(mode.displayName, systemImage: "checkmark") } else { Text(mode.displayName) }
                    }
                }
            }
            Menu("Entrada") { TrackInputMenu(session: session, track: track) }
        }
    }
}

/// Un envío en el canal del mezclador: nombre del destino y nivel (arrastrar; doble clic = 0 dB).
struct SendRow: View {
    let session: Session
    let sourceID: UUID
    let send: TrackSend
    let name: String
    let tint: Color
    @State private var dragStart: Double?

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: send.isPreFader ? "arrow.turn.down.right" : "arrow.right")
                .font(.system(size: 7, weight: .heavy))
                .foregroundStyle(Theme.textTertiary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) {
                    Text(name).font(.system(size: 8.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    Text(formatDB(send.volumeDB)).font(Theme.mono(7.5)).foregroundStyle(Theme.textTertiary)
                }
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.black.opacity(0.45))
                        Capsule().fill(tint).frame(width: geo.size.width * Fader.position(for: send.volumeDB))
                    }
                }
                .frame(height: 3)
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 24)
        .insetDisplay(radius: 3, fill: Color(hex: 0x15181C))
        .foregroundStyle(Theme.textPrimary)
        .opacity(send.isMuted ? 0.45 : 1)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { g in
                    if dragStart == nil {
                        dragStart = Fader.position(for: send.volumeDB)
                        session.beginGesture()
                    }
                    let position = (dragStart ?? 0) + Double(g.translation.width) / 70
                    session.updateSend(send.id, undoable: false) { $0.volumeDB = (Fader.db(for: position) * 10).rounded() / 10 }
                }
                .onEnded { _ in dragStart = nil }
        )
        .onTapGesture(count: 2) { session.updateSend(send.id) { $0.volumeDB = 0 } }
        .help("Envío a \(name): \(formatDB(send.volumeDB)) dB · \(send.isPreFader ? "antes" : "después") del fader. Arrastra para el nivel; doble clic = 0 dB.")
        .contextMenu { SendOptions(session: session, sourceID: sourceID, send: send) }
    }
}

/// Opciones de un envío: antes/después del fader, silenciar, quitar.
struct SendOptions: View {
    let session: Session
    let sourceID: UUID
    let send: TrackSend

    var body: some View {
        Button(send.isPreFader ? "Después del fader" : "Antes del fader (no sigue al volumen de la pista)") {
            session.updateSend(send.id) { $0.isPreFader.toggle() }
        }
        Button(send.isMuted ? tr("Activar envío") : tr("Silenciar envío")) { session.updateSend(send.id) { $0.isMuted.toggle() } }
        Button("Nivel 0 dB") { session.updateSend(send.id) { $0.volumeDB = 0 } }
        Divider()
        Button("Ir a la pista de envío") { session.selectedTrackID = send.destinationID }
        Button("Quitar envío", role: .destructive) { session.toggleSend(from: sourceID, to: send.destinationID) }
    }
}

/// Menú "Enviar a…": pistas de envío primero, después las demás; tildar = enviar.
struct SendTargetsMenu: View {
    let session: Session
    let track: Track

    var body: some View {
        let project = session.project
        let buses = project.tracks.filter { $0.id != track.id && $0.isBus }
        let others = project.tracks.filter { $0.id != track.id && !$0.isBus }
        Section("Enviar a") {
            if buses.isEmpty {
                Text("Todavía no hay pistas de envío")
            }
            ForEach(buses) { destination in row(destination) }
            if !others.isEmpty {
                Menu("Otras pistas") {
                    ForEach(others) { destination in row(destination) }
                }
            }
        }
        Button { session.createSendTrack(from: track.id) } label: {
            Label("Nueva pista de envío…", systemImage: "plus")
        }
    }

    @ViewBuilder private func row(_ destination: Track) -> some View {
        let has = track.sends.contains { $0.destinationID == destination.id }
        Button { session.toggleSend(from: track.id, to: destination.id) } label: {
            if has { Label(destination.name, systemImage: "checkmark") } else { Text(destination.name) }
        }
        .disabled(!has && !session.project.canAddSend(from: track.id, to: destination.id))
    }
}

/// Menú "Recibe de": tildar las pistas que se adhieren a esta pista de envío.
struct ReceiveFromMenu: View {
    let session: Session
    let bus: Track

    var body: some View {
        let project = session.project
        Section("Pistas adheridas a \(bus.name)") {
            ForEach(project.tracks.filter { $0.id != bus.id }) { source in
                let has = source.sends.contains { $0.destinationID == bus.id }
                Button { session.toggleSend(from: source.id, to: bus.id) } label: {
                    if has { Label(source.name, systemImage: "checkmark") } else { Text(source.name) }
                }
                .disabled(!has && !project.canAddSend(from: source.id, to: bus.id))
            }
        }
        Button("Adherir todas") { session.adhereAllTracks(to: bus.id) }
    }
}

// MARK: - Navegador de plugins

struct PluginBrowser: View {
    enum Kind { case effects, instruments }
    var kind: Kind = .effects
    var onPick: (AvailablePlugin) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var plugins: [AvailablePlugin] = []
    @State private var query = ""
    @State private var loaded = false

    private var filtered: [AvailablePlugin] {
        guard !query.isEmpty else { return plugins }
        return plugins.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.manufacturerName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                let worship = filtered.filter(\.isWorshipSounds)
                if !worship.isEmpty {
                    Section("Worship Sounds") {
                        ForEach(worship) { row($0) }
                    }
                }
                let others = filtered.filter { !$0.isWorshipSounds }
                Section(kind == .instruments ? tr("Instrumentos (AU y VST3)") : tr("Efectos (AU y VST3)")) {
                    ForEach(others) { row($0) }
                    if !loaded {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Buscando plugins…").foregroundStyle(.secondary)
                        }
                    }
                    #if os(macOS)
                    if VST3Catalog.shared.isScanning {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Buscando plugins VST3… (la primera vez tarda un poco)").foregroundStyle(.secondary)
                        }
                    }
                    #endif
                    if loaded && others.isEmpty {
                        Text(kind == .instruments ? tr("No se encontraron instrumentos.") : tr("No se encontraron plugins de efecto."))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .searchable(text: $query, prompt: kind == .instruments ? "Buscar instrumento" : "Buscar plugin")
            .navigationTitle(kind == .instruments ? tr("Elegir instrumento") : tr("Agregar plugin"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .macSheetFrame(width: 420, height: 480)
        .task {
            // Lo ya escaneado aparece al instante; la lista se actualiza en segundo plano.
            let instruments = kind == .instruments
            if let cached = PluginCatalog.cached(instruments: instruments) {
                plugins = cached
                loaded = true
            }
            plugins = await PluginCatalog.load(instruments: instruments)
            loaded = true
        }
        #if os(macOS)
        // Al terminar de escanear los VST3, la lista se completa sola.
        .onChange(of: VST3Catalog.shared.isScanning) { _, scanning in
            guard !scanning else { return }
            Task { plugins = await PluginCatalog.load(instruments: kind == .instruments) }
        }
        #endif
    }

    private func row(_ plugin: AvailablePlugin) -> some View {
        Button { onPick(plugin) } label: {
            HStack(spacing: 10) {
                Image(systemName: plugin.isWorshipSounds ? "sparkles" : "puzzlepiece.extension")
                    .foregroundStyle(plugin.isWorshipSounds ? Theme.accent : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(plugin.name).font(.body.weight(.semibold))
                    Text(plugin.manufacturerName).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(plugin.format.rawValue)
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(plugin.format == .vst3 ? Theme.accent2.opacity(0.2) : Color.white.opacity(0.08)))
                    .foregroundStyle(plugin.format == .vst3 ? Theme.accent2 : .secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Editor de plugin en hoja (iPhone/iPad). En Mac cada plugin abre su ventana: ver PluginWindow.swift.

#if os(iOS)
struct PluginEditorView: View {
    let session: Session
    let target: PluginEditorTarget
    @Environment(\.dismiss) private var dismiss
    @State private var controller: PlatformViewController?
    @State private var loading = true

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(target.plugin.name).font(Theme.display(15, weight: .bold))
                    Text(target.plugin.manufacturerName).font(.caption).foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button("Listo") { dismiss() }
                    .buttonStyle(.borderedProminent)
            }
            .padding(12)
            .background(Theme.panel)
            Group {
                if let controller {
                    PluginViewHost(controller: controller)
                } else if loading {
                    ProgressView("Cargando interfaz…")
                } else {
                    ContentUnavailableView("Sin interfaz", systemImage: "slider.horizontal.3",
                                           description: Text("Este plugin no ofrece una interfaz gráfica o aún no terminó de cargar."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .macSheetFrame(width: 520, height: 380)
        .background(Theme.background)
        .task {
            // El plugin puede tardar en instanciarse: reintentar unos segundos.
            for _ in 0..<20 {
                if let unit = session.audio.pluginUnit(trackID: target.trackID, pluginID: target.plugin.id) {
                    controller = await PluginCatalog.requestViewController(for: unit)
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            loading = false
        }
    }
}

struct PluginViewHost: UIViewControllerRepresentable {
    let controller: UIViewController
    func makeUIViewController(context: Context) -> UIViewController { controller }
    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {}
}
#endif

/// Tecla de texto del canal (MUTE / SOLO).
struct StripKey: View {
    let label: String
    let isOn: Bool
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(tr(label))
                .font(.system(size: 8.5, weight: .heavy))
                .tracking(0.3)
                .frame(maxWidth: .infinity)
                .frame(height: 19)
                .foregroundStyle(isOn ? Color.black.opacity(0.85) : HW.text.opacity(0.9))
                .background(MetalKeyFace(isOn: isOn, tint: tint))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}
