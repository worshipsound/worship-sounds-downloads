import SwiftUI
import WorshipDAWCore

/// Panel lateral: pista seleccionada, canción y estructura.
struct InspectorView: View {
    @Bindable var session: Session
    @State private var tab: Tab = .track

    enum Tab: String, CaseIterable {
        case track = "Pista"
        case song = "Canción"
        case structure = "Estructura"
    }

    var body: some View {
        VStack(spacing: 0) {
            HWTabStrip(titles: Tab.allCases.map(\.rawValue),
                       selection: Binding(get: { Tab.allCases.firstIndex(of: tab) ?? 0 },
                                          set: { tab = Tab.allCases[$0] }))
            ScrollView {
                Group {
                    switch tab {
                    case .track: TrackInspector(session: session)
                    case .song: SongSettingsForm(session: session)
                    case .structure: StructureEditor(session: session)
                    }
                }
                .padding(10)
            }
        }
        .background(HW.bg)
        .overlay(alignment: .leading) { Rectangle().fill(Color.black).frame(width: 1) }
    }
}

struct TrackInspector: View {
    @Bindable var session: Session

    var body: some View {
        if let id = session.selectedTrackID, let track = session.project.tracks.first(where: { $0.id == id }) {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Nombre", text: Binding(
                    get: { track.name },
                    set: { name in session.updateTrack(id) { $0.name = name } }))
                    .textFieldStyle(.roundedBorder)
                    .font(Theme.display(14, weight: .semibold))

