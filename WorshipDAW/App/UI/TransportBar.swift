import SwiftUI
import WorshipDAWCore

/// Contador grande de posición: compás.tiempo y tiempo absoluto.
struct PositionDisplay: View {
    let session: Session
    var compact = false

    var body: some View {
        let timeline = session.project.timeline
        let pos = timeline.barBeat(at: session.playhead)
        HStack(spacing: compact ? 8 : 14) {
            VStack(alignment: .leading, spacing: 0) {
                Text("\(pos.bar).\(pos.beat)")
                    .font(.system(size: compact ? 20 : 23, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(HW.green)
                    .shadow(color: HW.green.opacity(0.55), radius: 4)
                Text(Timeline.timecode(session.playhead))
                    .font(Theme.mono(compact ? 10 : 11))
                    .foregroundStyle(HW.green.opacity(0.7))
            }
            .frame(minWidth: compact ? 72 : 96, alignment: .leading)
            if session.isRecording && session.playhead < session.editCursor - 0.01 {
                Text("Cuenta…")
                    .font(Theme.display(compact ? 12 : 13, weight: .bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(Theme.record.opacity(0.22)))
                    .foregroundStyle(Theme.record)
            } else if let section = session.project.section(at: session.playhead) {
                Text((compact ? section.kind.shortName : section.name).uppercased())
                    .font(.system(size: compact ? 11 : 12, weight: .bold, design: .monospaced))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(HW.green.opacity(0.35), lineWidth: 1))
                    .foregroundStyle(HW.green)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .insetDisplay(radius: 4, fill: Color(hex: 0x0A100D))
    }
}

struct TransportControls: View {
    @Bindable var session: Session
    var size: CGFloat = 34

    var body: some View {
        HStack(spacing: 5) {
            TransportButton(systemName: "backward.end.fill", size: size) { session.returnToStart() }
                .help("Volver al inicio (Inicio)")
            TransportButton(systemName: "chevron.backward.2", size: size) { session.goToPreviousMarker() }
                .help("Marcador / sección anterior ([)")
            Button {
                session.togglePlay()
            } label: {
                Image(systemName: session.isPlaying ? "stop.fill" : "play.fill")
                    .font(.system(size: size * 0.42, weight: .bold))
                    .foregroundStyle(Color.black.opacity(0.85))
                    .frame(width: size * 1.3, height: size * 0.82)
                    .background(MetalKeyFace(isOn: true, tint: session.isPlaying ? HW.green : HW.gold))
            }
            .buttonStyle(.plain)
            .help("Reproducir / Detener (Espacio)")
            Button {
                session.toggleRecord()
            } label: {
                Circle()
                    .fill(session.isRecording ? Color.white : Theme.record)
                    .frame(width: size * 0.34, height: size * 0.34)
                    .shadow(color: Theme.record.opacity(0.8), radius: session.isRecording ? 0 : 4)
                    .frame(width: size, height: size * 0.82)
                    .background(MetalKeyFace(isOn: session.isRecording, tint: Theme.record))
            }
            .buttonStyle(.plain)
            .help("Grabar (⌘R)")
            TransportButton(systemName: "chevron.forward.2", size: size) { session.goToNextMarker() }
                .help("Marcador / sección siguiente (])")
            TransportButton(systemName: "repeat", isActive: session.project.loop.isEnabled, tint: Theme.loop, size: size) {
                session.toggleLoop()
            }
            .help("Repetir (R)")
            TransportButton(systemName: "metronome.fill", isActive: session.project.isClickEnabled, tint: Theme.solo, size: size) {
                session.edit { $0.isClickEnabled.toggle() }
            }
            .help("Metrónomo")
        }
    }
}

/// Chips de BPM / tonalidad / compás editables.
struct SongInfoChips: View {
    @Bindable var session: Session
    @State private var showTempo = false

    var body: some View {
        HStack(spacing: 6) {
            Button { showTempo = true } label: {
                HStack(spacing: 6) {
                    chip(bpmText, unit: "BPM")
                    chip(session.project.key, unit: "Tono")
                    chip("\(session.project.beatsPerBar)/4", unit: nil)
                }
            }
            .buttonStyle(.plain)
            TempoLockButton(session: session)
        }
        .popover(isPresented: $showTempo) {
            SongSettingsForm(session: session)
                .frame(minWidth: 280)
                .padding()
                .presentationCompactAdaptation(.popover)
        }
    }

    private var bpmText: String {
        let bpm = session.project.bpm
        return bpm == bpm.rounded() ? "\(Int(bpm))" : String(format: "%.1f", bpm)
    }

    private func chip(_ value: String, unit: String?) -> some View {
        HStack(spacing: 3) {
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .monospacedDigit()
            if let unit {
                Text(tr(unit).uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(HW.faint)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .insetDisplay(radius: 3)
        .foregroundStyle(HW.goldHi)
    }
}

/// Candado junto al BPM: abierto = al cambiar el tempo se ajusta todo; cerrado = solo el tempo y la grilla.
struct TempoLockButton: View {
    @Bindable var session: Session

    var body: some View {
        let adjusts = session.project.tempoAdjustsTracks
        Button {
            session.edit { $0.tempoAdjustsTracks.toggle() }
        } label: {
            Image(systemName: adjusts ? "lock.open.fill" : "lock.fill")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 26, height: 22)
                .foregroundStyle(adjusts ? HW.goldHi : HW.faint)
                .insetDisplay(radius: 3)
        }
        .buttonStyle(.plain)
        .help(adjusts
              ? tr("Al cambiar el BPM se ajusta todo al tempo nuevo (MIDI, audio, secciones, marcadores). Clic para cambiar solo el tempo y la grilla.")
              : tr("Al cambiar el BPM cambian solo el tempo y la grilla; las pistas quedan donde están. Clic para que se ajuste todo."))
    }
}

struct SongSettingsForm: View {
    @Bindable var session: Session

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Canción")
                .font(Theme.display(15, weight: .bold))
            TextField("Nombre", text: Binding(
                get: { session.project.name },
                set: { name in session.edit { $0.name = name } }))
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Tempo")
                Spacer()
                TextField("BPM", value: Binding(get: { session.project.bpm },
                                                set: { session.setTempo(($0 * 10).rounded() / 10) }),
                          format: .number.precision(.fractionLength(0...1)))
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 60)
                Stepper("", value: Binding(get: { session.project.bpm },
                                           set: { session.setTempo($0.rounded()) }),
                        in: 20...300, step: 1)
                    .labelsHidden()
                Text("BPM").foregroundStyle(.secondary)
            }
            Toggle(isOn: Binding(get: { session.project.tempoAdjustsTracks },
                                 set: { on in session.edit { $0.tempoAdjustsTracks = on } })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ajustar las pistas al tempo")
                    Text(session.project.tempoAdjustsTracks
                         ? tr("Al cambiar el BPM, el MIDI, el audio (sin cambiar la afinación), las secciones y los marcadores siguen en el mismo compás.")
                         : tr("Al cambiar el BPM cambian solo el tempo, la grilla y el click; las pistas no se mueven."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let progress = session.tempoAdjustProgress {
                ProgressView("Ajustando el audio al tempo…", value: progress)
                    .font(.caption)
            }
            HStack {
                Text("Tonalidad")
                Spacer()
                Picker("Tonalidad", selection: Binding(
                    get: { session.project.key },
                    set: { key in session.edit { $0.key = key } })) {
                    ForEach(MusicalKey.all, id: \.self) { Text($0).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            HStack {
                Text("Compás")
                Spacer()
                Picker("Compás", selection: Binding(
                    get: { session.project.beatsPerBar },
                    set: { beats in session.edit { $0.beatsPerBar = beats } })) {
                    ForEach([2, 3, 4, 6], id: \.self) { Text("\($0)/4").tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
            Divider()
            HStack {
                Toggle("Click", isOn: Binding(
                    get: { session.project.isClickEnabled },
                    set: { on in session.edit { $0.isClickEnabled = on } }))
                Spacer()
                Slider(value: Binding(
                    get: { session.project.clickVolumeDB },
                    set: { v in session.edit(undoable: false) { $0.clickVolumeDB = v } }),
                       in: -40...6)
                    .frame(width: 120)
            }
        }
    }
}

/// Indicador MIDI: muestra si hay controladores conectados y parpadea cuando llega un mensaje.
struct MIDIStatusButton: View {
    let midi: MIDIManager
    var size: CGFloat = 30
    @State private var lit = false
    @State private var dimTask: Task<Void, Never>?

    var body: some View {
        let names = midi.enabledSourceNames
        Button {
            NotificationCenter.default.post(name: .worshipShowPreferences, object: nil)
        } label: {
            Image(systemName: "pianokeys")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(lit ? Theme.accent2 : (names.isEmpty ? Theme.textTertiary : Theme.textPrimary.opacity(0.85)))
                .frame(width: size, height: size * 0.82)
                .background(MetalKeyFace(isOn: false, tint: HW.blue))
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(names.isEmpty ? Theme.textTertiary : Theme.accent2)
                        .frame(width: 6, height: 6)
                        .padding(3)
                }
        }
        .buttonStyle(.plain)
        .help(names.isEmpty
              ? tr("MIDI: no hay controladores conectados")
              : String(format: tr("MIDI: %@. Se enciende cuando recibe notas o controles."), names.joined(separator: ", ")))
        .onChange(of: midi.activityCount) { _, _ in
            lit = true
            dimTask?.cancel()
            dimTask = Task {
                try? await Task.sleep(for: .milliseconds(140))
                if !Task.isCancelled { lit = false }
            }
        }
    }
}

struct TransportBar: View {
    @Bindable var session: Session
    let midi: MIDIManager
    @Binding var showMixer: Bool
    @Binding var showInspector: Bool
    @Binding var showBrowser: Bool
    var onClose: () -> Void
    var onImport: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: onClose) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 30, height: 25)
                    .background(MetalKeyFace(isOn: false, tint: HW.gold))
            }
            .buttonStyle(.plain)
            .help("Proyectos")
            BrandMark()
            VStack(alignment: .leading, spacing: 1) {
                Text(session.project.name)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(HW.text)
                    .lineLimit(1)
                Text(session.tempoAdjustProgress.map { String(format: tr("Ajustando el audio al tempo… %@ %%"), "\(Int($0 * 100))") }
                     ?? session.statusMessage ?? "\(session.project.tracks.count) pistas · \(session.project.sections.count) secciones")
                    .font(.system(size: 10.5))
                    .foregroundStyle(HW.dim)
                    .lineLimit(1)
            }
            .frame(minWidth: 50, maxWidth: 200, alignment: .leading)
            .layoutPriority(-1)
            SongInfoChips(session: session)
                .fixedSize()
            Spacer(minLength: 6)
            TransportControls(session: session, size: 30)
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .insetDisplay(radius: 5, fill: Color(hex: 0x111317))
                .fixedSize()
            PositionDisplay(session: session)
                .fixedSize()
            CPUDisplay(session: session)
                .fixedSize()
            Spacer(minLength: 6)
            HStack(spacing: 4) {
                TransportButton(systemName: "arrow.uturn.backward", size: 28) { session.undo() }
                    .disabled(!session.canUndo)
                    .help("Deshacer (⌘Z)")
                TransportButton(systemName: "square.and.arrow.down", size: 28, action: onImport)
                    .help("Importar audio o MIDI (⌘I)")
                exportButton
                TransportButton(systemName: "sparkles", isActive: session.showIdeas, tint: HW.gold, size: 28) {
                    session.showIdeas = true
                }
                .help("Ideas para el arreglo: analiza la canción y suma partes (⇧⌘I)")
                TransportButton(systemName: "gearshape", size: 28) {
                    NotificationCenter.default.post(name: .worshipShowPreferences, object: nil)
                }
                .help("Preferencias: audio y MIDI (⌘,)")
                MIDIStatusButton(midi: midi, size: 28)
                TransportButton(systemName: "sidebar.left", isActive: showBrowser, tint: Theme.accent, size: 28) {
                    withAnimation(.snappy) { showBrowser.toggle() }
                }
                .help("Canciones y navegador de plugins")
                TransportButton(systemName: "slider.vertical.3", isActive: showMixer, tint: Theme.accent, size: 28) {
                    showMixer.toggle()
                }
                .help("Mezclador (⌘M)")
                TransportButton(systemName: "sidebar.right", isActive: showInspector, tint: Theme.accent, size: 28) {
                    withAnimation(.snappy) { showInspector.toggle() }
                }
                .help("Inspector")
            }
            .fixedSize()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(LinearGradient(colors: [Color(hex: 0x2A2F35), Color(hex: 0x15171A)], startPoint: .top, endPoint: .bottom))
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black).frame(height: 1) }
    }

    @ViewBuilder private var exportButton: some View {
        if let progress = session.exportProgress {
            ProgressView(value: progress)
                .progressViewStyle(.circular)
                .controlSize(.small)
                .frame(width: 30, height: 30)
        } else {
            Menu {
                exportMenuItems
                if let url = session.lastExportURL {
                    Divider()
                    ShareLink(item: url) { Label("Compartir lo último exportado", systemImage: "paperplane") }
                }
                #if os(macOS)
                Button { session.showExportsFolder() } label: { Label("Abrir la carpeta de exportaciones", systemImage: "folder") }
                #endif
            } label: {
                Image(systemName: session.lastExportURL == nil ? "square.and.arrow.up" : "checkmark.circle.fill")
                    .font(.system(size: 28 * 0.4, weight: .semibold))
                    .foregroundStyle(session.lastExportURL == nil ? HW.text.opacity(0.88) : Theme.accent2)
                    .frame(width: 28, height: 28 * 0.82)
                    .background(MetalKeyFace(isOn: false, tint: HW.gold))
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .buttonStyle(.plain)
            .fixedSize()
            .help("Exportar: mezcla WAV o MP3, MIDI por separado o multipistas. Todo va a la carpeta del proyecto.")
        }
    }

    @ViewBuilder private var exportMenuItems: some View {
        Button { session.export(.wav) } label: { Label("Mezcla WAV", systemImage: "waveform") }
        Button { session.export(.mp3) } label: { Label("Mezcla MP3", systemImage: "music.note") }
        Button { session.export(.midi) } label: { Label("MIDI por separado (cada pista)", systemImage: "pianokeys") }
        Button { session.export(.stems) } label: { Label("Multipistas (cada pista en WAV)", systemImage: "square.stack.3d.up") }
    }
}

/// Transporte compacto para iPhone.
struct CompactTransportBar: View {
    @Bindable var session: Session
    var onClose: () -> Void
    var onImport: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onClose) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
                VStack(alignment: .leading, spacing: 1) {
                    Text(session.project.name)
                        .font(Theme.display(16, weight: .bold))
                        .lineLimit(1)
                    Text("\(Int(session.project.bpm)) BPM · \(session.project.key)")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Menu {
                    Button { onImport() } label: { Label("Importar audio o MIDI", systemImage: "square.and.arrow.down") }
                    Menu {
                        Button { session.export(.wav) } label: { Label("Mezcla WAV", systemImage: "waveform") }
                        Button { session.export(.mp3) } label: { Label("Mezcla MP3", systemImage: "music.note") }
                        Button { session.export(.midi) } label: { Label("MIDI por separado", systemImage: "pianokeys") }
                        Button { session.export(.stems) } label: { Label("Multipistas", systemImage: "square.stack.3d.up") }
                    } label: { Label("Exportar", systemImage: "square.and.arrow.up") }
                    if let url = session.lastExportURL {
                        ShareLink(item: url) { Label("Compartir lo último exportado", systemImage: "paperplane") }
                    }
                    Button {
                        NotificationCenter.default.post(name: .worshipShowPreferences, object: nil)
                    } label: { Label("Preferencias (audio y MIDI)", systemImage: "gearshape") }
                    Divider()
                    Button { session.undo() } label: { Label("Deshacer", systemImage: "arrow.uturn.backward") }
                        .disabled(!session.canUndo)
                    Button { session.redo() } label: { Label("Rehacer", systemImage: "arrow.uturn.forward") }
                        .disabled(!session.canRedo)
                } label: {
                    Image(systemName: session.exportProgress != nil ? "hourglass" : "ellipsis")
                        .font(.system(size: 15, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Circle().fill(Color.white.opacity(0.06)))
                }
                .buttonStyle(.plain)
            }
            HStack {
                PositionDisplay(session: session, compact: true)
                Spacer(minLength: 0)
            }
            TransportControls(session: session, size: 32)
        }
        .padding(.horizontal, 14)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.stroke).frame(height: 1) }
    }
}

/// Marca de la barra: el logo de la app (la perilla con la W) + "WORSHIP SOUNDS".
struct BrandMark: View {
    var body: some View {
        HStack(spacing: 7) {
            Image("LogoW")
                .resizable()
                .interpolation(.high)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6.5, style: .continuous).strokeBorder(Color.white.opacity(0.12), lineWidth: 0.5))
                .shadow(color: HW.gold.opacity(0.35), radius: 4)
            VStack(alignment: .leading, spacing: -2) {
                Text("WORSHIP").font(.system(size: 11.5, weight: .regular)).tracking(1.4).foregroundStyle(HW.text)
                Text("SOUNDS").font(.system(size: 11.5, weight: .regular)).tracking(1.4).foregroundStyle(HW.gold)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Worship DAW")
    }
}

/// Carga del procesador de la app (como el indicador "CPU" de las DAW).
struct CPUDisplay: View {
    let session: Session
    @State private var meter = CPUMeter()

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let load = meter.sample(at: context.date)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("CPU").font(.system(size: 8, weight: .bold)).foregroundStyle(HW.faint)
                    Text("\(Int(load.rounded()))%")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(load > 80 ? HW.red : (load > 55 ? HW.amber : HW.green))
                }
                SegmentBar(level: min(1, load / 100), segmentWidth: 3)
                    .frame(width: 46, height: 6)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .insetDisplay(radius: 4, fill: Color(hex: 0x0A100D))
        }
        .help("Uso del procesador de Worship DAW (todos los núcleos)")
    }
}

/// Mide el tiempo de CPU del proceso entre muestras (getrusage), en % de todos los núcleos.
@MainActor
final class CPUMeter {
    private var lastCPU: Double = 0
    private var lastWall: Date?
    private var value: Double = 0

    func sample(at date: Date) -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let cpu = Double(usage.ru_utime.tv_sec) + Double(usage.ru_utime.tv_usec) / 1e6
            + Double(usage.ru_stime.tv_sec) + Double(usage.ru_stime.tv_usec) / 1e6
        if let lastWall {
            let wall = date.timeIntervalSince(lastWall)
            if wall > 0.2 {
                let cores = Double(max(1, ProcessInfo.processInfo.activeProcessorCount))
                value = min(100, max(0, (cpu - lastCPU) / wall / cores * 100))
            }
        }
        lastCPU = cpu
        lastWall = date
        return value
    }
}
