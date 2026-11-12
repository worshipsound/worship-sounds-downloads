import SwiftUI
import WorshipDAWCore

/// Barra lateral izquierda del editor: canciones, plantillas y medios arriba; navegador de plugins abajo.
/// Doble clic para abrir o usar un elemento (un clic solo lo selecciona, así no se cambia de canción sin querer).
struct BrowserSidebar: View {
    @Bindable var app: AppModel
    @Bindable var session: Session

    @State private var libraryTab = 0
    @State private var selectedRow: String?
    @State private var mediaFiles: [URL] = []

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                library
                    .frame(height: max(150, geo.size.height * 0.42))
                PluginBrowserPanel(session: session)
                    .frame(maxHeight: .infinity)
            }
        }
        .background(HW.bg)
        .overlay(alignment: .trailing) { Rectangle().fill(Color.black).frame(width: 1) }
    }

    // MARK: Canciones / Plantillas / Medios

    private var library: some View {
        VStack(spacing: 0) {
            HWTabStrip(titles: ["Canciones", "Plantillas", "Medios"], selection: $libraryTab)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    switch libraryTab {
                    case 0: songs
                    case 1: templates
                    default: media
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .onAppear { app.refresh(); refreshMedia() }
        .onChange(of: libraryTab) { _, tab in
            if tab == 0 { app.refresh() }
            if tab == 2 { refreshMedia() }
        }
        .onChange(of: session.project.tracks.reduce(0) { $0 + $1.clips.count }) { _, _ in refreshMedia() }
    }

    @ViewBuilder private var songs: some View {
        folderHeader("Canciones", count: app.entries.count)
        ForEach(app.entries) { entry in
            let isOpen = entry.url.standardizedFileURL == session.url.standardizedFileURL
            row(id: entry.url.path, icon: "music.note", title: entry.name,
                detail: "\(Int(entry.bpm.rounded())) · \(entry.key)", highlighted: isOpen)
                .onTapGesture(count: 2) { if !isOpen { app.open(entry.url) } }
                .help(isOpen ? tr("Canción abierta") : String(format: tr("Doble clic para abrir %@"), "\(entry.name)"))
        }
    }

    @ViewBuilder private var templates: some View {
        folderHeader("Plantillas", count: ProjectTemplate.allCases.count)
        ForEach(ProjectTemplate.allCases) { template in
            row(id: "t-\(template.rawValue)", icon: "doc.badge.plus", title: template.displayName, detail: nil)
                .onTapGesture(count: 2) {
                    let p = session.project
                    app.create(name: "Nueva canción", template: template, bpm: p.bpm, key: p.key, beatsPerBar: p.beatsPerBar)
                }
                .help("\(template.subtitle). Doble clic para crear una canción nueva con esta plantilla.")
        }
    }

    @ViewBuilder private var media: some View {
        folderHeader("Audio del proyecto", count: mediaFiles.count)
        if mediaFiles.isEmpty {
            Text("Todavía no hay audio. Importa o graba y aparece acá.")
                .font(.system(size: 10.5))
                .foregroundStyle(HW.faint)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
        ForEach(mediaFiles, id: \.self) { url in
            row(id: url.path, icon: "waveform", title: url.deletingPathExtension().lastPathComponent, detail: nil)
                .onTapGesture(count: 2) { addMedia(url) }
                .help("Doble clic para ponerlo en la pista seleccionada, en el cursor")
        }
    }

    private func refreshMedia() {
        let dir = ProjectStore.audioDirectory(of: session.url)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        mediaFiles = files.filter { ["wav", "aif", "aiff", "caf", "m4a", "mp3", "flac"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func addMedia(_ url: URL) {
        let target = session.selectedTrackID.flatMap { id in
            session.project.tracks.first { $0.id == id && !$0.isInstrument && !$0.isBus }?.id
        }
        session.importAudio(urls: [url], to: target, at: session.editCursor)
    }

    // MARK: Filas

    private func folderHeader(_ title: String, count: Int) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(HW.faint)
            Image(systemName: "folder.fill").font(.system(size: 11)).foregroundStyle(HW.gold.opacity(0.85))
            Text(tr(title).uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.4).foregroundStyle(HW.text)
            Spacer(minLength: 4)
            Text("\(count)").font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(HW.faint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
    }

    private func row(id: String, icon: String, title: String, detail: String?, highlighted: Bool = false) -> some View {
        let isSelected = selectedRow == id
        return HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(highlighted ? HW.gold : HW.dim)
                .frame(width: 14)
            Text(title).font(.system(size: 12)).foregroundStyle(highlighted ? HW.goldHi : HW.text).lineLimit(1)
            Spacer(minLength: 4)
            if let detail {
                Text(detail).font(.system(size: 9.5, design: .monospaced)).foregroundStyle(HW.faint).lineLimit(1)
            }
        }
        .padding(.leading, 30)
        .padding(.trailing, 10)
        .frame(height: 22)
        .background(isSelected ? Color(hex: 0x30353C) : Color.clear)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { selectedRow = id })
    }
}

/// Navegador de plugins (Audio Units y VST3): Worship Sounds, efectos e instrumentos, con búsqueda.
/// Doble clic agrega el efecto a la pista seleccionada (o el instrumento a una pista MIDI).
struct PluginBrowserPanel: View {
    @Bindable var session: Session

    @State private var effects: [AvailablePlugin] = []
    @State private var instruments: [AvailablePlugin] = []
    @State private var query = ""
    @State private var open: Set<String> = ["Worship Sounds"]
    @State private var selected: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("NAVEGADOR").font(.system(size: 10.5, weight: .bold)).tracking(0.5).foregroundStyle(HW.text)
                Spacer()
                Text("\(effects.count + instruments.count)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(HW.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(hex: 0x17191D))
            .overlay(alignment: .bottom) { Rectangle().fill(HW.gold).frame(height: 1.5) }

            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(HW.faint)
                TextField("Buscar plugins", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11.5))
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .insetDisplay(radius: 4)
            .padding(8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    folder("Worship Sounds", icon: "sparkles", items: (effects + instruments).filter(\.isWorshipSounds))
                    folder("Efectos", icon: "slider.horizontal.3", items: effects.filter { !$0.isWorshipSounds })
                    folder("Instrumentos", icon: "pianokeys", items: instruments.filter { !$0.isWorshipSounds })
                }
                .padding(.bottom, 8)
            }
        }
        .task {
            effects = await PluginCatalog.load(instruments: false)
            instruments = await PluginCatalog.load(instruments: true)
        }
    }

    private func matches(_ p: AvailablePlugin) -> Bool {
        query.isEmpty || p.name.localizedCaseInsensitiveContains(query) || p.manufacturerName.localizedCaseInsensitiveContains(query)
    }

    @ViewBuilder private func folder(_ title: String, icon: String, items: [AvailablePlugin]) -> some View {
        let shown = items.filter(matches)
        let isOpen = open.contains(title) || !query.isEmpty
        Button {
            if open.contains(title) { open.remove(title) } else { open.insert(title) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .bold)).foregroundStyle(HW.faint).frame(width: 9)
                Image(systemName: "folder.fill").font(.system(size: 11)).foregroundStyle(HW.gold.opacity(0.85))
                Text(tr(title).uppercased()).font(.system(size: 10.5, weight: .bold)).tracking(0.4).foregroundStyle(HW.text)
                Spacer(minLength: 4)
                Text("\(shown.count)").font(.system(size: 9.5, weight: .semibold, design: .monospaced)).foregroundStyle(HW.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if isOpen {
            ForEach(shown) { plugin in
                pluginRow(plugin)
            }
        }
    }

    private func pluginRow(_ plugin: AvailablePlugin) -> some View {
        let isInstrument = instruments.contains(plugin)
        let isSelected = selected == plugin.id
        return HStack(spacing: 7) {
            Image(systemName: isInstrument ? "pianokeys" : "dial.medium")
                .font(.system(size: 10)).foregroundStyle(plugin.isWorshipSounds ? HW.gold : HW.dim).frame(width: 14)
            Text(plugin.name).font(.system(size: 11.5)).foregroundStyle(HW.text).lineLimit(1)
            Spacer(minLength: 4)
            Text(plugin.format == .vst3 ? "VST3" : "AU")
                .font(.system(size: 8, weight: .bold))
                .foregroundStyle(plugin.format == .vst3 ? HW.blue : HW.faint)
        }
        .padding(.leading, 30)
        .padding(.trailing, 10)
        .frame(height: 21)
        .background(isSelected ? Color(hex: 0x30353C) : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { add(plugin, instrument: isInstrument) }
        .simultaneousGesture(TapGesture().onEnded { selected = plugin.id })
        .help(isInstrument
              ? String(format: tr("%@. Doble clic: instrumento de la pista seleccionada"), "\(plugin.manufacturerName)")
              : String(format: tr("%@. Doble clic: agregarlo a la pista seleccionada"), "\(plugin.manufacturerName)"))
        .contextMenu {
            Button(isInstrument ? tr("Usar en la pista seleccionada") : tr("Agregar a la pista seleccionada")) { add(plugin, instrument: isInstrument) }
                .disabled(session.selectedTrackID == nil)
            if !isInstrument {
                Button("Agregar al master") { session.pick(plugin, for: PluginPickerRequest(trackID: Session.masterID, kind: .effects)) }
            }
        }
    }

    private func add(_ plugin: AvailablePlugin, instrument: Bool) {
        guard let id = session.selectedTrackID else {
            session.statusMessage = tr("Elige una pista para agregarle el plugin")
            return
        }
        session.pick(plugin, for: PluginPickerRequest(trackID: id, kind: instrument ? .instruments : .effects))
    }
}
