import AVFoundation
import Foundation
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#endif
import Observation
import WorshipDAWCore

/// Pedido de abrir el navegador de plugins para una pista (o para el master: `Session.masterID`).
struct PluginPickerRequest: Identifiable {
    let id = UUID()
    let trackID: UUID
    let kind: PluginBrowser.Kind

    var isMaster: Bool { trackID == Session.masterID }
}

/// Lo que se está grabando, para dibujarlo en vivo en las pistas (como REAPER).
struct LiveRecordingPreview: Equatable {
    /// Donde empieza la toma (el cursor de edición; la cuenta previa queda antes).
    var start: TimeInterval
    var audioTrackIDs: [UUID]
    var midiTrackIDs: [UUID]
    /// Notas tocadas hasta ahora (tiempos desde `start`); las que siguen apretadas llegan hasta el cursor.
    var notes: [MIDINote] = []
}

/// Estado de un proyecto abierto: modelo, transporte, selección y edición.
@Observable
@MainActor
final class Session {
    /// Modificar solo a través de `edit`, `undo` o `redo` (que sincronizan el motor de audio).
    private(set) var project: Project
    let url: URL
    @ObservationIgnored let audio: AudioEngine
    @ObservationIgnored let waveforms = WaveformCache()

    // Transporte
    var isPlaying = false
    var isRecording = false
    /// Cursor de reproducción (se mueve mientras suena).
    var playhead: TimeInterval = 0
    /// Cursor de edición (REAPER): donde arranca la reproducción y adonde vuelve al detener.
    var editCursor: TimeInterval = 0

    // Selección y vista
    var selectedTrackID: UUID?
    /// Ítems seleccionados (audio y MIDI). Clic selecciona uno; Mayúsculas o ⌘ + clic suma o quita.
    var selectedClipIDs: Set<UUID> = []
    /// Último ítem seleccionado (el que usan el inspector y los menús de un solo ítem).
    private var primaryClipID: UUID?
    var selectedClipID: UUID? {
        get { primaryClipID }
        set {
            primaryClipID = newValue
            selectedClipIDs = newValue.map { [$0] } ?? []
        }
    }
    /// Ítems copiados (⌘C) para pegar en el cursor (⌘V).
    private(set) var clipboard: ItemClipboard?
    /// Se está creando audio procesado (reversa, canales).
    private(set) var isProcessingAudio = false
    var pixelsPerSecond: Double = 48
    /// Imán (como en REAPER): con él los ítems, el cursor y los cortes van a la grilla; sin él, a cualquier punto.
    /// Se recuerda entre sesiones.
    var snapEnabled: Bool = UserDefaults.standard.object(forKey: "editor.snap") as? Bool ?? false {
        didSet { UserDefaults.standard.set(snapEnabled, forKey: "editor.snap") }
    }
    var followPlayhead = true
    var waveformRevision = 0

    // Mensajes y tareas
    var errorMessage: String?
    var statusMessage: String?
    var exportProgress: Double?
    var lastExportURL: URL?
    var isImporting = false

    // Pedidos de interfaz (los presenta el editor)
    /// Navegador de plugins abierto: elegir instrumento o agregar un efecto a una pista.
    var pluginPicker: PluginPickerRequest?
    /// Editor de plugin en hoja (iPhone/iPad). En Mac cada plugin abre su propia ventana.
    var editingPlugin: PluginEditorTarget?

    /// Sección bajo el cursor de reproducción (solo cambia al cruzar de sección).
    private(set) var currentSectionID: UUID?
    /// Los medidores se animan mientras suena algo (y un instante después de detener).
    private(set) var metersRunning = false
    /// Largo extra de la línea de tiempo cuando la reproducción pasa el final del contenido.
    private(set) var playExtent: TimeInterval = 0
    /// Toma en curso, dibujada en vivo mientras se graba.
    private(set) var liveRecording: LiveRecordingPreview?
    /// Avance del ajuste del audio a un tempo nuevo (0…1); nil cuando no hay nada que ajustar.
    private(set) var tempoAdjustProgress: Double?

    @ObservationIgnored private var undoStack: [Project] = []
    @ObservationIgnored private var redoStack: [Project] = []
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var recording: (url: URL?, start: TimeInterval, audio: [UUID], midi: [UUID])?
    @ObservationIgnored private var liveInputActive = false
    @ObservationIgnored private var meterStopTask: Task<Void, Never>?
    @ObservationIgnored private var cachedPluginStates: [UUID: Data] = [:]
    @ObservationIgnored private var lastLivePreview: TimeInterval = 0
    @ObservationIgnored private var stretchTask: Task<Void, Never>?
    /// Mientras suena o se graba, macOS no debe frenar la app (App Nap) aunque esté en segundo plano.
    @ObservationIgnored private var transportActivity: NSObjectProtocol?
    @ObservationIgnored private var lastStateCapture = Date.distantPast
    /// Las escrituras a disco van en orden y fuera del hilo principal.
    @ObservationIgnored private let saveQueue = DispatchQueue(label: "worship.project.save", qos: .utility)

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    init(project: Project, url: URL, audioSettings: AudioSettings) {
        self.project = project
        self.url = url
        self.audio = AudioEngine(sampleRate: project.sampleRate, settings: audioSettings)
        selectedTrackID = project.tracks.first?.id
        audio.onError = { [weak self] message in self?.errorMessage = message }
        waveforms.onLoaded = { [weak self] in self?.waveformRevision += 1 }
        audio.sync(project: project, projectURL: url)
        do { try audio.start() } catch { errorMessage = error.localizedDescription }
        refreshLiveMIDI()
        refreshCurrentSection()
        updateStretchedAudio()
    }

    func close() {
        stop()
        saveTask?.cancel()
        meterStopTask?.cancel()
        saveNow()
        #if os(macOS)
        PluginWindowManager.shared.closeAll()
        MIDIEditorWindowManager.shared.closeAll(for: self)
        #endif
        audio.shutdown()
    }

    // MARK: - Edición con deshacer

    /// Aplica un cambio al proyecto. `undoable = false` para gestos continuos (faders, perillas).
    func edit(undoable: Bool = true, _ change: (inout Project) -> Void) {
        var copy = project
        change(&copy)
        guard copy != project else { return }
        if undoable {
            undoStack.append(project)
            if undoStack.count > 200 { undoStack.removeFirst() }
            redoStack.removeAll()
        }
        copy.modifiedAt = Date()
        setProject(copy)
    }

    private func setProject(_ newValue: Project) {
        project = newValue
        #if os(macOS)
        // Primero se cierran las ventanas de los plugins que se quitan, y recién después el motor los destruye:
        // al revés, la ventana soltaba su interfaz sobre un plugin ya destruido y la app se cerraba.
        PluginWindowManager.shared.reconcile(with: newValue)
        #endif
        audio.sync(project: newValue, projectURL: url)
        refreshLiveMIDI()
        refreshCurrentSection()
        #if os(macOS)
        MIDIEditorWindowManager.shared.reconcile(with: newValue, session: self)
        #endif
        scheduleSave()
    }

    /// Pistas de instrumento que suenan con tu teclado MIDI: las armadas o, si no hay, la seleccionada.
    func refreshLiveMIDI() {
        var ids = project.tracks.filter { $0.isInstrument && $0.isArmed }.map(\.id)
        if ids.isEmpty, let selected = selectedTrackID,
           let i = project.trackIndex(selected), project.tracks[i].isInstrument {
            ids = [selected]
        }
        audio.setLiveMIDITracks(ids)
        liveInputActive = !ids.isEmpty || project.tracks.contains { $0.isArmed }
        updateMeters()
    }