                ModuleBox {
                    label("Color")
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                        ForEach(TrackColor.allCases, id: \.self) { color in
                            Circle()
                                .fill(color.color)
                                .frame(width: 26, height: 26)
                                .overlay(Circle().strokeBorder(Color.white, lineWidth: track.color == color ? 2 : 0))
                                .shadow(color: track.color == color ? color.color.opacity(0.8) : .clear, radius: 5)
                                .onTapGesture { session.updateTrack(id) { $0.color = color } }
                        }
                    }
                }

                ModuleBox {
                    label("Tipo")
                    Picker("Tipo", selection: Binding(get: { track.role }, set: { r in
                        session.updateTrack(id) { t in
                            t.role = r
                            if r == .instrument && t.instrument == nil { t.instrument = PluginCatalog.defaultInstrument }
                        }
                        session.refreshLiveMIDI()
                    })) {
                        ForEach(TrackRole.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }

                if track.isBus {
                    ModuleBox {
                        label("Pistas adheridas (recibe de)")
                        Text("Tilda las pistas que pasan por los efectos de esta pista de envío.")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                        ForEach(session.project.tracks.filter { $0.id != id }) { source in
                            let send = source.sends.first { $0.destinationID == id }
                            let can = send != nil || session.project.canAddSend(from: source.id, to: id)
                            VStack(alignment: .leading, spacing: 4) {
                                Toggle(isOn: Binding(get: { send != nil },
                                                     set: { _ in session.toggleSend(from: source.id, to: id) })) {
                                    HStack(spacing: 6) {
                                        Circle().fill(source.color.color).frame(width: 7, height: 7)
                                        Text(source.name).lineLimit(1)
                                    }
                                }
                                #if os(macOS)
                                .toggleStyle(.checkbox)
                                #endif
                                .disabled(!can)
                                if let send {
                                    sendLevel(send, tint: source.color.color)
                                        .padding(.leading, 20)
                                }
                            }
                        }
                        .font(.system(size: 12))
                        Button("Adherir todas") { session.adhereAllTracks(to: id) }
                            .buttonStyle(.bordered)
                            .font(.system(size: 12))
                    }
                }

                ModuleBox {
                    label(String(format: tr("Envíos · %@"), "\(track.sends.count)"))
                    ForEach(track.sends) { send in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.textTertiary)
                                Text(session.trackName(send.destinationID)).lineLimit(1)
                                Spacer()
                                Menu {
                                    SendOptions(session: session, sourceID: id, send: send)
                                } label: { Image(systemName: "ellipsis.circle") }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
                                .fixedSize()
                            }
                            sendLevel(send, tint: track.color.color)
                            Picker("", selection: Binding(get: { send.isPreFader },
                                                          set: { pre in session.updateSend(send.id) { $0.isPreFader = pre } })) {
                                Text("Después del fader").tag(false)
                                Text("Antes del fader").tag(true)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .controlSize(.small)
                        }
                        .font(.system(size: 12))
                        .padding(8)
                        .insetDisplay(radius: 4, fill: Color(hex: 0x15181C))
                        .opacity(send.isMuted ? 0.5 : 1)
                    }
                    Menu {
                        SendTargetsMenu(session: session, track: track)
                    } label: {
                        Label("Agregar envío", systemImage: "plus")
                    }
                    .fixedSize()
                    .font(.system(size: 12))
                }

                if track.isInstrument {
                    ModuleBox {
                        label("Instrumento")
                        HStack(spacing: 8) {
                            Button {
                                if let ref = track.instrument { session.openPlugin(ref, trackID: id) }
                                else { session.chooseInstrument(for: id) }
                            } label: {
                                Label(track.instrument?.name ?? tr("Elegir instrumento"), systemImage: "pianokeys")
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered)
                            Button("Cambiar…") { session.chooseInstrument(for: id) }
                                .buttonStyle(.bordered)
                        }
                        .font(.system(size: 12))
                        Text("Se toca con tu controlador MIDI cuando la pista está seleccionada o armada.")
                            .font(.system(size: 10))
                            .foregroundStyle(Theme.textTertiary)
                    }
                }

                ModuleBox {
                    HStack(spacing: 8) {
                        label("Plugins · \(track.inserts.count)")
                        Spacer(minLength: 0)
                        if !track.inserts.isEmpty {
                            Text(track.fxBypassed ? tr("Todos apagados") : tr("Todos"))
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(track.fxBypassed ? Theme.mute : Theme.textTertiary)
                            FXPowerButton(isOn: !track.fxBypassed, size: 20,
                                          help: track.fxBypassed ? tr("Prender todos los efectos de la pista")
                                                                 : tr("Apagar todos los efectos de la pista")) {
                                session.toggleTrackFX(id)
                            }
                        }
                    }
                    ForEach(track.inserts) { ref in
                        HStack(spacing: 8) {
                            FXPowerButton(isOn: !ref.isBypassed, size: 20,
                                          help: ref.isBypassed ? tr("Prender este plugin") : tr("Apagar este plugin")) {
                                session.toggleBypass(ref.id, trackID: id)
                            }
                            Button { session.openPlugin(ref, trackID: id) } label: {
                                Text(ref.name)
                                    .lineLimit(1)
                                    .foregroundStyle(track.isInsertActive(ref) ? Theme.textPrimary : Theme.textTertiary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Abrir la interfaz del plugin")
                            Button { session.removeInsert(ref.id, trackID: id) } label: { Image(systemName: "xmark") }
                                .buttonStyle(.plain)
                                .foregroundStyle(Theme.textTertiary)
                                .help("Quitar")
                        }
                        .font(.system(size: 12))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .insetDisplay(radius: 4, fill: Color(hex: 0x15181C))
                    }
                    Button { session.chooseInsert(for: id) } label: {
                        Label("Agregar plugin", systemImage: "plus")
                    }
                    .buttonStyle(.bordered)
                    .font(.system(size: 12))
                }

                ModuleBox {
                    label("Grabación")
                    HStack {
                        Toggle("Armada", isOn: Binding(get: { track.isArmed }, set: { on in session.updateTrack(id) { $0.isArmed = on } }))
                            .toggleStyle(.button)
                            .tint(Theme.record)
                        Spacer()
                        Menu(track.input.displayName) { TrackInputMenu(session: session, track: track) }
                            .fixedSize()
                    }
                    Picker("Monitoreo", selection: Binding(get: { track.monitor }, set: { m in session.updateTrack(id) { $0.monitor = m } })) {
                        ForEach(MonitorMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .font(.system(size: 12))
                }

                ModuleBox {
                    HStack {
                        label("EQ de canal")
                        Spacer()
                        Toggle("", isOn: Binding(get: { track.eq.isEnabled }, set: { on in session.updateTrack(id) { $0.eq.isEnabled = on } }))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                    }
                    HStack(spacing: 18) {
                        eqKnob(track, "EQ Graves", \.lowGain)
                        eqKnob(track, "EQ Medios", \.midGain)
                        eqKnob(track, "EQ Agudos", \.highGain)
                    }
                    .frame(maxWidth: .infinity)
                }

                ModuleBox {
                    label(String(format: tr("Volumen · %@ dB   Paneo · %@"), formatDB(track.volumeDB), formatPan(track.pan)))
                    Slider(value: Binding(get: { Fader.position(for: track.volumeDB) },
                                          set: { p in session.updateTrack(id, undoable: false) { $0.volumeDB = (Fader.db(for: p) * 10).rounded() / 10 } }),
                           in: 0...1, onEditingChanged: { if $0 { session.beginGesture() } })
                        .tint(HW.gold)
                    Slider(value: Binding(get: { track.pan },
                                          set: { p in session.updateTrack(id, undoable: false) { $0.pan = (p * 100).rounded() / 100 } }),
                           in: -1...1, onEditingChanged: { if $0 { session.beginGesture() } })
                        .tint(Theme.textSecondary)
                }

                ModuleBox {
                    label("Clips · \(track.clips.count)")
                    ForEach(track.clips) { clip in
                        HStack {
                            Text(clip.name).lineLimit(1)
                            Spacer()
                            Text(session.project.timeline.barBeatString(at: clip.start))
                                .font(Theme.mono(10))
                                .foregroundStyle(Theme.textTertiary)
                        }
                        .font(.system(size: 12))
                        .padding(8)
                        .insetDisplay(radius: 4, fill: session.selectedClipID == clip.id ? track.regionTint.opacity(0.5) : Color(hex: 0x15181C))
                        .onTapGesture {
                            session.selectedClipID = clip.id
                            session.seek(to: clip.start)
                        }
                    }
                }

                Button(role: .destructive) { session.removeTrack(id) } label: {
                    Label("Eliminar pista", systemImage: "trash")
                }
                .buttonStyle(.bordered)
            }
        } else {
            ContentUnavailableView("Ninguna pista", systemImage: "waveform", description: Text("Selecciona una pista para ver sus ajustes."))
        }
    }

    /// Nivel de un envío (deslizador con dB).
    private func sendLevel(_ send: TrackSend, tint: Color) -> some View {
        HStack(spacing: 8) {
            Slider(value: Binding(get: { Fader.position(for: send.volumeDB) },
                                  set: { p in session.updateSend(send.id, undoable: false) { $0.volumeDB = (Fader.db(for: p) * 10).rounded() / 10 } }),
                   in: 0...1, onEditingChanged: { if $0 { session.beginGesture() } })
                .tint(tint)
                .controlSize(.small)
            Text("\(formatDB(send.volumeDB)) dB")
                .font(Theme.mono(10))
                .foregroundStyle(Theme.textTertiary)
                .frame(width: 52, alignment: .trailing)
        }
    }

    private func label(_ text: String) -> some View {
        Text(tr(text).uppercased())
            .font(.system(size: 10, weight: .bold))
            .tracking(0.6)
            .foregroundStyle(HW.gold.opacity(0.85))
    }

    private func eqKnob(_ track: Track, _ title: String, _ kp: WritableKeyPath<ChannelEQ, Double>) -> some View {
        Knob(value: Binding(get: { track.eq[keyPath: kp] },
                            set: { v in session.updateTrack(track.id, undoable: false) { $0.eq[keyPath: kp] = (v * 10).rounded() / 10 } }),
             range: -12...12, defaultValue: 0, label: title, tint: track.color.color, size: 40,
             format: { String(format: "%+.1f dB", $0) }, onBegin: { session.beginGesture() })
    }
}