    /// Enciende los medidores mientras hay sonido y los apaga un momento después (para que caigan a cero).
    private func updateMeters() {
        if isPlaying || isRecording || liveInputActive {
            meterStopTask?.cancel()
            meterStopTask = nil
            if !metersRunning { metersRunning = true }
        } else if metersRunning, meterStopTask == nil {
            meterStopTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard !Task.isCancelled, let self else { return }
                self.meterStopTask = nil
                if !(self.isPlaying || self.isRecording || self.liveInputActive) { self.metersRunning = false }
            }
        }
    }

    /// Mueve el cursor de reproducción y actualiza lo que depende de él sin redibujar de más.
    private func movePlayhead(to time: TimeInterval) {
        playhead = time
        if time + 20 > timelineLength { playExtent = time + 120 }
        refreshCurrentSection()
    }

    private func refreshCurrentSection() {
        let id = project.section(at: playhead)?.id
        if id != currentSectionID { currentSectionID = id }
    }

    /// Registra un punto de deshacer antes de un gesto continuo.
    func beginGesture() {
        undoStack.append(project)
        redoStack.removeAll()
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(project)
        setProject(previous)
        updateStretchedAudio()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(project)
        setProject(next)
        updateStretchedAudio()
    }

    // MARK: - Tempo

    /// Cambia el BPM. Con "Ajustar pistas al tempo" (lo normal) todo queda en el mismo compás: MIDI, secciones,
    /// marcadores, el cursor y el audio, que se estira sin cambiar la afinación. Si no, cambia solo la grilla.
    func setTempo(_ bpm: Double) {
        let old = project.bpm
        let adjust = project.tempoAdjustsTracks
        let wasPlaying = isPlaying
        if wasPlaying { stop() }
        edit { $0.setTempo(bpm, adjustTracks: adjust) }
        guard project.bpm != old else { return }
        if adjust {
            let factor = old / project.bpm
            editCursor *= factor
            movePlayhead(to: editCursor)
            updateStretchedAudio()
        }
        audio.tempoChanged(project)
        if wasPlaying && tempoAdjustProgress == nil { play() }
    }

    /// Crea en segundo plano las versiones estiradas que falten y las pone a sonar.
    /// Siempre se estira desde el archivo original (sin acumular pérdida de calidad).
    func updateStretchedAudio() {
        let jobs = project.pendingStretches
        stretchTask?.cancel()
        guard !jobs.isEmpty else {
            tempoAdjustProgress = nil
            return
        }
        tempoAdjustProgress = 0
        let audioDir = ProjectStore.audioDirectory(of: url)
        let peaksDir = ProjectStore.peaksDirectory(of: url)
        stretchTask = Task { [weak self] in
            // Esperar un instante: con el control de tempo se cambian varios BPM seguidos.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            var failed: String?
            for (index, job) in jobs.enumerated() {
                guard !Task.isCancelled else { return }
                let destination = audioDir.appendingPathComponent(job.target)
                if !FileManager.default.fileExists(atPath: destination.path) {
                    let source = audioDir.appendingPathComponent(job.original)
                    let peaksURL = peaksDir.appendingPathComponent(job.target + ".peaks")
                    do {
                        try await Task.detached(priority: .userInitiated) {
                            try ClipRenderer.render(source: source, destination: destination, job: job)
                            try? WaveformPeaks.compute(from: destination).write(to: peaksURL)
                        }.value
                    } catch {
                        failed = error.localizedDescription
                    }
                }
                self?.tempoAdjustProgress = Double(index + 1) / Double(jobs.count)
            }
            guard !Task.isCancelled, let self else { return }
            self.edit(undoable: false) { p in
                p.applyStretchedFiles { FileManager.default.fileExists(atPath: audioDir.appendingPathComponent($0).path) }
            }
            self.tempoAdjustProgress = nil
            if let failed { self.errorMessage = String(format: tr("No se pudo ajustar parte del audio al tempo: %@"), "\(failed)") }
        }
    }

    // MARK: - Guardado

    func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(800))
            guard !Task.isCancelled else { return }
            self?.autosave()
        }
    }

    /// Copia del proyecto con el estado de los plugins (efectos e instrumentos) incluido.
    /// Pedir el estado a cada plugin puede ser lento, así que el autoguardado lo hace cada tantos segundos.
    private func snapshotForSaving(freshPluginStates: Bool) -> Project {
        if freshPluginStates || Date().timeIntervalSince(lastStateCapture) > 5 {
            for (id, data) in audio.pluginStates() { cachedPluginStates[id] = data }
            lastStateCapture = Date()
        }
        var snapshot = project
        for t in snapshot.tracks.indices {
            for i in snapshot.tracks[t].inserts.indices {
                if let state = cachedPluginStates[snapshot.tracks[t].inserts[i].id] {
                    snapshot.tracks[t].inserts[i].state = state
                }
            }
            if let id = snapshot.tracks[t].instrument?.id, let state = cachedPluginStates[id] {
                snapshot.tracks[t].instrument?.state = state
            }
        }
        for i in snapshot.masterInserts.indices {
            if let state = cachedPluginStates[snapshot.masterInserts[i].id] { snapshot.masterInserts[i].state = state }
        }
        // El proyecto en memoria también recuerda los ajustes (para deshacer la eliminación de un plugin).
        if snapshot != project { project = snapshot }
        return snapshot
    }

    /// Guarda ahora mismo y espera a que termine (cerrar proyecto, salir de la app, ⌘S).
    func saveNow() {
        saveTask?.cancel()
        let snapshot = snapshotForSaving(freshPluginStates: true)
        let url = url
        do {
            try saveQueue.sync { try ProjectStore.save(snapshot, to: url) }
        } catch {
            errorMessage = String(format: tr("No se pudo guardar: %@"), "\(error.localizedDescription)")
        }
    }

    /// Autoguardado: prepara la copia aquí y escribe el archivo en segundo plano.
    private func autosave() {
        let snapshot = snapshotForSaving(freshPluginStates: false)
        let url = url
        saveQueue.async { [weak self] in
            do {
                try ProjectStore.save(snapshot, to: url)
            } catch {
                let message = String(format: tr("No se pudo guardar: %@"), "\(error.localizedDescription)")
                DispatchQueue.main.async { self?.errorMessage = message }
            }
        }
    }

    /// Guarda el estado de los plugins en el próximo autoguardado (al cerrar la ventana de un plugin).
    func pluginStateChanged() {
        lastStateCapture = .distantPast
        scheduleSave()
    }

    // MARK: - Transporte

    func togglePlay() {
        isPlaying ? stop() : play()
    }

    func play() {
        guard WSLicenseGate.allowed else { return }      // terminó la prueba: no reproduce hasta activar la licencia
        // Mientras el audio se ajusta al tempo nuevo, sonaría desfasado: esperar a que termine.
        guard tempoAdjustProgress == nil else {
            statusMessage = tr("Preparando el audio (tempo o estirado)…")
            clearStatusSoon()
            return
        }
        startPlayback(from: editCursor)
    }

    /// Arranca el transporte desde `position` (puede ser negativa durante la cuenta previa).
    private func startPlayback(from position: TimeInterval) {
        movePlayhead(to: position)
        audio.play(project: project, from: position)
        isPlaying = audio.isPlaying
        if isPlaying {
            startTicker()
            if transportActivity == nil {
                transportActivity = ProcessInfo.processInfo.beginActivity(
                    options: [.userInitiated, .latencyCritical], reason: "Reproduciendo o grabando")
            }
        }
        updateMeters()
    }

    func stop() {
        if isRecording { finishRecording() }
        audio.stop()
        isPlaying = false
        stopTicker()
        // Como REAPER: al detener, el cursor vuelve al cursor de edición.
        movePlayhead(to: editCursor)
        updateMeters()
        if let transportActivity {
            ProcessInfo.processInfo.endActivity(transportActivity)
            self.transportActivity = nil
        }
    }

    /// Mueve el cursor de edición (clic en la regla o en una pista). Si está sonando, salta ahí.
    func seek(to time: TimeInterval) {
        editCursor = max(0, time)
        movePlayhead(to: editCursor)
        audio.locate(editCursor)
        if isPlaying && !isRecording {
            audio.play(project: project, from: playhead)
        }
    }

    /// Inicio (tecla Inicio).
    func returnToStart() {
        seek(to: 0)
    }

    /// Fin del proyecto (tecla Fin).
    func goToEnd() {
        seek(to: project.contentEnd)
    }

    private func startTicker() {
        stopTicker()
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        guard isPlaying else { return }
        let position = audio.currentPosition
        let loop = project.loop
        if loop.isEnabled, !isRecording, loop.length > 0.1, position >= loop.end, editCursor < loop.end {
            movePlayhead(to: loop.start)
            audio.play(project: project, from: loop.start)
            return
        }
        movePlayhead(to: position)
        if isRecording { updateLiveRecording(at: position) }
    }

    /// Convierte lo tocado hasta ahora en notas para verlas mientras se graba (unas 12 veces por segundo).
    private func updateLiveRecording(at position: TimeInterval) {
        guard var preview = liveRecording, !preview.midiTrackIDs.isEmpty,
              position - lastLivePreview > 0.08 || position < lastLivePreview else { return }
        lastLivePreview = position
        let latency = audio.outputLatency
        let events = LiveMIDIRouter.shared.recordedSoFar().map { e in
            TimedMIDIEvent(time: audio.timelinePosition(forHostTime: e.host) - latency,
                           status: e.message.status, data1: e.message.data1, data2: e.message.data2)
        }
        let notes = MIDIRecording.notes(from: events, start: preview.start, end: max(preview.start, position))
        guard notes != preview.notes else { return }
        preview.notes = notes
        liveRecording = preview
    }

    // MARK: - Grabación

    func toggleRecord() {
        isRecording ? stop() : startRecording()
    }

    func startRecording() {
        guard WSLicenseGate.allowed else { return }      // terminó la prueba: no graba hasta activar la licencia
        Task {
            if isPlaying { stop() }
            var audioTargets = project.tracks.filter { $0.isArmed && !$0.isInstrument && $0.input != .off }.map(\.id)
            var midiTargets = project.tracks.filter { $0.isArmed && $0.isInstrument }.map(\.id)
            if audioTargets.isEmpty && midiTargets.isEmpty {
                // Nada armado: grabar en la pista seleccionada (o en una nueva).
                if let selected = selectedTrackID, let i = project.trackIndex(selected) {
                    if project.tracks[i].isInstrument { midiTargets = [selected] } else { audioTargets = [selected] }
                } else {
                    var newID: UUID?
                    edit { newID = $0.addTrack(name: "Grabación").id }
                    if let newID { audioTargets = [newID] }
                }
                edit { p in
                    for id in audioTargets + midiTargets { if let i = p.trackIndex(id) { p.tracks[i].isArmed = true } }
                }
            }
            var tempURL: URL?
            if !audioTargets.isEmpty {
                guard await AVAudioApplication.requestRecordPermission() else {
                    errorMessage = tr("Activa el permiso de micrófono para grabar.")
                    return
                }
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("rec-\(UUID().uuidString).caf")
                do {
                    try audio.startRecording(to: url)
                } catch {
                    errorMessage = error.localizedDescription
                    return
                }
                tempURL = url
            }
            if !midiTargets.isEmpty { LiveMIDIRouter.shared.beginRecording() }
            recording = (tempURL, editCursor, audioTargets, midiTargets)
            liveRecording = LiveRecordingPreview(start: editCursor, audioTrackIDs: audioTargets, midiTrackIDs: midiTargets)
            lastLivePreview = 0
            isRecording = true
            updateMeters()
            // Cuenta previa: arrancar N compases antes (solo suena el click y lo ya grabado).
            let countIn = Double(audio.settings.countInBars) * project.timeline.secondsPerBar
            startPlayback(from: editCursor - countIn)
        }
    }

    private func finishRecording() {
        guard let info = recording else { return }
        recording = nil
        liveRecording = nil
        let stopPosition = audio.currentPosition
        let takeNumber = project.tracks.flatMap(\.clips).filter { $0.name.contains("Toma") }.count
            + project.tracks.flatMap(\.midiClips).count + 1

        // MIDI: lo tocado en el controlador, compensando la latencia de salida.
        if !info.midi.isEmpty {
            let latency = audio.outputLatency
            let events = LiveMIDIRouter.shared.endRecording().map { e in
                TimedMIDIEvent(time: audio.timelinePosition(forHostTime: e.host) - latency,
                               status: e.message.status, data1: e.message.data1, data2: e.message.data2)
            }
            let notes = MIDIRecording.notes(from: events, start: info.start, end: stopPosition)
            if !notes.isEmpty {
                let length = max(notes.map(\.end).max() ?? 0, stopPosition - info.start)
                edit { p in
                    for id in info.midi {
                        guard let i = p.trackIndex(id) else { continue }
                        p.addMIDIClip(MIDIClip(name: "\(p.tracks[i].name) · Toma \(takeNumber)", start: info.start,
                                               duration: length, notes: notes), toTrack: id)
                    }
                }
            }
        }

        let result = audio.stopRecording()
        isRecording = false
        guard result.wroteAudio, let url = info.url else { return }
        // Colocar la toma donde realmente se tocó: compensa la latencia y descarta la cuenta previa.
        let placement = RecordingAlignment.compute(playFrom: result.playFrom, editCursor: info.start,
                                                   captureDelay: result.captureDelay, latency: result.latency)
        // Cada pista toma sus canales de la grabación multicanal (Entrada 1, Entradas 3/4…).
        var byInput: [[Int]: [UUID]] = [:]
        for id in info.audio {
            guard let i = project.trackIndex(id), let map = project.tracks[i].input.channelMap else { continue }
            byInput[map, default: []].append(id)
        }
        Task {
            for (map, ids) in byInput {
                do {
                    let (fileName, duration) = try await ingest(source: url, channelMap: map)
                    let audible = duration - placement.fileOffset
                    guard audible > 0.01 else { continue }
                    edit { p in
                        for id in ids {
                            guard let i = p.trackIndex(id) else { continue }
                            p.addClip(Clip(name: "\(p.tracks[i].name) · Toma \(takeNumber)", fileName: fileName,
                                           start: placement.start, offset: placement.fileOffset,
                                           duration: audible, sourceDuration: duration), toTrack: id)
                        }
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Importar audio

    /// Convierte un archivo al formato del proyecto, calcula su forma de onda y devuelve (archivo, duración).
    private func ingest(source: URL, channelMap: [Int]? = nil) async throws -> (String, TimeInterval) {
        let fileName = UUID().uuidString + ".caf"
        let dest = ProjectStore.audioDirectory(of: url).appendingPathComponent(fileName)
        let peaksURL = ProjectStore.peaksDirectory(of: url).appendingPathComponent(fileName + ".peaks")
        try FileManager.default.createDirectory(at: ProjectStore.audioDirectory(of: url), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ProjectStore.peaksDirectory(of: url), withIntermediateDirectories: true)
        let sampleRate = project.sampleRate
        let (duration, peaks) = try await Task.detached(priority: .userInitiated) {
            let duration = try AudioConverterService.convert(source: source, destination: dest,
                                                             format: AudioFormats.project(sampleRate: sampleRate),
                                                             channelMap: channelMap)
            let peaks = try? WaveformPeaks.compute(from: dest)
            try? peaks?.write(to: peaksURL)
            return (duration, peaks)
        }.value
        if let peaks { waveforms.store(peaks, for: fileName) }
        return (fileName, duration)
    }

    /// Importa archivos. Un archivo va a la pista indicada; varios (stems) crean una pista por archivo.
    func importAudio(urls: [URL], to trackID: UUID? = nil, at start: TimeInterval? = nil) {
        guard !urls.isEmpty else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            let position = start ?? (urls.count > 1 ? 0 : playhead)
            for source in urls {
                let accessing = source.startAccessingSecurityScopedResource()
                defer { if accessing { source.stopAccessingSecurityScopedResource() } }
                do {
                    statusMessage = String(format: tr("Importando %@…"), "\(source.lastPathComponent)")
                    let (fileName, duration) = try await ingest(source: source)
                    let name = source.deletingPathExtension().lastPathComponent
                    edit { p in
                        let target: UUID
                        if urls.count == 1, let trackID, p.trackIndex(trackID) != nil {
                            target = trackID
                        } else if urls.count == 1, let selected = self.selectedTrackID, p.trackIndex(selected) != nil {
                            target = selected
                        } else {
                            target = p.addTrack(name: name).id
                        }
                        p.addClip(Clip(name: name, fileName: fileName, start: position, duration: duration),
                                  toTrack: target)
                    }
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            statusMessage = nil
        }
    }

    // MARK: - Exportar

    enum ExportKind { case wav, mp3, midi, stems }

    /// Carpeta de exportaciones de este proyecto: Exportaciones › <proyecto>, junto a los proyectos
    /// (en Mac: Documentos › Worship DAW › Exportaciones). Una por proyecto; se crea si no existe.
    var exportsFolder: URL {
        let folder = url.deletingLastPathComponent()
            .appendingPathComponent("Exportaciones", isDirectory: true)
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private static func exportStamp() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return formatter.string(from: Date())
    }

    /// Mezcla en WAV (24 bits), como siempre.
    func exportMix() { export(.wav) }

    /// Mezcla WAV o MP3, MIDI de cada pista por separado, o multipistas (cada pista en su WAV).
    /// Todo va a la carpeta de exportaciones del proyecto.
    func export(_ kind: ExportKind) {
        guard exportProgress == nil else { return }
        if kind == .midi {
            exportAllMIDI()
            return
        }
        guard tempoAdjustProgress == nil else {
            errorMessage = tr("Espera a que termine de ajustarse el audio al tempo nuevo para exportar.")
            return
        }
        if kind == .mp3, !MP3Encoder.isAvailable {
            errorMessage = MP3Encoder.Failure.unavailable.localizedDescription
            return
        }
        stop()
        let folder = exportsFolder
        let base = "\(ProjectStore.safeFileName(project.name)) – Mezcla \(Self.exportStamp())"
        exportProgress = 0
        Task {
            do {
                let result: URL
                switch kind {
                case .wav:
                    result = folder.appendingPathComponent(base + ".wav")
                    try await audio.exportMix(project: project, to: result) { [weak self] p in self?.exportProgress = p }
                case .mp3:
                    let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
                    defer { try? FileManager.default.removeItem(at: temp) }
                    try await audio.exportMix(project: project, to: temp) { [weak self] p in self?.exportProgress = p * 0.9 }
                    result = folder.appendingPathComponent(base + ".mp3")
                    try await MP3Encoder.encode(temp, to: result, title: project.name)
                case .stems:
                    result = try await exportStems(into: folder.appendingPathComponent("Multipistas \(Self.exportStamp())", isDirectory: true))
                case .midi:
                    return
                }
                lastExportURL = result
                statusMessage = String(format: tr("Exportado en la carpeta del proyecto: %@"), result.lastPathComponent)
                clearStatusSoon()
            } catch {
                errorMessage = error.localizedDescription
            }
            exportProgress = nil
        }
    }

    /// Pistas que van en las multipistas: las que tienen audio o MIDI y las de envío que reciben algo (sin las muteadas).
    var stemTracks: [Track] {
        project.tracks.filter { t in
            guard !t.isMuted else { return false }
            return t.isBus ? !project.sources(of: t.id).isEmpty : (!t.clips.isEmpty || !t.midiClips.isEmpty)
        }
    }

    /// Cada pista en su WAV, todas del mismo largo y desde el compás 1 (se alinean al importarlas en otro programa).
    /// Cada una con sus efectos, volumen, panorama y automatización, sin los plugins del master; los solos no cuentan.
    /// Una pista de envío lleva la reverb (o el efecto) de todas las que le mandan.
    private func exportStems(into folder: URL) async throws -> URL {
        let tracks = stemTracks
        guard !tracks.isEmpty else { throw EngineError.exportFailed("no hay pistas con sonido para exportar") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var base = project
        for i in base.tracks.indices { base.tracks[i].isSolo = false }
        defer { audio.sync(project: project, projectURL: url) }
        for (n, track) in tracks.enumerated() {
            // Una pista normal: las demás muteadas y los envíos apagados. Una de envío: todo como está (el motor
            // deja pasar al master solo su salida).
            var stem = base
            if !track.isBus {
                for i in stem.tracks.indices {
                    for j in stem.tracks[i].sends.indices { stem.tracks[i].sends[j].isMuted = true }
                    // Las pistas de envío quedan prendidas (no reciben nada: suenan en silencio). Muteadas,
                    // AVAudioEngine dejaba vacío el último bloque de una pista que les manda (el final del clip
                    // salía cortado hasta 85 ms); medido con la prueba "exports".
                    if stem.tracks[i].id != track.id, !stem.tracks[i].isBus { stem.tracks[i].isMuted = true }
                }
            }
            audio.sync(project: stem, projectURL: url)
            let name = String(format: "%02d %@.wav", n + 1, ProjectStore.safeFileName(track.name))
            try await audio.exportMix(project: stem, to: folder.appendingPathComponent(name), onlyTrack: track.id) { [weak self] p in
                self?.exportProgress = (Double(n) + p) / Double(tracks.count)
            }
        }
        return folder
    }

    /// El MIDI de cada pista de instrumento en su propio .mid, en una carpeta nueva.
    func exportAllMIDI() {
        let tracks = project.tracks.compactMap { t -> (name: String, notes: [MIDINote])? in
            guard let notes = project.midiExportNotes(trackID: t.id), !notes.isEmpty else { return nil }
            return (t.name, notes)
        }
        guard !tracks.isEmpty else {
            errorMessage = tr("No hay pistas con MIDI para exportar.")
            return
        }
        let folder = exportsFolder.appendingPathComponent("MIDI \(Self.exportStamp())", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for (n, track) in tracks.enumerated() {
                let file = String(format: "%02d %@.mid", n + 1, ProjectStore.safeFileName(track.name))
                try midiFileData(notes: track.notes, name: track.name).write(to: folder.appendingPathComponent(file), options: .atomic)
            }
            lastExportURL = folder
            statusMessage = String(format: tr("MIDI exportado por separado: %d archivos"), tracks.count)
            clearStatusSoon()
        } catch {
            errorMessage = String(format: tr("No se pudo exportar el MIDI: %@"), "\(error.localizedDescription)")
        }
    }

    /// Abre la carpeta de exportaciones del proyecto en el Finder (con lo último exportado seleccionado).
    func showExportsFolder() {
        #if os(macOS)
        if let last = lastExportURL, FileManager.default.fileExists(atPath: last.path),
           last.path.hasPrefix(exportsFolder.path) {
            NSWorkspace.shared.activateFileViewerSelecting([last])
        } else {
            NSWorkspace.shared.open(exportsFolder)
        }
        #endif
    }

    // MARK: - Pistas

    func addTrack(role: TrackRole = .audio) {
        if role == .bus {
            createSendTrack()
            return
        }
        edit { p in
            let name: String
            switch role {
            case .guide: name = "Guía"
            case .instrument: name = "Instrumento \(p.tracks.filter(\.isInstrument).count + 1)"
            case .audio, .bus: name = "Audio \(p.tracks.count + 1)"
            }
            let track = p.addTrack(name: name, role: role)
            if role == .instrument, let i = p.trackIndex(track.id) {
                p.tracks[i].instrument = PluginCatalog.defaultInstrument
                p.tracks[i].input = .off
            }
            self.selectedTrackID = track.id
        }
        refreshLiveMIDI()
        // Pista de instrumento nueva: suena ya con el piano de Apple y ofrece elegir otro instrumento.
        if role == .instrument, let id = selectedTrackID { chooseInstrument(for: id) }
    }

    // MARK: - Escucharse con los plugins (monitoreo de entrada)

    /// Auriculares de la pista: arma la pista y enciende el monitoreo (se escucha la entrada a través del EQ y
    /// los plugins, también mientras suena la canción); otro clic lo apaga.
    func toggleMonitoring(_ trackID: UUID) {
        guard let i = project.trackIndex(trackID) else { return }
        let track = project.tracks[i]
        let wasOn = track.isArmed && track.monitor != .off
        updateTrack(trackID) { t in
            if wasOn {
                t.monitor = .off
            } else {
                t.monitor = .on
                t.isArmed = true
                if t.input == .off { t.input = .mono(0) }
            }
        }
        if !wasOn && audio.monitoringFailed {
            errorMessage = tr("No se pudo abrir la entrada de audio. Revisa en Preferencias › Audio que esté elegida tu interfaz o micrófono.")
        }
    }

    // MARK: - Envíos (sends) y pistas de envío (buses)

    /// Pista de envío nueva (como en REAPER: una pista con la reverb a la que mandas otras pistas).
    /// Si se crea desde una pista, ya queda enviando a ella. Ofrece elegir el efecto enseguida.
    @discardableResult
    func createSendTrack(from source: UUID? = nil) -> UUID? {
        var busID: UUID?
        edit { p in
            let number = p.tracks.filter(\.isBus).count + 1
            let track = p.addTrack(name: "Envío \(number)", role: .bus)
            if let i = p.trackIndex(track.id) {
                p.tracks[i].input = .off
                p.tracks[i].color = .teal
            }
            if let source { p.addSend(from: source, to: track.id) }
            busID = track.id
        }
        if let busID {
            selectedTrackID = busID
            chooseInsert(for: busID)
        }
        return busID
    }

    /// Adherir o quitar una pista de una pista de envío (crea o borra el envío).
    func toggleSend(from source: UUID, to destination: UUID) {
        if project.send(from: source, to: destination) != nil {
            edit { $0.removeSend(from: source, to: destination) }
        } else if project.canAddSend(from: source, to: destination) {
            edit { $0.addSend(from: source, to: destination) }
        } else {
            errorMessage = tr("No se puede enviar ahí: armaría un circuito (una pista volvería a recibir su propio sonido).")
        }
    }

    /// Adhiere todas las pistas posibles a una pista de envío (un solo paso de deshacer).
    func adhereAllTracks(to busID: UUID) {
        edit { p in
            for source in p.tracks where source.id != busID { p.addSend(from: source.id, to: busID) }
        }
    }

    func updateSend(_ sendID: UUID, undoable: Bool = true, _ change: (inout TrackSend) -> Void) {
        edit(undoable: undoable) { $0.updateSend(sendID, change) }
    }

    func trackName(_ id: UUID) -> String {
        project.tracks.first { $0.id == id }?.name ?? "—"
    }

    func removeTrack(_ id: UUID) {
        edit { $0.removeTrack(id) }
        if selectedTrackID == id { selectedTrackID = project.tracks.first?.id }
    }

    // MARK: - Plugins (efectos e instrumentos)

    /// Abre el navegador para elegir el instrumento de una pista MIDI.
    func chooseInstrument(for trackID: UUID) {
        pluginPicker = PluginPickerRequest(trackID: trackID, kind: .instruments)
    }

    /// Abre el navegador para agregar un efecto a la pista.
    func chooseInsert(for trackID: UUID) {
        pluginPicker = PluginPickerRequest(trackID: trackID, kind: .effects)
    }

    /// "Pista" que representa al master en las funciones de plugins (abrir, bypass, quitar).
    nonisolated static let masterID = MeterBank.masterID

    /// Abre el navegador para agregar un plugin al master (limitador, EQ, reverb general…).
    func chooseMasterInsert() {
        pluginPicker = PluginPickerRequest(trackID: Self.masterID, kind: .effects)
    }

    /// Aplica lo elegido en el navegador y abre la interfaz del plugin (como al insertar FX en REAPER).
    func pick(_ plugin: AvailablePlugin, for request: PluginPickerRequest) {
        pluginPicker = nil
        let ref = plugin.makeRef()
        if request.isMaster {
            edit { $0.masterInserts.append(ref) }
        } else {
            switch request.kind {
            case .instruments:
                updateTrack(request.trackID) { t in
                    t.role = .instrument
                    t.instrument = ref
                }
            case .effects:
                updateTrack(request.trackID) { $0.inserts.append(ref) }
            }
            guard project.trackIndex(request.trackID) != nil else { return }
        }
        #if os(macOS)
        openPlugin(ref, trackID: request.trackID)
        #else
        // En iPhone/iPad hay que esperar a que se cierre la hoja del navegador antes de abrir otra.
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            self?.openPlugin(ref, trackID: request.trackID)
        }
        #endif
    }

    /// Muestra la interfaz de un plugin: ventana propia en Mac, hoja en iPhone/iPad.
    func openPlugin(_ ref: PluginRef, trackID: UUID) {
        #if os(macOS)
        PluginWindowManager.shared.open(ref, trackID: trackID, session: self)
        #else
        editingPlugin = PluginEditorTarget(trackID: trackID, plugin: ref)
        #endif
    }

    /// Cambia los plugins de una pista o del master (`Session.masterID`).
    private func updateInserts(of trackID: UUID, _ change: (inout [PluginRef]) -> Void) {
        if trackID == Self.masterID {
            edit { change(&$0.masterInserts) }
        } else {
            updateTrack(trackID) { change(&$0.inserts) }
        }
    }

    func toggleBypass(_ pluginID: UUID, trackID: UUID) {
        updateInserts(of: trackID) { inserts in
            if let i = inserts.firstIndex(where: { $0.id == pluginID }) { inserts[i].isBypassed.toggle() }
        }
    }

    /// Apaga / prende todos los efectos de una pista (o del master), sin tocar el estado de cada plugin.
    func toggleTrackFX(_ trackID: UUID) {
        if trackID == Self.masterID {
            edit { $0.masterFXBypassed.toggle() }
            statusMessage = project.masterFXBypassed ? tr("Plugins del master apagados") : tr("Plugins del master prendidos")
        } else {
            updateTrack(trackID) { $0.fxBypassed.toggle() }
            if let t = project.tracks.first(where: { $0.id == trackID }) {
                statusMessage = (t.fxBypassed ? tr("Efectos apagados: ") : tr("Efectos prendidos: ")) + t.name
            }
        }
    }

    func isFXBypassed(_ trackID: UUID) -> Bool {
        trackID == Self.masterID ? project.masterFXBypassed : (project.tracks.first { $0.id == trackID }?.fxBypassed ?? false)
    }

    func removeInsert(_ pluginID: UUID, trackID: UUID) {
        updateInserts(of: trackID) { $0.removeAll { $0.id == pluginID } }
    }

    func updateTrack(_ id: UUID, undoable: Bool = true, _ change: (inout Track) -> Void) {
        edit(undoable: undoable) { p in
            guard let i = p.trackIndex(id) else { return }
            change(&p.tracks[i])
        }
    }

    // MARK: - Clips

    /// Selecciona o deselecciona un ítem sin perder los demás (Mayúsculas o ⌘ + clic, como Ctrl + clic en REAPER).
    func toggleClipSelection(_ id: UUID) {
        if selectedClipIDs.contains(id) {
            selectedClipIDs.remove(id)
            if primaryClipID == id { primaryClipID = selectedClipIDs.first }
        } else {
            selectedClipIDs.insert(id)
            primaryClipID = id
        }
    }

    /// Selecciona todos los ítems (⌘A).
    func selectAllItems() {
        selectedClipIDs = Set(project.tracks.flatMap { $0.clips.map(\.id) + $0.midiClips.map(\.id) })
        primaryClipID = selectedClipIDs.first
    }

    private func itemRange(_ id: UUID, in p: Project) -> (start: TimeInterval, end: TimeInterval)? {
        if let loc = p.clipLocation(id) {
            let c = p.tracks[loc.track].clips[loc.clip]
            return (c.start, c.end)
        }
        if let loc = p.midiClipLocation(id) {
            let c = p.tracks[loc.track].midiClips[loc.clip]
            return (c.start, c.end)
        }
        return nil
    }

    private func itemCrosses(_ id: UUID, _ time: TimeInterval, in p: Project) -> Bool {
        guard let r = itemRange(id, in: p) else { return false }
        return r.start < time - 0.001 && r.end > time + 0.001
    }

    /// Tecla S (como en REAPER): corta los ítems seleccionados en el cursor; si ninguno seleccionado pasa por el
    /// cursor, corta todos los que pasan por ahí. Queda seleccionada la parte derecha, para seguir cortando.
    func splitAtPlayhead() {
        let time = isPlaying ? playhead : editCursor
        let selected = selectedClipIDs.filter { itemCrosses($0, time, in: project) }
        var right: [UUID] = []
        edit { p in
            if selected.isEmpty { p.splitAll(at: time) } else { right = p.splitItems(selected, at: time) }
        }
        if !right.isEmpty {
            selectedClipIDs = Set(right)
            primaryClipID = right.first
        }
    }

    /// Corta en los bordes de la selección de tiempo y deja seleccionado el tramo del medio
    /// (para invertirlo, pasarlo a mono, copiarlo…).
    func splitAtTimeSelection() {
        guard hasTimeSelection else { return }
        let a = project.loop.start, b = project.loop.end
        let candidates = selectedClipIDs.isEmpty
            ? Set(project.tracks.flatMap { $0.clips.map(\.id) + $0.midiClips.map(\.id) })
            : selectedClipIDs
        var middle = Set<UUID>()
        edit { p in
            for id in candidates {
                var piece = id
                if itemCrosses(id, a, in: p), let r = p.splitItems([id], at: a).first { piece = r }
                if itemCrosses(piece, b, in: p) { p.splitItems([piece], at: b) }
                if let range = itemRange(piece, in: p), range.start >= a - 0.001, range.end <= b + 0.001 {
                    middle.insert(piece)
                }
            }
        }
        selectedClipIDs = middle
        primaryClipID = middle.first
    }

    func deleteSelection() {
        let ids = selectedClipIDs
        guard !ids.isEmpty else { return }
        edit { p in
            for id in ids {
                if p.midiClipLocation(id) != nil { p.removeMIDIClip(id) } else { p.removeClip(id) }
            }
        }
        selectedClipID = nil
    }

    // MARK: - Copiar, cortar y pegar (⌘C, ⌘X, ⌘V como en REAPER)

    func copySelection() {
        guard let copied = project.copyItems(selectedClipIDs) else { return }
        clipboard = copied
        statusMessage = copied.entries.count == 1 ? tr("Ítem copiado") : String(format: tr("%@ ítems copiados"), "\(copied.entries.count)")
        clearStatusSoon()
    }

    func cutSelection() {
        guard !selectedClipIDs.isEmpty else { return }
        copySelection()
        deleteSelection()
    }

    /// Pega en el cursor de edición, en la pista seleccionada; el cursor pasa al final de lo pegado.
    func paste() {
        guard let clipboard else { return }
        let at = isPlaying ? playhead : editCursor
        let target = selectedTrackID ?? project.tracks.first?.id
        var ids: [UUID] = []
        edit { ids = $0.paste(clipboard, at: at, trackID: target) }
        selectedClipIDs = Set(ids)
        primaryClipID = ids.first
        if !isPlaying { seek(to: at + clipboard.length) }
    }

    /// Arrastre de varios ítems seleccionados a la vez: todos se dibujan corridos mientras dura.
    var itemDrag: ItemDrag?

    struct ItemDrag: Equatable {
        var dt: TimeInterval
        var lanes: Int
    }

    /// Mueve los ítems seleccionados juntos (tiempo y pistas), como en REAPER.
    func moveItems(_ ids: Set<UUID>, by dt: TimeInterval, lanes: Int) {
        guard dt != 0 || lanes != 0 else { return }
        edit { p in
            let last = p.tracks.count - 1
            var moves: [(id: UUID, start: TimeInterval, track: UUID, midi: Bool)] = []
            for (t, track) in p.tracks.enumerated() {
                let target = p.tracks[max(0, min(last, t + lanes))].id
                for c in track.clips where ids.contains(c.id) { moves.append((c.id, c.start + dt, target, false)) }
                for c in track.midiClips where ids.contains(c.id) { moves.append((c.id, c.start + dt, target, true)) }
            }
            for m in moves {
                if m.midi { p.moveMIDIClip(m.id, to: m.start, trackID: m.track) } else { p.moveClip(m.id, to: m.start, trackID: m.track) }
            }
        }
    }

    /// Si el ítem no estaba seleccionado, queda seleccionado solo él (clic derecho, como en REAPER).
    func ensureSelected(_ id: UUID) {
        if !selectedClipIDs.contains(id) { selectedClipID = id }
    }

    // MARK: - Selección con rectángulo (arrastrar en una zona vacía, como en REAPER)

    /// Rectángulo de selección en curso, en coordenadas del arreglo.
    var marquee: CGRect?
    /// Donde empezó el arrastre y donde está ahora (coordenadas del arreglo). Si el punto llega a un borde,
    /// el arreglo se desplaza solo y el rectángulo sigue creciendo.
    var marqueeAnchor: CGPoint?
    var marqueePoint: CGPoint = .zero
    /// Selección que había al empezar el rectángulo (con ⇧ o ⌘ se suma a ella).
    @ObservationIgnored private var marqueeBase: Set<UUID> = []

    func beginMarquee(adding: Bool) {
        marqueeBase = adding ? selectedClipIDs : []
    }

    /// Selecciona los ítems que toca el rectángulo: un rango de tiempo en un rango de pistas.
    func updateMarquee(_ rect: CGRect, from: TimeInterval, to: TimeInterval, tracks: ClosedRange<Int>) {
        marquee = rect
        var ids = marqueeBase
        for (i, track) in project.tracks.enumerated() where tracks.contains(i) {
            for c in track.clips where c.end > from && c.start < to { ids.insert(c.id) }
            for c in track.midiClips where c.end > from && c.start < to { ids.insert(c.id) }
        }
        if ids != selectedClipIDs {
            selectedClipIDs = ids
            primaryClipID = ids.first
        }
    }

    func endMarquee() {
        marquee = nil
        marqueeAnchor = nil
        marqueeBase = []
    }

    // MARK: - Alto de las pistas (arrastrar el borde de la cabecera, ⌥ + rueda del mouse)

    static let minTrackHeight: Double = 40
    static let maxTrackHeight: Double = 420

    /// Alto mientras se arrastra el borde de una cabecera (se guarda al soltar).
    var trackHeightPreview: (id: UUID, height: Double)?

    /// Cambios de vista que no tocan el sonido: no hace falta resincronizar el motor de audio.
    private func editView(_ change: (inout Project) -> Void) {
        var copy = project
        change(&copy)
        guard copy != project else { return }
        project = copy
        scheduleSave()
    }

    func setTrackHeight(_ id: UUID, to height: Double) {
        let h = min(Self.maxTrackHeight, max(Self.minTrackHeight, height))
        editView { p in
            if let i = p.trackIndex(id) { p.tracks[i].height = h }
        }
    }

    /// Agranda o achica todas las pistas a la vez (⌥ + rueda del mouse).
    func scaleTrackHeights(by factor: Double, defaultHeight: Double) {
        editView { p in
            for i in p.tracks.indices {
                let h = (p.tracks[i].height ?? defaultHeight) * factor
                p.tracks[i].height = min(Self.maxTrackHeight, max(Self.minTrackHeight, h))
            }
        }
    }

    // MARK: - Estirar audio en el tiempo (⌥ + arrastrar un borde del clip)

    /// Estira o comprime el clip para que ocupe de `start` a `end`, sin cambiar la afinación.
    func stretchClip(_ id: UUID, start: TimeInterval, end: TimeInterval) {
        guard end - start > 0.02 else { return }
        edit { p in
            guard let loc = p.clipLocation(id) else { return }
            var clip = p.tracks[loc.track].clips[loc.clip]
            clip.timeStretch(toDuration: end - start)
            clip.start = max(0, start)
            p.tracks[loc.track].clips[loc.clip] = clip
        }
        updateStretchedAudio()
    }

    // MARK: - Aplicar los efectos de la pista al audio (como "Apply track FX to items" de REAPER)

    /// Pasa el audio de los clips por los plugins prendidos de su pista y deja el resultado como audio nuevo.
    /// Si se procesaron todos los clips de la pista, esos plugins quedan apagados (para no escucharlos dos veces).
    func applyTrackFX(to ids: Set<UUID>) {
        let audioDir = ProjectStore.audioDirectory(of: url)
        let peaksDir = ProjectStore.peaksDirectory(of: url)
        let sampleRate = project.sampleRate
        var jobs: [(clip: Clip, trackID: UUID, plugins: [PluginRef])] = []
        var noFX: [String] = []
        for track in project.tracks {
            let active = track.inserts.filter { track.isInsertActive($0) }.map { ref -> PluginRef in
                // El estado actual del plugin (lo que se oye ahora), no el último guardado.
                var live = ref
                if let unit = audio.pluginUnit(trackID: track.id, pluginID: ref.id),
                   let state = PluginCatalog.serializedState(of: unit) { live.state = state }
                return live
            }
            for clip in track.clips where ids.contains(clip.id) {
                if active.isEmpty { noFX.append(track.name) } else { jobs.append((clip, track.id, active)) }
            }
        }
        guard !jobs.isEmpty else {
            errorMessage = noFX.isEmpty ? tr("Selecciona clips de audio para aplicarles los efectos.")
                : String(format: tr("La pista %@ no tiene efectos prendidos."), Set(noFX).sorted().joined(separator: ", "))
            return
        }
        isProcessingAudio = true
        statusMessage = tr("Aplicando los efectos de la pista…")
        Task { [weak self] in
            var results: [UUID: String] = [:]
            var failed: String?
            for job in jobs {
                let source = audioDir.appendingPathComponent(job.clip.fileName)
                let base = (job.clip.originalFileName as NSString).deletingPathExtension
                let name = "\(base)-fx-\(UUID().uuidString.prefix(8)).caf"
                let destination = audioDir.appendingPathComponent(name)
                do {
                    try await TrackFXRenderer.render(source: source, offset: job.clip.offset, duration: job.clip.duration,
                                                     plugins: job.plugins, destination: destination, sampleRate: sampleRate)
                    let peaksURL = peaksDir.appendingPathComponent(name + ".peaks")
                    try? await Task.detached { try WaveformPeaks.compute(from: destination).write(to: peaksURL) }.value
                    results[job.clip.id] = name
                } catch {
                    failed = error.localizedDescription
                }
            }
            guard let self else { return }
            self.isProcessingAudio = false
            self.statusMessage = nil
            var bypassed: [String] = []
            self.edit { p in
                for t in p.tracks.indices {
                    for c in p.tracks[t].clips.indices {
                        guard let name = results[p.tracks[t].clips[c].id] else { continue }
                        var clip = p.tracks[t].clips[c]
                        clip.fileName = name
                        clip.sourceFileName = nil
                        clip.offset = 0
                        clip.sourceDuration = clip.duration
                        clip.stretch = 1
                        clip.channelMode = .normal
                        clip.isReversed = false
                        if !clip.name.hasSuffix(" (FX)") { clip.name += " (FX)" }
                        p.tracks[t].clips[c] = clip
                    }
                    // Todos los clips de la pista quedaron con los efectos: apagar esos plugins.
                    let applied = jobs.filter { $0.trackID == p.tracks[t].id }
                    if let first = applied.first, !p.tracks[t].clips.isEmpty,
                       p.tracks[t].clips.allSatisfy({ $0.name.hasSuffix(" (FX)") && results[$0.id] != nil }) {
                        let ids = Set(first.plugins.map(\.id))
                        for i in p.tracks[t].inserts.indices where ids.contains(p.tracks[t].inserts[i].id) {
                            p.tracks[t].inserts[i].isBypassed = true
                        }
                        bypassed.append(p.tracks[t].name)
                    }
                }
            }
            if let failed {
                self.errorMessage = String(format: tr("No se pudieron aplicar los efectos: %@"), "\(failed)")
            } else {
                self.statusMessage = bypassed.isEmpty
                    ? tr("Efectos aplicados al audio (siguen prendidos en la pista)")
                    : String(format: tr("Efectos aplicados; quedaron apagados en %@ para no sonar dos veces"),
                             bypassed.joined(separator: ", "))
                self.clearStatusSoon()
            }
        }
    }

    // MARK: - Audio procesado: canales y reversa (clic derecho en un clip)

    /// Clips de audio sobre los que actúa el menú: la selección, o el clip del clic si no estaba seleccionado.
    func audioClipTargets(for clicked: UUID) -> Set<UUID> {
        let ids = selectedClipIDs.contains(clicked) ? selectedClipIDs : [clicked]
        return ids.filter { project.clipLocation($0) != nil }
    }

    /// Da vuelta los clips (el audio suena al revés), como "Invertir ítems" de REAPER.
    func reverseClips(_ ids: Set<UUID>) {
        processAudioClips(ids, working: "Invirtiendo el audio") { $0.toggleReverse() }
    }

    /// Mono, estéreo, solo un canal, intercambiar o ensanchar.
    func setChannelMode(_ mode: ClipChannelMode, for ids: Set<UUID>) {
        processAudioClips(ids, working: "Procesando los canales") { $0.channelMode = mode }
    }

    /// Aplica un cambio a los clips y crea antes su audio procesado (así nunca suena un tramo equivocado).
    /// Siempre se procesa desde el archivo original, sin acumular pérdida de calidad.
    private func processAudioClips(_ ids: Set<UUID>, working: String, _ change: @escaping (inout Clip) -> Void) {
        guard !ids.isEmpty else { return }
        let audioDir = ProjectStore.audioDirectory(of: url)
        let peaksDir = ProjectStore.peaksDirectory(of: url)
        var jobs: [String: AudioRenderJob] = [:]
        for track in project.tracks {
            for clip in track.clips where ids.contains(clip.id) {
                var preview = clip
                change(&preview)
                let target = preview.requiredFileName
                guard target != preview.originalFileName,
                      !FileManager.default.fileExists(atPath: audioDir.appendingPathComponent(target).path) else { continue }
                jobs[target] = AudioRenderJob(original: preview.originalFileName, stretch: preview.stretch,
                                              channelMode: preview.channelMode, reversed: preview.isReversed, target: target)
            }
        }
        let commit = { [weak self] in
            guard let self else { return }
            self.edit { p in
                for t in p.tracks.indices {
                    for c in p.tracks[t].clips.indices where ids.contains(p.tracks[t].clips[c].id) {
                        var clip = p.tracks[t].clips[c]
                        if clip.sourceFileName == nil { clip.sourceFileName = clip.fileName }
                        change(&clip)
                        let target = clip.requiredFileName
                        if target == clip.originalFileName
                            || FileManager.default.fileExists(atPath: audioDir.appendingPathComponent(target).path) {
                            clip.fileName = target
                        }
                        p.tracks[t].clips[c] = clip
                    }
                }
            }
            // Lo que falte (por ejemplo, si cambió el tempo mientras tanto) se crea como al ajustar el tempo.
            self.updateStretchedAudio()
            if self.isPlaying && !self.isRecording { self.audio.play(project: self.project, from: self.playhead) }
        }
        guard !jobs.isEmpty else {
            commit()
            return
        }
        isProcessingAudio = true
        statusMessage = tr(working) + "…"
        Task { [weak self] in
            var failed: String?
            for job in jobs.values {
                let source = audioDir.appendingPathComponent(job.original)
                let destination = audioDir.appendingPathComponent(job.target)
                let peaksURL = peaksDir.appendingPathComponent(job.target + ".peaks")
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try ClipRenderer.render(source: source, destination: destination, job: job)
                        try? WaveformPeaks.compute(from: destination).write(to: peaksURL)
                    }.value
                } catch {
                    failed = error.localizedDescription
                }
            }
            guard let self else { return }
            self.isProcessingAudio = false
            self.statusMessage = nil
            if let failed {
                self.errorMessage = String(format: tr("No se pudo procesar el audio: %@"), "\(failed)")
            } else {
                commit()
            }
        }
    }

    // MARK: - Ideas para el arreglo (asistente)

    /// Panel "Ideas para el arreglo" abierto.
    var showIdeas = false
    private(set) var ideasAnalysis: SongAnalysis?
    private(set) var isAnalyzingIdeas = false
    /// Partes sumadas por el asistente (para pedir otra variante, escucharlas solas o quitarlas).
    private(set) var ideaTracks: [ArrangementPart: UUID] = [:]
    @ObservationIgnored private var ideaSeeds: [ArrangementPart: UInt64] = [:]

    enum IdeasRange: String, CaseIterable, Identifiable {
        case song, currentSection, timeSelection
        var id: String { rawValue }
    }

    /// Escucha la canción (MIDI y audio grabado) y arma el análisis: tonalidad, acordes, rítmica, instrumentos.
    func analyzeForIdeas() async {
        isAnalyzingIdeas = true
        let audio = await AudioHarmonyReader.read(project: project, projectURL: url)
        ideasAnalysis = SongAnalyzer.analyze(project, audioChroma: audio.chroma, audioOnsets: audio.onsets)
        isAnalyzingIdeas = false
        // Las pistas del asistente que ya no existen se olvidan.
        ideaTracks = ideaTracks.filter { project.trackIndex($0.value) != nil }
    }

    /// Compases donde se escribe la parte.
    func ideaBars(_ range: IdeasRange, analysis: SongAnalysis) -> Range<Int> {
        let spb = analysis.secondsPerBar
        switch range {
        case .song:
            return 0..<analysis.barCount
        case .currentSection:
            let bar = Int(editCursor / spb)
            return analysis.section(atBar: bar)?.bars ?? 0..<analysis.barCount
        case .timeSelection:
            guard hasTimeSelection else { return 0..<analysis.barCount }
            let a = Int((project.loop.start / spb).rounded(.down))
            let b = max(a + 1, Int((project.loop.end / spb).rounded(.up)))
            return max(0, a)..<min(analysis.barCount, b)
        }
    }

    /// Ítems MIDI de la parte, uno por sección (así se edita o se regenera cada parte de la canción por separado).
    private func ideaClips(_ part: ArrangementPart, analysis: SongAnalysis, bars: Range<Int>,
                           energy: ArrangementEnergy, seed: UInt64) -> [MIDIClip] {
        let spb = analysis.secondsPerBar
        var clips: [MIDIClip] = []
        for section in analysis.sections {
            let a = max(bars.lowerBound, section.bars.lowerBound), b = min(bars.upperBound, section.bars.upperBound)
            guard a < b else { continue }
            let notes = PartGenerator.generate(part, analysis: analysis, bars: a..<b, energy: energy, seed: seed)
            guard !notes.isEmpty else { continue }
            clips.append(MIDIClip(name: "\(part.displayName) · \(section.name)", start: Double(a) * spb,
                                  duration: Double(b - a) * spb, notes: notes))
        }
        return clips
    }

    /// Instrumento para la parte: el de Worship Sounds que le corresponde (si está instalado) o el de Apple.
    /// Suma la parte como una pista de instrumento nueva (o la reemplaza si ya estaba).
    func addIdea(_ part: ArrangementPart, range: IdeasRange, energy: ArrangementEnergy) async {
        guard let analysis = ideasAnalysis else { return }
        if let existing = ideaTracks[part], project.trackIndex(existing) != nil {
            regenerateIdea(part, range: range, energy: energy)
            return
        }
        let seed = UInt64.random(in: 1...UInt64.max / 2)
        let clips = ideaClips(part, analysis: analysis, bars: ideaBars(range, analysis: analysis), energy: energy, seed: seed)
        guard !clips.isEmpty else { return }
        let (instrument, program) = await instrumentAndProgram(preferred: part.preferredInstrument, gm: part.gmProgram)
        var trackID: UUID?
        edit { p in
            let track = p.addTrack(name: "IA · " + part.displayName, color: part.color, role: .instrument)
            guard let i = p.trackIndex(track.id) else { return }
            p.tracks[i].instrument = instrument
            p.tracks[i].midiProgram = program
            p.tracks[i].input = .off
            for clip in clips { p.addMIDIClip(clip, toTrack: track.id) }
            trackID = track.id
        }
        guard let trackID else { return }
        ideaTracks[part] = trackID
        ideaSeeds[part] = seed
        if instrument.name.contains("WorshipKeys"), let preset = part.startingSound {
            applyStartingSound(trackID: trackID, preset: preset)
        }
        selectedTrackID = trackID
        refreshLiveMIDI()
        statusMessage = String(format: tr("%@ agregado: escúchalo y edítalo como cualquier MIDI"), part.displayName)
        clearStatusSoon()
    }

    /// Otra variante de la parte (otra semilla) en el mismo lugar; lo de afuera del rango queda igual.
    func regenerateIdea(_ part: ArrangementPart, range: IdeasRange, energy: ArrangementEnergy) {
        guard let analysis = ideasAnalysis, let trackID = ideaTracks[part], project.trackIndex(trackID) != nil else { return }
        let bars = ideaBars(range, analysis: analysis)
        let spb = analysis.secondsPerBar
        let from = Double(bars.lowerBound) * spb, to = Double(bars.upperBound) * spb
        // Lo que hay ahora en ese tramo: la variante nueva tiene que ser distinta.
        func signature(_ clips: [MIDIClip]) -> [[Double]] {
            clips.map { c in c.notes.map { Double($0.pitch) * 1000 + (c.start + $0.start) } }
        }
        let current = signature(project.tracks.first { $0.id == trackID }?.midiClips
            .filter { $0.start >= from - 1e-6 && $0.start < to - 1e-6 } ?? [])
        var seed = ideaSeeds[part] ?? 1
        var clips: [MIDIClip] = []
        for _ in 0..<12 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            clips = ideaClips(part, analysis: analysis, bars: bars, energy: energy, seed: seed)
            if signature(clips) != current { break }
        }
        ideaSeeds[part] = seed
        edit { p in
            guard let i = p.trackIndex(trackID) else { return }
            p.tracks[i].midiClips.removeAll { $0.start >= from - 1e-6 && $0.start < to - 1e-6 }
            for clip in clips { p.addMIDIClip(clip, toTrack: trackID) }
        }
    }

    func removeIdea(_ part: ArrangementPart) {
        guard let id = ideaTracks[part] else { return }
        removeTrack(id)
        ideaTracks[part] = nil
    }

    /// Escuchar la parte sola (solo de la pista).
    func toggleIdeaSolo(_ part: ArrangementPart) {
        guard let id = ideaTracks[part] else { return }
        updateTrack(id) { $0.isSolo.toggle() }
    }

    func ideaTrack(_ part: ArrangementPart) -> Track? {
        ideaTracks[part].flatMap { id in project.tracks.first { $0.id == id } }
    }

    /// Cambia el tono del proyecto al que sugieren las notas.
    func adoptDetectedKey() {
        guard let key = ideasAnalysis?.detectedKey else { return }
        edit { $0.key = key.name }
        Task { await analyzeForIdeas() }
    }

    // MARK: - Canción completa desde cero

    /// Escribe la canción en este proyecto: tempo, tonalidad, secciones y una pista por parte (un ítem por sección).
    /// Devuelve cuándo terminó de escribir; los instrumentos se cargan después, sin trabar la app.
    func writeSong(_ plan: SongPlan, includeStrings: Bool, seed: UInt64, replacingEmptyTracks: Bool = false) async {
        var instruments: [SongPart: PluginRef] = [:]
        var programs: [SongPart: Int] = [:]
        for part in SongWriter.parts(includeStrings: includeStrings) {
            let choice = await instrumentAndProgram(preferred: part.preferredInstrument, gm: part.gmProgram)
            instruments[part] = choice.0
            programs[part] = choice.1
        }
        let sections = plan.songSections
        var created: [(UUID, SongPart)] = []
        edit { p in
            if replacingEmptyTracks {
                p.tracks.removeAll { $0.clips.isEmpty && $0.midiClips.isEmpty && $0.inserts.isEmpty }
            }
            p.bpm = plan.bpm
            p.beatsPerBar = plan.beatsPerBar
            p.key = plan.key.name
            p.sections = sections
            for part in SongWriter.parts(includeStrings: includeStrings) {
                let notes = SongWriter.notes(part, plan: plan, seed: seed)
                let track = p.addTrack(name: part.displayName, color: part.color, role: .instrument)
                guard let i = p.trackIndex(track.id) else { continue }
                p.tracks[i].instrument = instruments[part] ?? PluginCatalog.defaultInstrument
                p.tracks[i].midiProgram = programs[part]
                p.tracks[i].input = .off
                for section in sections {
                    let a = section.start, b = section.end
                    let inside = notes.filter { $0.start >= a - 1e-6 && $0.start < b - 1e-6 }
                        .map { n -> MIDINote in var m = n; m.start -= a; return m }
                    guard !inside.isEmpty else { continue }
                    p.addMIDIClip(MIDIClip(name: "\(part.displayName) · \(section.name)", start: a,
                                           duration: (b - a), notes: inside), toTrack: track.id)
                }
                created.append((track.id, part))
            }
        }
        selectedTrackID = created.first?.0
        refreshLiveMIDI()
        // Cada pista con un sonido que le queda (piano, pad, cuerdas…), en segundo plano.
        for (id, part) in created where instruments[part]?.name.contains("WorshipKeys") == true {
            if let preset = part.startingSound { applyStartingSound(trackID: id, preset: preset) }
        }
        if SongWriter.parts(includeStrings: includeStrings).contains(where: { $0.preferredInstrument == "WorshipKeys" })
            && !WorshipKeysLibrary.isAvailable {
            statusMessage = tr("WorshipKeys no encuentra su biblioteca de sonidos: melodía, piano, pad y cuerdas usan los sonidos de Apple.")
            clearStatusSoon()
        }
    }

    /// Instrumento para una parte y, si hace falta, su sonido General MIDI. WorshipKeys sin su biblioteca de sonidos
    /// queda mudo: ahí (o si el plugin no está instalado) se usa el instrumento de Apple con un sonido General MIDI.
    private func instrumentAndProgram(preferred name: String, gm: Int?) async -> (PluginRef, Int?) {
        func apple(_ program: Int?) -> (PluginRef, Int?) {
            var ref = PluginCatalog.defaultInstrument
            // Que la pista diga qué suena (flauta, pad, cuerdas…), no "Piano".
            if let program, let name = Self.generalMIDINames[program] { ref.name = "\(tr(name)) (Apple)" }
            return (ref, program)
        }
        if name == "WorshipKeys" && !WorshipKeysLibrary.isAvailable { return apple(gm) }
        let ref = await instrument(named: name)
        return ref.name == PluginCatalog.defaultInstrument.name ? apple(gm) : (ref, nil)
    }

    /// Nombres de los sonidos General MIDI que usa el asistente.
    static let generalMIDINames: [Int: String] = [
        0: "Piano", 11: "Vibráfono", 33: "Bajo eléctrico", 48: "Cuerdas", 73: "Flauta", 89: "Pad cálido",
    ]

    private func instrument(named name: String) async -> PluginRef {
        var list = PluginCatalog.cached(instruments: true) ?? []
        if list.isEmpty { list = await PluginCatalog.load(instruments: true) }
        let matches = list.filter { $0.name.localizedCaseInsensitiveContains(name) }
        return (matches.first(where: { $0.format == .audioUnit }) ?? matches.first)?.makeRef() ?? PluginCatalog.defaultInstrument
    }

    /// Cuando el instrumento de la pista termina de cargar, elige uno de sus sonidos de fábrica (si lo tiene).
    /// En WorshipKeys el pad integrado queda apagado: lo prende quien quiera.
    func applyStartingSound(trackID: UUID, preset: String) {
        Task { [weak self] in
            for _ in 0..<150 {
                guard let self else { return }
                if let unit = self.audio.strips[trackID]?.instrument?.unit {
                    let au = unit.auAudioUnit
                    if let factory = au.factoryPresets?.first(where: { $0.name.localizedCaseInsensitiveCompare(preset) == .orderedSame }) {
                        au.currentPreset = factory
                    }
                    if let pad = au.parameterTree?.allParameters.first(where: {
                        $0.identifier == "pad_on" || $0.displayName.caseInsensitiveCompare("Pad on") == .orderedSame
                    }) { pad.value = 0 }
                    self.pluginStateChanged()
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
        }
    }

    // MARK: - Orden de las pistas

    /// Sube (−1) o baja (+1) una pista, o la mueve varios lugares (arrastrando su cabecera).
    func moveTrack(_ id: UUID, by offset: Int) {
        guard offset != 0 else { return }
        edit { $0.moveTrack(id, by: offset) }
    }

    // MARK: - Automatización de volumen

    func updateEnvelope(_ trackID: UUID, undoable: Bool = true, _ change: (inout VolumeEnvelope) -> Void) {
        updateTrack(trackID, undoable: undoable) { change(&$0.volumeEnvelope) }
    }

    /// Muestra u oculta la línea de volumen sobre la pista (botón "A" de la cabecera).
    func toggleEnvelopeVisible(_ trackID: UUID) {
        updateEnvelope(trackID, undoable: false) { $0.isVisible.toggle() }
    }

    func duplicateSelection() {
        guard let id = selectedClipID else { return }
        var newID: UUID?
        edit { p in
            newID = p.midiClipLocation(id) != nil ? p.duplicateMIDIClip(id) : p.duplicateClip(id)
        }
        if let newID { selectedClipID = newID }
    }

    // MARK: - Editor MIDI (piano roll)

    /// Ítem MIDI abierto en el piano roll (doble clic en el ítem, como en REAPER).
    var editingMIDIClipID: UUID?

    func midiClip(_ id: UUID) -> (track: Track, clip: MIDIClip)? {
        guard let loc = project.midiClipLocation(id) else { return nil }
        return (project.tracks[loc.track], project.tracks[loc.track].midiClips[loc.clip])
    }

    func updateMIDIClip(_ id: UUID, undoable: Bool = true, _ change: (inout MIDIClip) -> Void) {
        edit(undoable: undoable) { p in
            guard let loc = p.midiClipLocation(id) else { return }
            change(&p.tracks[loc.track].midiClips[loc.clip])
        }
    }

    /// Crea un ítem MIDI vacío (4 compases) en una pista de instrumento y lo abre en el editor.
    func createMIDIClip(on trackID: UUID, at time: TimeInterval? = nil, bars: Int = 4) {
        guard let i = project.trackIndex(trackID), project.tracks[i].isInstrument else { return }
        let start = snapEnabled ? project.timeline.snap(time ?? editCursor, division: Double(project.beatsPerBar))
                                : (time ?? editCursor)
        let clip = MIDIClip(name: "\(project.tracks[i].name) · MIDI", start: max(0, start),
                            duration: project.timeline.secondsPerBar * Double(bars))
        edit { $0.addMIDIClip(clip, toTrack: trackID) }
        selectedTrackID = trackID
        openMIDIEditor(clip.id)
    }

    /// Abre el editor MIDI: ventana propia en Mac (se puede minimizar o cerrar y seguir con el audio), hoja en iPhone/iPad.
    func openMIDIEditor(_ clipID: UUID) {
        guard let loc = project.midiClipLocation(clipID) else { return }
        selectedClipID = clipID
        selectedTrackID = project.tracks[loc.track].id
        #if os(macOS)
        MIDIEditorWindowManager.shared.open(clipID: clipID, session: self)
        #else
        editingMIDIClipID = clipID
        #endif
    }

    func closeMIDIEditor(_ clipID: UUID) {
        #if os(macOS)
        MIDIEditorWindowManager.shared.close(clipID: clipID)
        #else
        if editingMIDIClipID == clipID { editingMIDIClipID = nil }
        #endif
    }

    /// Recorta o alarga un ítem MIDI desde su borde izquierdo; las notas no se mueven en la canción.
    func trimMIDIClipStart(_ id: UUID, to start: TimeInterval) {
        let minimum = project.timeline.secondsPerBeat / 4
        edit { $0.trimMIDIClipStart(id, to: start, minimumLength: minimum) }
    }

    /// Alarga o acorta un ítem MIDI desde su borde derecho (las notas que quedan fuera no suenan).
    func resizeMIDIClip(_ id: UUID, to duration: TimeInterval) {
        let minimum = project.timeline.secondsPerBeat / 4
        updateMIDIClip(id) { $0.duration = max(minimum, duration) }
    }

    // MARK: - Archivos MIDI (.mid)

    /// Exporta un ítem MIDI (desde su inicio) a un archivo .mid.
    func exportMIDI(clipID: UUID) {
        guard let notes = project.midiExportNotes(clipID: clipID), let clip = midiClip(clipID)?.clip else { return }
        saveMIDIFile(notes: notes, name: clip.name)
    }

    /// Exporta todos los ítems MIDI de una pista, en su posición desde el compás 1.
    func exportMIDI(trackID: UUID) {
        guard let notes = project.midiExportNotes(trackID: trackID),
              let i = project.trackIndex(trackID) else { return }
        saveMIDIFile(notes: notes, name: "\(project.name) – \(project.tracks[i].name)")
    }

    /// Exporta el ítem MIDI seleccionado o, si no hay, la pista seleccionada (menú Archivo).
    func exportSelectedMIDI() {
        if let id = selectedClipID, project.midiClipLocation(id) != nil {
            exportMIDI(clipID: id)
        } else if let id = selectedTrackID, let i = project.trackIndex(id), project.tracks[i].isInstrument {
            exportMIDI(trackID: id)
        } else {
            errorMessage = tr("Selecciona un ítem MIDI o una pista de instrumento para exportar.")
        }
    }

    /// Datos del archivo .mid con el tempo y el compás del proyecto.
    func midiFileData(notes: [MIDINote], name: String) -> Data {
        StandardMIDIFile.data(notes: notes, bpm: project.bpm, beatsPerBar: project.beatsPerBar, name: name)
    }

    private func saveMIDIFile(notes: [MIDINote], name: String) {
        guard !notes.isEmpty else {
            errorMessage = tr("No hay notas para exportar.")
            return
        }
        let data = midiFileData(notes: notes, name: name)
        let fileName = ProjectStore.safeFileName(name) + ".mid"
        let exportsDir = exportsFolder
        #if os(macOS)
        let panel = NSSavePanel()
        panel.title = "Exportar MIDI"
        panel.message = String(format: tr("El archivo .mid guarda el tempo (%@ BPM) y el compás de la canción."), "\(Int(project.bpm.rounded()))")
        panel.allowedContentTypes = [.midi]
        panel.nameFieldStringValue = fileName
        panel.directoryURL = exportsDir
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            try data.write(to: dest, options: .atomic)
            statusMessage = String(format: tr("MIDI exportado: %@"), "\(dest.lastPathComponent)")
            clearStatusSoon()
        } catch {
            errorMessage = String(format: tr("No se pudo exportar el MIDI: %@"), "\(error.localizedDescription)")
        }
        #else
        let dest = exportsDir.appendingPathComponent(fileName)
        do {
            try data.write(to: dest, options: .atomic)
            lastExportURL = dest
            statusMessage = String(format: tr("MIDI exportado: %@"), "\(dest.lastPathComponent)")
            clearStatusSoon()
        } catch {
            errorMessage = String(format: tr("No se pudo exportar el MIDI: %@"), "\(error.localizedDescription)")
        }
        #endif
    }

    private func clearStatusSoon() {
        let message = statusMessage
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            if self?.statusMessage == message { self?.statusMessage = nil }
        }
    }

    /// Importa archivos .mid: a la pista de instrumento indicada o seleccionada, o a una pista nueva por archivo.
    func importMIDI(urls: [URL], to trackID: UUID? = nil, at start: TimeInterval? = nil) {
        let position = start ?? editCursor
        for source in urls {
            let accessing = source.startAccessingSecurityScopedResource()
            defer { if accessing { source.stopAccessingSecurityScopedResource() } }
            do {
                let contents = try StandardMIDIFile.read(Data(contentsOf: source),
                                                         secondsPerBeat: project.timeline.secondsPerBeat)
                guard !contents.notes.isEmpty else {
                    errorMessage = String(format: tr("%@ no tiene notas."), "\(source.lastPathComponent)")
                    continue
                }
                let fileName = source.deletingPathExtension().lastPathComponent
                let name = contents.name ?? fileName
                // Largo: hasta la última nota, redondeado al compás.
                let bar = project.timeline.secondsPerBar
                let last = contents.notes.map(\.end).max() ?? bar
                let length = max(bar, (last / bar).rounded(.up) * bar)
                var target: UUID?
                if urls.count == 1, let id = trackID ?? selectedTrackID,
                   let i = project.trackIndex(id), project.tracks[i].isInstrument {
                    target = id
                }
                var clipID: UUID?
                edit { p in
                    let id: UUID
                    if let target {
                        id = target
                    } else {
                        let track = p.addTrack(name: fileName, role: .instrument)
                        if let i = p.trackIndex(track.id) {
                            p.tracks[i].instrument = PluginCatalog.defaultInstrument
                            p.tracks[i].input = .off
                        }
                        id = track.id
                    }
                    let clip = MIDIClip(name: name, start: max(0, position), duration: length, notes: contents.notes)
                    p.addMIDIClip(clip, toTrack: id)
                    clipID = clip.id
                    target = id
                }
                selectedTrackID = target
                selectedClipID = clipID
                if let bpm = contents.fileBPM, abs(bpm - project.bpm) > 0.5 {
                    statusMessage = String(format: tr("MIDI importado (el archivo estaba a %@ BPM; se adaptó a %@ BPM)"), "\(Int(bpm.rounded()))", "\(Int(project.bpm.rounded()))")
                } else {
                    statusMessage = String(format: tr("MIDI importado: %@ notas"), "\(contents.notes.count)")
                }
                clearStatusSoon()
            } catch {
                errorMessage = String(format: tr("No se pudo importar %@: %@"), "\(source.lastPathComponent)", "\(error.localizedDescription)")
            }
        }
        refreshLiveMIDI()
    }

    /// Importa audio y MIDI juntos (arrastrar archivos o ⌘I): cada archivo va por su lado.
    func importFiles(urls: [URL], to trackID: UUID? = nil, at start: TimeInterval? = nil) {
        let midi = urls.filter { ["mid", "midi", "smf", "kar"].contains($0.pathExtension.lowercased()) }
        let audio = urls.filter { !midi.contains($0) }
        if !midi.isEmpty { importMIDI(urls: midi, to: midi.count == 1 ? trackID : nil, at: start) }
        if !audio.isEmpty { importAudio(urls: audio, to: audio.count == 1 ? trackID : nil, at: start) }
    }

    // MARK: - Secciones

    func addSection(_ kind: SectionKind, bars: Int = 8) {
        edit { p in
            let count = p.sections.filter { $0.kind == kind }.count
            let section = p.addSection(kind, bars: bars)
            if count > 0, let i = p.sections.firstIndex(where: { $0.id == section.id }) {
                p.sections[i].name = "\(kind.displayName) \(count + 1)"
            }
        }
    }

    func jumpToNextSection() {
        if let s = project.nextSection(after: playhead) { seek(to: s.start) }
    }

    func jumpToPreviousSection() {
        if let s = project.previousSection(before: playhead) { seek(to: s.start) } else { seek(to: 0) }
    }

    // MARK: - Marcadores (M, 1–9)

    func insertMarker() {
        let time = isPlaying ? playhead : editCursor
        edit { $0.addMarker(at: time) }
    }

    func goToMarker(_ number: Int) {
        if let m = project.marker(number: number) { seek(to: m.time) }
    }

    func goToNextMarker() {
        if let t = project.nextStop(after: playhead) { seek(to: t) }
    }

    func goToPreviousMarker() {
        seek(to: project.previousStop(before: playhead) ?? 0)
    }

    // MARK: - Selección de tiempo (arrastrar en la regla; el loop la sigue)

    func setTimeSelection(_ a: TimeInterval, _ b: TimeInterval) {
        let start = max(0, min(a, b)), end = max(a, b)
        guard end - start > 0.01 else { return }
        edit(undoable: false) { p in
            p.loop.start = start
            p.loop.end = end
        }
    }

    func clearTimeSelection() {
        edit { p in
            p.loop = LoopRegion(start: 0, end: 0, isEnabled: false)
        }
    }

    var hasTimeSelection: Bool { project.loop.length > 0.01 }

    // MARK: - MIDI

    func handleMIDI(_ target: MIDITarget, value: Double) {
        func track(_ i: Int, _ change: (inout Track) -> Void) {
            guard project.tracks.indices.contains(i) else { return }
            updateTrack(project.tracks[i].id, undoable: false, change)
        }
        switch target {
        case .trackVolume(let i): track(i) { $0.volumeDB = (Fader.db(for: value) * 10).rounded() / 10 }
        case .trackPan(let i): track(i) { $0.pan = ((value * 2 - 1) * 100).rounded() / 100 }
        case .trackMute(let i): track(i) { $0.isMuted.toggle() }
        case .trackSolo(let i): track(i) { $0.isSolo.toggle() }
        case .trackArm(let i): track(i) { $0.isArmed.toggle() }
        case .masterVolume: edit(undoable: false) { $0.masterVolumeDB = (Fader.db(for: value) * 10).rounded() / 10 }
        case .playStop: togglePlay()
        case .record: toggleRecord()
        case .repeatToggle: toggleLoop()
        case .nextMarker: goToNextMarker()
        case .previousMarker: goToPreviousMarker()
        case .goToStart: returnToStart()
        }
    }

    func loopSection(_ id: UUID) {
        edit { $0.loopSection(id) }
        if let s = project.sections.first(where: { $0.id == id }) { seek(to: s.start) }
    }

    /// Repetir (tecla R en REAPER). Sin selección de tiempo, usa la sección actual.
    func toggleLoop() {
        edit { p in
            if !p.loop.isEnabled, p.loop.length < 0.1, let s = p.section(at: playhead) {
                p.loop = LoopRegion(start: s.start, end: s.end, isEnabled: true)
            } else {
                p.loop.isEnabled.toggle()
            }
        }
    }

    // MARK: - Vista

    func zoom(by factor: Double) {
        pixelsPerSecond = min(600, max(6, pixelsPerSecond * factor))
    }

    /// Líneas de la grilla también por encima de los clips (para ver el tempo sobre el audio).
    var gridOverItems: Bool = UserDefaults.standard.object(forKey: "editor.gridOverItems") as? Bool ?? true {
        didSet { UserDefaults.standard.set(gridOverItems, forKey: "editor.gridOverItems") }
    }

    /// Elige la grilla (nil = automática según el zoom). Se guarda en el proyecto, como en REAPER.
    func setGrid(_ division: Double?) {
        edit(undoable: false) { $0.gridDivision = division }
    }

    func toggleGridTriplet() {
        edit(undoable: false) { $0.gridTriplet.toggle() }
    }

    /// Ajusta a la grilla visible (más fina con más zoom) si el imán está prendido.
    func snap(_ time: TimeInterval) -> TimeInterval {
        guard snapEnabled else { return max(0, time) }
        return project.timeline.snap(time, division: project.gridCell(pixelsPerSecond: pixelsPerSecond))
    }

    /// Duración visible de la línea de tiempo (contenido + margen).
    var timelineLength: TimeInterval {
        // No depende del cursor de reproducción: así el arreglo no se redibuja en cada cuadro al sonar.
        max(project.contentEnd + 30, 180, editCursor + 20, playExtent)
    }
}