/// Edición de la estructura de la canción (secciones).
struct StructureEditor: View {
    @Bindable var session: Session
    @State private var newBars = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Agregar sección")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Theme.textTertiary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 82), spacing: 6)], spacing: 6) {
                ForEach(SectionKind.allCases, id: \.self) { kind in
                    Button { session.addSection(kind, bars: newBars) } label: {
                        Text(kind.displayName)
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 8).fill(kind.color.opacity(0.18)))
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(kind.color.opacity(0.5)))
                            .foregroundStyle(kind.color)
                    }
                    .buttonStyle(.plain)
                }
            }
            Stepper("Largo: \(newBars) compases", value: $newBars, in: 1...32)
                .font(.system(size: 12))

            Divider()

            ForEach(session.project.sections) { section in
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 3).fill(section.kind.color).frame(width: 4, height: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(section.name).font(.system(size: 12, weight: .semibold))
                        Text("\(session.project.timeline.barBeatString(at: section.start)) · \(Int((section.length / session.project.timeline.secondsPerBar).rounded())) compases")
                            .font(Theme.mono(9))
                            .foregroundStyle(Theme.textTertiary)
                    }
                    Spacer()
                    Button { session.loopSection(section.id) } label: { Image(systemName: "repeat") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.loop)
                    Button { session.edit { $0.removeSection(section.id) } } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                        .foregroundStyle(Theme.textTertiary)
                }
                .contentShape(Rectangle())
                .onTapGesture { session.seek(to: section.start) }
            }
        }
    }
}

/// Modo en vivo: pads grandes de secciones para navegar la canción (ideal en iPhone sobre el atril).
struct LivePadsView: View {
    @Bindable var session: Session

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.project.sections.isEmpty {
                    ContentUnavailableView("Sin estructura", systemImage: "rectangle.split.3x1",
                                           description: Text("Agrega secciones (Intro, Verso, Coro…) desde Estructura."))
                        .padding(.top, 40)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                    ForEach(session.project.sections) { section in
                        pad(section)
                    }
                }
                HStack(spacing: 10) {
                    Toggle(isOn: Binding(get: { session.project.loop.isEnabled },
                                         set: { on in session.edit { $0.loop.isEnabled = on } })) {
                        Label("Repetir sección", systemImage: "repeat")
                    }
                    .toggleStyle(.button)
                    .tint(Theme.loop)
                    Toggle(isOn: Binding(get: { session.project.isClickEnabled },
                                         set: { on in session.edit { $0.isClickEnabled = on } })) {
                        Label("Click", systemImage: "metronome")
                    }
                    .toggleStyle(.button)
                    .tint(Theme.solo)
                }
                .font(.system(size: 13, weight: .semibold))
            }
            .padding(14)
        }
        .background(Theme.background)
    }

    private func pad(_ section: SongSection) -> some View {
        let isCurrent = session.project.section(at: session.playhead)?.id == section.id
        let isLooping = session.project.loop.isEnabled
            && abs(session.project.loop.start - section.start) < 0.01
            && abs(session.project.loop.end - section.end) < 0.01
        let progress = isCurrent ? (session.playhead - section.start) / max(0.01, section.length) : 0
        return Button {
            session.seek(to: section.start)
            if !session.isPlaying { session.play() }
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(section.kind.shortName)
                        .font(.system(size: 11, weight: .heavy, design: .rounded))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(section.kind.color.opacity(0.3)))
                    Spacer()
                    if isLooping { Image(systemName: "repeat").font(.system(size: 11, weight: .bold)) }
                }
                Spacer(minLength: 0)
                Text(section.name)
                    .font(Theme.display(18, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                GeometryReader { geo in
                    Capsule().fill(Color.white.opacity(0.1))
                        .overlay(alignment: .leading) {
                            Capsule().fill(section.kind.color).frame(width: geo.size.width * min(1, max(0, progress)))
                        }
                }
                .frame(height: 4)
            }
            .padding(12)
            .frame(height: 104)
            .foregroundStyle(isCurrent ? Color.white : section.kind.color)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(section.kind.color.opacity(isCurrent ? 0.45 : 0.14))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(section.kind.color.opacity(isCurrent ? 1 : 0.35), lineWidth: isCurrent ? 2 : 1)
            )
            .shadow(color: isCurrent ? section.kind.color.opacity(0.5) : .clear, radius: 12)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { session.loopSection(section.id) } label: { Label("Repetir esta sección", systemImage: "repeat") }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: isCurrent)
    }
}

/// Grupo del inspector como módulo de rack (placa de metal cepillado).
struct ModuleBox<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content() }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .metalPlate(radius: 4)
    }
}
