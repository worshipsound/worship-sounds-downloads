#if DEBUG && os(macOS)
import AppKit
import AVFoundation
import WorshipDAWCore

/// Prueba automática de la app real (solo en compilaciones de desarrollo).
///
/// Se lanza con `-WorshipSelfTest <carpeta>`: crea un proyecto de prueba, maneja la interfaz como un usuario
/// (teclas enviadas a las ventanas, MIDI simulado como si viniera del controlador), revisa los resultados y escribe
/// `report.json`. En cada punto de control deja `checkpoint-*.json` con los números de ventana para capturarlas
/// desde afuera. El audio sale en silencio (master a −∞) y al final se borra el proyecto de prueba.
@MainActor
enum SelfTest {
    static func startIfRequested(app: AppModel) {
        guard let path = UserDefaults.standard.string(forKey: "WorshipSelfTest") else { return }
        NSLog("[SelfTest] inicio, salida en %@", path)
        // Si la app se cae durante la prueba, dejar la pila en el registro (los reportes de macOS se limitan).
        for fatal in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGTRAP] {
            signal(fatal) { sig in
                let stack = Thread.callStackSymbols.joined(separator: "\n")
                FileHandle.standardError.write("[SelfTest] CIERRE señal \(sig)\n\(stack)\n".data(using: .utf8)!)
                _exit(128 + sig)
            }
        }
        let out = URL(fileURLWithPath: path, isDirectory: true)
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            NSLog("[SelfTest] creando proyecto")
            let runner = Runner(app: app, out: out)
            await runner.run()
            runner.finish()
        }
    }

    @MainActor
    final class Runner {
        let app: AppModel
        let out: URL
        var results: [[String: Any]] = []
        var notes: [String] = []
        var checkpoint = 0

        init(app: AppModel, out: URL) {
            self.app = app
            self.out = out
        }

        // MARK: Utilidades

        func check(_ name: String, _ ok: Bool, _ detail: String = "") {
            results.append(["name": name, "ok": ok, "detail": detail])
            NSLog("[SelfTest] %@ %@ %@", ok ? "OK  " : "FAIL", name, detail)
        }

        func wait(_ seconds: Double) async {
            try? await Task.sleep(for: .seconds(seconds))
        }

        /// Espera hasta que se cumpla la condición (o se acabe el tiempo).
        func waitUntil(_ timeout: Double, _ condition: () -> Bool) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return condition()
        }

        /// Deja anotadas las ventanas visibles para que se capturen desde afuera, y espera a que se capturen.
        func snapshot(_ name: String) async {
            checkpoint += 1
            let windows = NSApp.windows.filter { $0.isVisible && $0.frame.width > 50 }.map { w -> [String: Any] in
                ["number": w.windowNumber, "title": w.title, "key": w.isKeyWindow,
                 "frame": [w.frame.origin.x, w.frame.origin.y, w.frame.width, w.frame.height]]
            }
            let info: [String: Any] = ["index": checkpoint, "name": name, "windows": windows]
            let url = out.appendingPathComponent(String(format: "checkpoint-%02d.json", checkpoint))
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
                try? data.write(to: url)
            }
            // Esperar el aviso de captura (o seguir a los 4 s).
            let done = out.appendingPathComponent(String(format: "captured-%02d", checkpoint))
            _ = await waitUntil(4) { FileManager.default.fileExists(atPath: done.path) }
        }

        /// Si otra app tomó el foco (alguien usando la Mac), recuperarlo antes de enviar teclas o clics.
        func ensureKey(_ window: NSWindow) async {
            guard !window.isKeyWindow else { return }
            _ = await waitUntil(3) {
                if !window.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    window.makeKeyAndOrderFront(nil)
                }
                return window.isKeyWindow
            }
        }

        func key(_ window: NSWindow, code: UInt16, _ chars: String, flags: NSEvent.ModifierFlags = []) async {
            await ensureKey(window)
            guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                               timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: window.windowNumber, context: nil, characters: chars,
                                               charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) else { return }
            NSApp.postEvent(event, atStart: false)
            await wait(0.25)
        }

        /// Clic del mouse en un punto de la ventana (coordenadas de la ventana, origen abajo a la izquierda).
        func click(_ window: NSWindow, at point: NSPoint) async {
            await ensureKey(window)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                                     windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1) else { continue }
                NSApp.postEvent(event, atStart: false)
                await wait(0.08)
            }
            await wait(0.3)
        }

        /// Doble clic rápido (dos clics en menos de 0,35 s).
        func doubleClick(_ window: NSWindow, at point: NSPoint) async {
            await ensureKey(window)
            for clickCount in [1, 2] {
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                         timestamp: ProcessInfo.processInfo.systemUptime,
                                                         windowNumber: window.windowNumber, context: nil,
                                                         eventNumber: 0, clickCount: clickCount, pressure: 1) else { continue }
                    NSApp.postEvent(event, atStart: false)
                    await wait(0.03)
                }
                await wait(0.06)
            }
            await wait(0.4)
        }

        /// Toca una nota en el "controlador" (entra por el mismo camino que el MIDI real).
        func play(_ pitch: UInt8, velocity: UInt8 = 100, length: Double) async {
            LiveMIDIRouter.shared.handle(RawMIDI(status: 0x90, data1: pitch, data2: velocity), hostTime: mach_absolute_time())
            await wait(length)
            LiveMIDIRouter.shared.handle(RawMIDI(status: 0x80, data1: pitch, data2: 0), hostTime: mach_absolute_time())
        }

        var mainWindow: NSWindow? {
            NSApp.windows.first { $0.isVisible && !MIDIEditorWindowManager.shared.isEditorWindow($0)
                && !PluginWindowManager.shared.isPluginWindow($0) && $0.frame.width > 600 }
        }

        // MARK: Escenario

        func run() async {
            NSApp.activate(ignoringOtherApps: true)
            let previousCountIn = app.audioSettings.countInBars
            app.audioSettings.countInBars = 1
            defer { app.audioSettings.countInBars = previousCountIn }

            app.create(name: "Prueba automática DAW", template: .acoustic, bpm: 96, key: "D", beatsPerBar: 4)
            guard let session = app.session else {
                check("Crear proyecto", false, "no se abrió la sesión")
                return
            }
            check("Crear proyecto", true, "\(session.project.tracks.count) pistas")
            session.edit(undoable: false) { $0.masterVolumeDB = Decibels.silence }   // pruebas en silencio
            await wait(1)
            // Solo una parte (para depurar): -WorshipSelfTestOnly monitoring
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "monitoring" {
                let effects = await PluginCatalog.load(instruments: false)
                if let rack = effects.first(where: { $0.name.localizedCaseInsensitiveContains("Vocal Rack") && $0.format == .audioUnit }),
                   let track = session.project.tracks.first(where: { !$0.isInstrument }) {
                    session.pick(rack, for: PluginPickerRequest(trackID: track.id, kind: .effects))
                    await wait(3)
                    PluginWindowManager.shared.closeAll()
                }
                await testMonitoring(session)
                return
            }
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "song" {
                mainWindow?.setFrame(NSRect(x: 60, y: 80, width: 1360, height: 860), display: true)
                await testAISong()
                return
            }
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "ideas" {
                mainWindow?.setFrame(NSRect(x: 60, y: 80, width: 1360, height: 860), display: true)
                await wait(0.5)
                await testPluginSafety(session)
                await testIdeas(session)
                return
            }
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "plugins" {
                mainWindow?.setFrame(NSRect(x: 60, y: 80, width: 1360, height: 860), display: true)
                await wait(0.5)
                await testPluginWindows(session)
                return
            }
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "editing" {
                mainWindow?.setFrame(NSRect(x: 60, y: 80, width: 1360, height: 860), display: true)
                await wait(0.5)
                await testEditing(session)
                return
            }
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "exports" {
                await testExports(session)
                return
            }
            if UserDefaults.standard.string(forKey: "WorshipSelfTestOnly") == "showcase" {
                await showcase(session)
                return
            }
            if let w = mainWindow {
                w.setFrame(NSRect(x: 60, y: 80, width: 1360, height: 860), display: true)
            }
            await snapshot("proyecto-nuevo")

            // 1. Pista de instrumento: abre el navegador de instrumentos.
            session.addTrack(role: .instrument)
            guard let instID = session.selectedTrackID,
                  let ti = session.project.trackIndex(instID), session.project.tracks[ti].isInstrument else {
                check("Crear pista de instrumento", false)
                return
            }
            check("Crear pista de instrumento", true, session.project.tracks[ti].name)
            check("Se ofrece elegir instrumento", session.pluginPicker?.kind == .instruments)
            await wait(1.2)
            await snapshot("navegador-instrumentos")
            session.pluginPicker = nil
            let loaded = await waitUntil(10) { session.audio.pluginUnit(trackID: instID, pluginID: session.project.tracks[ti].instrument!.id) != nil }
            check("Instrumento por defecto cargado", loaded, session.project.tracks[ti].instrument?.name ?? "")

            // 2. Grabar MIDI: las notas tienen que verse mientras se graba.
            session.updateTrack(instID) { $0.isArmed = true }
            session.seek(to: session.project.timeline.secondsPerBar * 2)
            session.startRecording()
            let countInDone = await waitUntil(8) { session.isRecording && session.playhead >= session.editCursor + 0.05 }
            check("Grabación arrancó (con cuenta previa)", countInDone, String(format: "cursor %.2f", session.playhead))
            await play(60, length: 0.35)
            await play(64, length: 0.35)
            LiveMIDIRouter.shared.handle(RawMIDI(status: 0x90, data1: 67, data2: 90), hostTime: mach_absolute_time())
            await wait(0.5)   // la nota 67 sigue apretada
            let live = session.liveRecording
            check("Notas visibles mientras se graba", (live?.notes.count ?? 0) >= 3,
                  "\(live?.notes.count ?? 0) notas en vivo")
            await snapshot("grabando-midi")
            LiveMIDIRouter.shared.handle(RawMIDI(status: 0x80, data1: 67, data2: 0), hostTime: mach_absolute_time())
            await wait(0.3)
            session.stop()
            await wait(0.3)
            let clips = session.project.tracks[session.project.trackIndex(instID)!].midiClips
            check("Toma MIDI creada al detener", clips.count == 1 && (clips.first?.notes.count ?? 0) == 3,
                  "\(clips.count) ítems, \(clips.first?.notes.count ?? 0) notas")
            check("Sin vista previa después de grabar", session.liveRecording == nil)
            guard let clip = clips.first else { return }
            let pitchesBefore = clip.notes.map(\.pitch).sorted()

            // 3. Editor MIDI en ventana propia.
            session.openMIDIEditor(clip.id)
            await wait(0.8)
            guard let editor = MIDIEditorWindowManager.shared.controller(for: clip.id) else {
                check("Editor MIDI en ventana", false)
                return
            }
            let w = editor.window
            check("Editor MIDI en ventana propia", w.isVisible && w.styleMask.contains(.miniaturizable)
                  && w.styleMask.contains(.closable) && w.styleMask.contains(.resizable),
                  "\(Int(w.frame.width))×\(Int(w.frame.height))")
            // Si otra app está al frente, recuperar el foco antes de probar el teclado.
            let focused = await waitUntil(6) {
                if !w.isKeyWindow {
                    NSApp.activate(ignoringOtherApps: true)
                    w.makeKeyAndOrderFront(nil)
                }
                return w.isKeyWindow
            }
            check("Editor MIDI con el foco", focused)
            await snapshot("editor-midi")

            // ↑ sin selección: transpone todas las notas.
            await key(w, code: 126, "\u{F700}")
            var pitches = session.midiClip(clip.id)?.clip.notes.map(\.pitch).sorted() ?? []
            check("↑ transpone todas (sin selección)", pitches == pitchesBefore.map { $0 + 1 }, "\(pitchesBefore) → \(pitches)")
            await key(w, code: 125, "\u{F701}", flags: .shift)
            pitches = session.midiClip(clip.id)?.clip.notes.map(\.pitch).sorted() ?? []
            check("⇧↓ baja una octava", pitches == pitchesBefore.map { $0 - 11 }, "\(pitches)")
            editor.state.transpose(11)

            // Q: cuantizar a la grilla (semicorcheas).
            await key(w, code: 12, "q")
            let grid = editor.state.gridSeconds
            let quantized = session.midiClip(clip.id).map { located in
                located.clip.notes.allSatisfy { n in
                    let abs = located.clip.start + n.start
                    return Swift.abs((abs / grid).rounded() * grid - abs) < 0.002
                }
            } ?? false
            let starts = session.midiClip(clip.id).map { located in
                located.clip.notes.map { String(format: "%.4f", (located.clip.start + $0.start) / grid) }.joined(separator: ", ")
            } ?? ""
            check("Q cuantiza todas las notas", quantized, "posiciones en semicorcheas: \(starts); ventana activa: \(w.isKeyWindow)")

            // ⌘D dentro del editor no duplica el ítem del arreglo.
            let itemCount = session.project.tracks[session.project.trackIndex(instID)!].midiClips.count
            await key(w, code: 2, "d", flags: .command)
            check("⌘D en el editor no duplica el ítem", session.project.tracks[session.project.trackIndex(instID)!].midiClips.count == itemCount)

            // ⌘A + ⌫ borra todas; ⌘Z las devuelve.
            await key(w, code: 0, "a", flags: .command)
            check("⌘A selecciona todas", editor.state.selection.count == 3, "\(editor.state.selection.count)")
            await key(w, code: 51, "\u{7F}")
            check("⌫ borra las seleccionadas", session.midiClip(clip.id)?.clip.notes.isEmpty == true)
            session.undo()
            check("Deshacer devuelve las notas", session.midiClip(clip.id)?.clip.notes.count == 3)

            // Clic en la regla del editor: coloca el cursor; Espacio reproduce desde ahí.
            let content = w.contentLayoutRect
            let clickPoint = NSPoint(x: content.minX + PianoRollView.keyW + 150, y: content.maxY - 92)
            await click(w, at: clickPoint)
            let clipStart = session.midiClip(clip.id)?.clip.start ?? 0
            let expected = ((clipStart + 150 / editor.state.pps) / editor.state.gridSeconds).rounded() * editor.state.gridSeconds
            check("Clic en la regla coloca el cursor", Swift.abs(session.editCursor - expected) < 0.2,
                  String(format: "cursor %.3f s (esperado ≈ %.3f, inicio del ítem %.3f)", session.editCursor, expected, clipStart))
            await snapshot("editor-cursor-colocado")
            let cursor = session.editCursor
            await key(w, code: 49, " ")
            await wait(0.4)
            let playhead = session.playhead
            check("Espacio reproduce desde el cursor", session.isPlaying && playhead >= cursor - 0.01 && playhead < cursor + 1.5,
                  String(format: "sonando %@, cursor de reproducción %.3f", session.isPlaying ? "sí" : "no", playhead))
            await key(w, code: 49, " ")
            check("Al detener vuelve al cursor", !session.isPlaying && Swift.abs(session.playhead - cursor) < 0.001)

            // Doble clic en un espacio vacío crea una nota; doble clic sobre ella la borra.
            let gridPoint = NSPoint(x: content.minX + PianoRollView.keyW + 700, y: content.minY + 200)
            let notesBefore = session.midiClip(clip.id)?.clip.notes.count ?? 0
            await doubleClick(w, at: gridPoint)
            let notesAfter = session.midiClip(clip.id)?.clip.notes.count ?? 0
            check("Doble clic en vacío crea una nota", notesAfter == notesBefore + 1, "\(notesBefore) → \(notesAfter)")
            await snapshot("editor-nota-creada")
            await wait(0.5)
            await doubleClick(w, at: gridPoint)
            let notesFinal = session.midiClip(clip.id)?.clip.notes.count ?? 0
            check("Doble clic sobre la nota la borra", notesFinal == notesBefore, "\(notesAfter) → \(notesFinal)")

            // Minimizar y volver; la ventana principal sigue usable.
            w.miniaturize(nil)
            let minimized = await waitUntil(3) { w.isMiniaturized }
            check("Minimizar el editor MIDI", minimized)
            await snapshot("editor-minimizado")
            w.deminiaturize(nil)
            _ = await waitUntil(3) { !w.isMiniaturized }

            // 4. Exportar e importar .mid.
            let notes = session.project.midiExportNotes(clipID: clip.id) ?? []
            let data = session.midiFileData(notes: notes, name: clip.name)
            let midURL = out.appendingPathComponent("prueba.mid")
            try? data.write(to: midURL)
            let parsed = try? StandardMIDIFile.read(data, secondsPerBeat: session.project.timeline.secondsPerBeat)
            check("Exportar MIDI (.mid válido)", parsed?.notes.count == 3 && Swift.abs((parsed?.fileBPM ?? 0) - 96) < 0.1,
                  "\(data.count) bytes, \(parsed?.notes.count ?? 0) notas, \(Int(parsed?.fileBPM ?? 0)) BPM")
            if let typeOut = Process.run("/usr/bin/file", [midURL.path]) { notes_append(typeOut) }
            let tracksBefore = session.project.tracks.count
            session.selectedTrackID = session.project.tracks.first { !$0.isInstrument }?.id
            session.importMIDI(urls: [midURL], at: 0)
            let imported = session.project.tracks.count == tracksBefore + 1
                && session.project.tracks.last?.midiClips.first?.notes.count == 3
            check("Importar .mid crea pista de instrumento", imported, session.statusMessage ?? "")

            // Captura con una nota seleccionada para ver la barra de edición.
            editor.state.selection = Set(session.midiClip(clip.id)?.clip.notes.prefix(1).map(\.id) ?? [])
            await wait(0.3)
            await snapshot("editor-midi-seleccion")

            // Cerrar el editor con el botón de la ventana.
            w.performClose(nil)
            let closed = await waitUntil(2) { MIDIEditorWindowManager.shared.controller(for: clip.id) == nil }
            check("Cerrar el editor MIDI", closed)

            // Recortar el principio del ítem: la primera nota queda afuera y las demás no se mueven.
            if let located = session.midiClip(clip.id), let second = located.clip.notes.sorted(by: { $0.start < $1.start }).dropFirst().first {
                let secondAt = located.clip.start + second.start
                let cut = located.clip.start + second.start - 0.01
                session.trimMIDIClipStart(clip.id, to: cut)
                let after = session.midiClip(clip.id)?.clip
                let kept = after?.notes.first { $0.pitch == second.pitch }
                check("Recortar el principio del ítem MIDI",
                      after.map { Swift.abs($0.start - cut) < 1e-6 && $0.notes.count == located.clip.notes.count - 1 } == true
                          && kept.map { Swift.abs((after?.start ?? 0) + $0.start - secondAt) < 1e-6 } == true,
                      String(format: "inicio %.3f → %.3f, %d → %d notas", located.clip.start, after?.start ?? 0,
                             located.clip.notes.count, after?.notes.count ?? 0))
                session.undo()
            }

            // 5. Alargar el ítem MIDI desde el borde.
            let before = session.midiClip(clip.id)?.clip.duration ?? 0
            session.resizeMIDIClip(clip.id, to: before + session.project.timeline.secondsPerBar)
            check("Alargar ítem MIDI", Swift.abs((session.midiClip(clip.id)?.clip.duration ?? 0) - before - session.project.timeline.secondsPerBar) < 1e-6)

            // 6. Ventana de plugin: instrumento y un plugin Worship Sounds.
            if let ref = session.project.tracks[session.project.trackIndex(instID)!].instrument {
                session.openPlugin(ref, trackID: instID)
                let ok = await waitUntil(10) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
                let pw = PluginWindowManager.shared.controller(for: ref.id)
                check("Ventana del instrumento", ok && pw?.pluginView != nil,
                      pw.map { "\(Int($0.window.contentLayoutRect.width))×\(Int($0.window.contentLayoutRect.height))" } ?? "")
                await snapshot("plugin-instrumento")
                pw?.close()
            }
            let effects = await PluginCatalog.load(instruments: false)
            if let rack = effects.first(where: { $0.name.localizedCaseInsensitiveContains("Vocal Rack") }) ?? effects.first(where: \.isWorshipSounds),
               let audioTrack = session.project.tracks.first(where: { !$0.isInstrument }) {
                session.pick(rack, for: PluginPickerRequest(trackID: audioTrack.id, kind: .effects))
                guard let ref = session.project.tracks.first(where: { $0.id == audioTrack.id })?.inserts.last else { return }
                let ok = await waitUntil(15) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
                await wait(1)
                if let pw = PluginWindowManager.shared.controller(for: ref.id), let view = pw.pluginView {
                    let content = pw.window.contentLayoutRect.size
                    let fits = content.width + 1 >= view.frame.width && content.height + 1 >= view.frame.height
                    let screen = pw.window.screen?.visibleFrame.size ?? .zero
                    check("Ventana de \(rack.name) muestra el plugin completo", ok && (fits || view.frame.height > screen.height),
                          "plugin \(Int(view.frame.width))×\(Int(view.frame.height)), ventana \(Int(content.width))×\(Int(content.height))")
                    await snapshot("plugin-worship")
                    pw.close()
                } else {
                    check("Ventana de \(rack.name)", false, "no cargó")
                }
            } else {
                notes_append("No se encontró un plugin Worship Sounds de efecto")
            }

            // 7. Envíos (pista de envío con reverb) y plugins en el master.
            await testRouting(session)

            // 7b. Escucharse con los plugins (auriculares de la pista).
            await testMonitoring(session)

            // 7c. Tempo: ajustar todo (MIDI, secciones, audio estirado) o solo la grilla; posición para los plugins.
            await testTempo(session)

            // 8. VST3: instrumento y efecto reales, sonido, ventanas, estado y exportación.
            await testVST3(session)

            // 8a. Plugins que se caen fuera del hilo principal, WorshipKeys sin pad, protección contra cierres.
            await testPluginSafety(session)

            // 8a. Ideas para el arreglo: analizar y sumar partes MIDI.
            await testIdeas(session)

            // 8b. Edición como REAPER: S, copiar/pegar, reversa, mono, orden de pistas y automatización de volumen.
            await testEditing(session)

            // 8. Mezclador con muchas pistas: el arreglo y la barra de transporte tienen que seguir a la vista.
            for _ in 0..<8 { session.addTrack() }
            NotificationCenter.default.post(name: .worshipToggleMixer, object: nil)
            await wait(1)
            await snapshot("mezclador")
            if let w = mainWindow {
                // Con muchos canales: la rueda del mouse corre el mezclador a los lados; ⌥ + rueda hace zoom.
                let area = MixerView.lastArea
                let before = MixerView.lastGeometry
                await wheel(w, at: NSPoint(x: area.midX, y: area.midY), lines: -6)
                await wait(0.3)
                let after = MixerView.lastGeometry
                check("Mezclador con muchos canales: la rueda lo corre a los lados",
                      before.content > before.viewport && after.offset > before.offset + 20,
                      String(format: "canales %.0f px, visibles %.0f px; posición %.0f → %.0f", before.content, before.viewport, before.offset, after.offset))
                let zoomBefore = UserDefaults.standard.double(forKey: "mixer.zoom")
                await wheel(w, at: NSPoint(x: area.midX, y: area.midY), lines: -3, flags: .maskAlternate)
                await wait(0.3)
                let zoomAfter = UserDefaults.standard.double(forKey: "mixer.zoom")
                await snapshot("mezclador-alejado")
                check("⌥ + rueda aleja el mezclador (más canales a la vista)",
                      zoomAfter < (zoomBefore == 0 ? 1 : zoomBefore) && MixerView.lastGeometry.content < before.content,
                      String(format: "zoom %.2f → %.2f", zoomBefore == 0 ? 1 : zoomBefore, zoomAfter))
                UserDefaults.standard.set(1.0, forKey: "mixer.zoom")
            }
            NotificationCenter.default.post(name: .worshipToggleMixer, object: nil)

            // 8. Guardar y volver a abrir: todo queda en el archivo.
            let url = session.url
            session.saveNow()
            let reloaded = try? ProjectStore.load(from: url)
            check("Guardar y releer el proyecto", reloaded?.tracks.count == session.project.tracks.count
                  && reloaded?.tracks.contains { $0.midiClips.contains { $0.id == clip.id } } == true)

            // 9. Canción completa desde cero (al final: reemplaza el proyecto de prueba).
            await testAISong()
        }

        /// Toca tres notas en la pista seleccionada y devuelve el pico del medidor de `meterID`.
        func playAndMeasure(_ session: Session, meterID: UUID) async -> Float {
            var peak: Float = 0
            _ = session.audio.meters.read(meterID)
            for pitch: UInt8 in [60, 64, 67] {
                LiveMIDIRouter.shared.handle(RawMIDI(status: 0x90, data1: pitch, data2: 110), hostTime: mach_absolute_time())
                for _ in 0..<6 {
                    await wait(0.05)
                    peak = max(peak, session.audio.meters.read(meterID))
                }
                LiveMIDIRouter.shared.handle(RawMIDI(status: 0x80, data1: pitch, data2: 0), hostTime: mach_absolute_time())
            }
            await wait(0.6)   // que caiga la cola de la reverb antes de la próxima medición
            return peak
        }

        /// Exporta la mezcla (render sin conexión, no suena por los parlantes) y devuelve su pico.
        func exportPeak(_ session: Session) async -> Float {
            session.lastExportURL = nil
            session.exportMix()
            guard await waitUntil(120, { session.exportProgress == nil && session.lastExportURL != nil }),
                  let url = session.lastExportURL, let file = try? AVAudioFile(forReading: url),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return 0 }
            try? file.read(into: buffer)
            var peak: Float = 0
            if let data = buffer.floatChannelData {
                for c in 0..<Int(buffer.format.channelCount) {
                    for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[c][i])) }
                }
            }
            try? FileManager.default.removeItem(at: url)
            return peak
        }

        /// Exporta la mezcla y devuelve el nivel (RMS) de cada canal: [izquierdo, derecho].
        func exportChannelLevels(_ session: Session) async -> [Float] {
            session.lastExportURL = nil
            session.exportMix()
            guard await waitUntil(120, { session.exportProgress == nil && session.lastExportURL != nil }),
                  let url = session.lastExportURL, let file = try? AVAudioFile(forReading: url),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
            try? file.read(into: buffer)
            defer { try? FileManager.default.removeItem(at: url) }
            guard let data = buffer.floatChannelData else { return [] }
            return (0..<Int(buffer.format.channelCount)).map { c in
                var sum: Float = 0
                for i in 0..<Int(buffer.frameLength) { sum += data[c][i] * data[c][i] }
                return (sum / Float(max(1, buffer.frameLength))).squareRoot()
            }
        }

        /// Escribe un audio de prueba (estéreo) con `sample(canal, segundo)`.
        func writeTestAudio(_ name: String, seconds: Double, rate: Double, _ sample: (Int, Double) -> Float) -> URL {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            let frames = AVAudioFrameCount(rate * seconds)
            let url = out.appendingPathComponent(name)
            if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) {
                buffer.frameLength = frames
                for c in 0..<2 {
                    let d = buffer.floatChannelData![c]
                    for i in 0..<Int(frames) { d[i] = sample(c, Double(i) / rate) }
                }
                try? FileManager.default.removeItem(at: url)
                if let file = try? AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) {
                    try? file.write(from: buffer)
                }
            }
            return url
        }

        /// Nivel (RMS) de cada canal de un tramo del archivo de un clip, en segundos del archivo.
        func levels(_ session: Session, file: String, from: Double, to: Double) -> [Float] {
            let url = ProjectStore.audioDirectory(of: session.url).appendingPathComponent(file)
            guard let f = try? AVAudioFile(forReading: url) else { return [] }
            let rate = f.processingFormat.sampleRate
            let start = AVAudioFramePosition(max(0, from) * rate)
            let count = AVAudioFrameCount(max(1, min(Double(f.length - start), (to - from) * rate)))
            guard let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count) else { return [] }
            f.framePosition = start
            try? f.read(into: buffer, frameCount: count)
            guard let data = buffer.floatChannelData else { return [] }
            return (0..<Int(buffer.format.channelCount)).map { c in
                var sum: Float = 0
                for i in 0..<Int(buffer.frameLength) { sum += data[c][i] * data[c][i] }
                return (sum / Float(max(1, buffer.frameLength))).squareRoot()
            }
        }

        /// Pico de un tramo (segundos) de un archivo exportado.
        func peak(of url: URL, from: Double, to: Double) -> Float {
            guard let f = try? AVAudioFile(forReading: url) else { return -1 }
            let rate = f.processingFormat.sampleRate
            let start = AVAudioFramePosition(from * rate)
            let count = AVAudioFrameCount((to - from) * rate)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: count) else { return -1 }
            f.framePosition = start
            try? f.read(into: buffer, frameCount: count)
            var peak: Float = 0
            if let data = buffer.floatChannelData {
                for c in 0..<Int(buffer.format.channelCount) {
                    for i in 0..<Int(buffer.frameLength) { peak = max(peak, abs(data[c][i])) }
                }
            }
            return peak
        }

        /// Todo el audio de un archivo: [canal][muestra].
        func samples(_ url: URL) -> [[Float]] {
            guard let f = try? AVAudioFile(forReading: url),
                  let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
                  (try? f.read(into: b)) != nil, let d = b.floatChannelData else { return [] }
            return (0..<Int(b.format.channelCount)).map { Array(UnsafeBufferPointer(start: d[$0], count: Int(b.frameLength))) }
        }

        func exportAndWait(_ session: Session, _ kind: Session.ExportKind) async -> URL? {
            session.lastExportURL = nil
            session.export(kind)
            guard await waitUntil(180, { session.exportProgress == nil && session.lastExportURL != nil }) else { return nil }
            return session.lastExportURL
        }

        /// Exportar: mezcla WAV y MP3, MIDI de cada pista por separado y multipistas, en la carpeta del proyecto.
        func testExports(_ session: Session) async {
            if session.isPlaying { session.stop() }
            let rate = session.audio.format.sampleRate
            session.edit(undoable: false) { p in
                p.masterVolumeDB = 0
                p.tracks.removeAll()   // sin las pistas de la plantilla: canción corta, solo lo de la prueba
            }
            // Dos tonos (A 220 Hz, B 330 Hz), 3 s; A envía a una pista de envío con la reverb de Apple.
            var ids: [UUID] = []
            for (name, freq) in [("tono-a.caf", 220.0), ("tono-b.caf", 330.0)] {
                let file = writeTestAudio(name, seconds: 3, rate: rate) { _, t in 0.25 * sin(Float(t * 2 * .pi * freq)) }
                session.addTrack()
                guard let id = session.selectedTrackID else { return }
                session.importAudio(urls: [file], to: id, at: 0)
                _ = await waitUntil(15) { session.project.tracks.first { $0.id == id }?.clips.isEmpty == false }
                ids.append(id)
            }
            guard ids.count == 2, let busID = session.createSendTrack(from: ids[0]) else {
                check("Exportar: preparar pistas", false)
                return
            }
            session.pluginPicker = nil
            check("Envío nuevo nace a −12 dB", abs((session.project.send(from: ids[0], to: busID)?.volumeDB ?? 0) - TrackSend.defaultVolumeDB) < 0.01)
            let effects = await PluginCatalog.load(instruments: false).filter { $0.manufacturerName == "Apple" }
            if let reverb = effects.first(where: { $0.name.localizedCaseInsensitiveContains("Reverb") }) {
                session.pick(reverb, for: PluginPickerRequest(trackID: busID, kind: .effects))
                if let ref = session.project.tracks.first(where: { $0.id == busID })?.inserts.last {
                    let loaded = await waitUntil(10) { session.audio.pluginUnit(trackID: busID, pluginID: ref.id) != nil }
                    PluginWindowManager.shared.controller(for: ref.id)?.close()
                    let all = session.audio.pluginUnit(trackID: busID, pluginID: ref.id)?.auAudioUnit.parameterTree?.allParameters ?? []
                    let mix = all.first { PluginCatalog.wetDryRole(of: $0) == .mix }
                    check("Reverb en la pista de envío arranca 100 % efecto", loaded && mix != nil && mix?.value == mix?.maxValue,
                          mix.map { "\($0.displayName) \($0.value) de \($0.maxValue)" } ?? "sin perilla")
                }
            }
            session.addTrack(role: .instrument)
            guard let midiID = session.selectedTrackID else { return }
            let notes = [60, 64, 67].enumerated().map { MIDINote(pitch: $1, velocity: 100, start: Double($0) * 0.5, duration: 0.4) }
            session.edit { $0.addMIDIClip(MIDIClip(name: "notas", start: 0, duration: 2, notes: notes), toTrack: midiID) }
            await wait(0.5)

            let folder = session.exportsFolder
            check("Carpeta propia del proyecto", folder.deletingLastPathComponent().lastPathComponent == "Exportaciones"
                  && folder.lastPathComponent == session.url.deletingPathExtension().lastPathComponent, folder.path)

            // Mezcla WAV.
            guard let wav = await exportAndWait(session, .wav) else { check("Exportar mezcla WAV", false); return }
            let mix = samples(wav)
            let mixPeak = mix.flatMap { $0 }.map(abs).max() ?? 0
            check("Exportar mezcla WAV", wav.pathExtension == "wav" && wav.deletingLastPathComponent() == folder && mixPeak > 0.1 && mixPeak < 1,
                  String(format: "%@ pico %.3f", wav.lastPathComponent, mixPeak))

            // Mezcla MP3: mismo largo y nivel parecido.
            if let mp3 = await exportAndWait(session, .mp3) {
                let decoded = samples(mp3)
                let mp3Peak = decoded.flatMap { $0 }.map(abs).max() ?? 0
                let mixSeconds = Double(mix.first?.count ?? 0) / rate
                let mp3Seconds = Double(decoded.first?.count ?? 0) / ((try? AVAudioFile(forReading: mp3))?.processingFormat.sampleRate ?? rate)
                let bytes = (try? FileManager.default.attributesOfItem(atPath: mp3.path)[.size] as? Int) ?? 0
                check("Exportar mezcla MP3", mp3.pathExtension == "mp3" && mp3.deletingLastPathComponent() == folder
                      && abs(mp3Seconds - mixSeconds) < 0.1 && abs(mp3Peak - mixPeak) < 0.1 * mixPeak + 0.02,
                      String(format: "%d KB, %.2f s (WAV %.2f s), pico %.3f", bytes / 1024, mp3Seconds, mixSeconds, mp3Peak))
            } else {
                check("Exportar mezcla MP3", false, session.errorMessage ?? "sin archivo")
                session.errorMessage = nil
            }

            // MIDI por separado: un .mid por pista con notas.
            if let midiFolder = await exportAndWait(session, .midi) {
                let files = (try? FileManager.default.contentsOfDirectory(atPath: midiFolder.path))?.filter { $0.hasSuffix(".mid") } ?? []
                let withNotes = session.project.tracks.filter { !(session.project.midiExportNotes(trackID: $0.id) ?? []).isEmpty }.count
                check("Exportar MIDI por separado", files.count == withNotes && withNotes > 0 && midiFolder.deletingLastPathComponent() == folder,
                      "\(files.count) archivo(s): \(files.joined(separator: ", "))")
            } else {
                check("Exportar MIDI por separado", false)
            }

            // Multipistas: una por pista, mismo largo; tono A + tono B + envío ≈ la mezcla.
            guard let stems = await exportAndWait(session, .stems) else { check("Exportar multipistas", false); return }
            let names = ((try? FileManager.default.contentsOfDirectory(atPath: stems.path)) ?? []).filter { $0.hasSuffix(".wav") }.sorted()
            let expected = session.stemTracks
            check("Multipistas: un WAV por pista", names.count == expected.count && stems.deletingLastPathComponent() == folder,
                  names.joined(separator: ", "))
            func stem(_ id: UUID) -> [[Float]] {
                guard let n = expected.firstIndex(where: { $0.id == id }) else { return [] }
                return samples(stems.appendingPathComponent(names.first { $0.hasPrefix(String(format: "%02d ", n + 1)) } ?? "-"))
            }
            let b = stem(ids[1]), bus = stem(busID)
            if b.count == 2, bus.count == 2, mix.count == 2, bus[0].count == mix[0].count {
                let start = Int(3.3 * rate), end = mix[0].count
                let tailB = b[0][start..<end].map(abs).max() ?? 1
                let tailBus = bus[0][start..<end].map(abs).max() ?? 0
                check("Multipistas: la reverb va solo en la pista de envío", tailB < 0.001 && tailBus > 0.001,
                      String(format: "cola tono B %.4f, cola envío %.4f", tailB, tailBus))
            } else {
                check("Multipistas: mismo largo que la mezcla", false, "\(bus.first?.count ?? 0) / \(mix.first?.count ?? 0)")
            }

            // Sin la reverb (cambia un poco en cada pasada), la suma de las multipistas es la mezcla exacta,
            // y la pista de envío es el tono A a −12 dB.
            session.updateTrack(busID, undoable: false) { t in for i in t.inserts.indices { t.inserts[i].isBypassed = true } }
            await wait(0.3)
            guard let dryWav = await exportAndWait(session, .wav), let dryStems = await exportAndWait(session, .stems) else {
                check("Multipistas: suman la mezcla", false, "no se exportó")
                return
            }
            let dryMix = samples(dryWav)
            let dryNames = ((try? FileManager.default.contentsOfDirectory(atPath: dryStems.path)) ?? []).filter { $0.hasSuffix(".wav") }.sorted()
            let parts = dryNames.map { samples(dryStems.appendingPathComponent($0)) }
            if dryMix.count == 2, parts.allSatisfy({ $0.count == 2 && $0[0].count == dryMix[0].count }) {
                var worst: Float = 0
                for c in 0..<2 { for i in 0..<dryMix[c].count {
                    worst = max(worst, abs(parts.reduce(0) { $0 + $1[c][i] } - dryMix[c][i]))
                } }
                let busPeak = samples(dryStems.appendingPathComponent(dryNames.first { $0.contains(session.trackName(busID)) } ?? "-"))
                    .flatMap { $0 }.map(abs).max() ?? 0
                let expectedBus = 0.25 * Float(Decibels.toLinear(TrackSend.defaultVolumeDB))
                check("Multipistas: suman la mezcla", worst < 0.0005, String(format: "diferencia máxima %.6f", worst))
                check("Multipistas: el envío lleva el tono A a −12 dB", abs(busPeak - expectedBus) < 0.003,
                      String(format: "pico %.4f (esperado %.4f)", busPeak, expectedBus))
            } else {
                check("Multipistas: suman la mezcla", false, "largos distintos")
            }
            // Después de las multipistas el ruteo queda como antes: la mezcla sale idéntica.
            if let again = await exportAndWait(session, .wav) {
                let x = samples(again)
                var worst: Float = x.count == 2 && x[0].count == dryMix.first?.count ? 0 : 1
                if worst == 0 { for c in 0..<2 { for i in 0..<x[c].count { worst = max(worst, abs(x[c][i] - dryMix[c][i])) } } }
                check("Después de las multipistas la mezcla sale igual", worst < 0.0005, String(format: "diferencia máxima %.6f", worst))
            }
        }

        func testEditing(_ session: Session) async {
            guard let w = mainWindow else {
                check("Edición: ventana principal", false)
                return
            }
            let rate = session.project.sampleRate
            let snapBefore = session.snapEnabled
            session.snapEnabled = false
            defer { session.snapEnabled = snapBefore }
            if session.isPlaying { session.stop() }

            // Audio de prueba: crece de 0 a 0,8 en 4 s, solo en el canal izquierdo (el derecho en silencio).
            let rampURL = writeTestAudio("rampa.caf", seconds: 4, rate: rate) { c, t in
                c == 0 ? Float(t / 4) * 0.8 * sin(Float(t * 2 * .pi * 330)) : 0
            }
            session.addTrack()
            guard let trackID = session.selectedTrackID else { return }
            session.importAudio(urls: [rampURL], to: trackID, at: 0)
            guard await waitUntil(15, { session.project.tracks.first { $0.id == trackID }?.clips.isEmpty == false }),
                  let original = session.project.tracks.first(where: { $0.id == trackID })?.clips.first else {
                check("Edición: importar audio", false)
                return
            }
            func clips() -> [Clip] { session.project.tracks.first { $0.id == trackID }?.clips ?? [] }
            check("El audio importado conserva su largo completo", abs(original.duration - 4) < 0.002,
                  String(format: "%.4f s (el archivo dura 4 s)", original.duration))

            // S corta el audio seleccionado donde está el cursor (clic en el audio = cursor ahí).
            session.selectedClipID = original.id
            session.seek(to: 1)
            await key(w, code: 1, "s")
            let afterFirst = clips()
            session.seek(to: 3)
            await key(w, code: 1, "s")
            let pieces = clips()
            check("S corta el audio en el cursor (dos cortes = tres partes)",
                  afterFirst.count == 2 && pieces.count == 3 && abs(pieces[1].start - 1) < 1e-6 && abs(pieces[2].start - 3) < 1e-6
                      && session.selectedClipIDs == [pieces[2].id],
                  pieces.map { String(format: "%.2f–%.2f", $0.start, $0.end) }.joined(separator: ", "))
            guard pieces.count == 3 else { return }
            let middle = pieces[1]

            // Reversa del tramo del medio: el audio que crecía ahora decrece.
            let before = levels(session, file: middle.fileName, from: middle.offset, to: middle.offset + 0.3)[0]
            session.reverseClips([middle.id])
            _ = await waitUntil(20) { !session.isProcessingAudio && clips().first { $0.id == middle.id }?.isReversed == true }
            let reversed = clips().first { $0.id == middle.id }
            let head = reversed.map { levels(session, file: $0.fileName, from: $0.offset, to: $0.offset + 0.3) }?.first ?? 0
            let tail = reversed.map { levels(session, file: $0.fileName, from: $0.offset + $0.duration - 0.3, to: $0.offset + $0.duration) }?.first ?? 0
            check("Invertir el tramo cortado: suena al revés", reversed?.fileName.contains("@rev") == true && head > tail * 1.5
                      && abs((reversed?.duration ?? 0) - middle.duration) < 1e-6 && abs(head - 0.8 * 0.707 * 3 / 4) < 0.08,
                  String(format: "inicio %.3f, final %.3f (antes del corte: %.3f al inicio)", head, tail, before))
            session.undo()
            check("Deshacer quita la reversa", clips().first { $0.id == middle.id }?.fileName == original.fileName)

            // Estéreo → mono: el canal derecho (vacío) pasa a tener la mezcla.
            let last = pieces[2]
            session.setChannelMode(.mono, for: [last.id])
            _ = await waitUntil(20) { !session.isProcessingAudio && clips().first { $0.id == last.id }?.channelMode == .mono }
            let mono = clips().first { $0.id == last.id }
            let lr = mono.map { levels(session, file: $0.fileName, from: $0.offset, to: $0.offset + 0.5) } ?? []
            check("Pasar a mono: los dos canales iguales", mono?.fileName.contains("@mono") == true && lr.count == 2
                      && lr[1] > 0.05 && abs(lr[0] - lr[1]) < 0.001,
                  lr.map { String(format: "%.3f", $0) }.joined(separator: " / "))
            session.setChannelMode(.wide, for: [last.id])
            _ = await waitUntil(20) { !session.isProcessingAudio && clips().first { $0.id == last.id }?.channelMode == .wide }
            let wide = clips().first { $0.id == last.id }
            let wlr = wide.map { levels(session, file: $0.fileName, from: $0.offset + 0.1, to: $0.offset + 0.5) } ?? []
            check("Mono → estéreo (ensanchar)", wide?.fileName.contains("@wide") == true && wlr.count == 2 && wlr[0] > 0.05 && wlr[1] > 0.05,
                  wlr.map { String(format: "%.3f", $0) }.joined(separator: " / "))

            // ⌘C / ⌘V: copia el primer tramo y lo pega en el cursor.
            session.selectedClipID = pieces[0].id
            session.selectedTrackID = trackID
            await key(w, code: 8, "c", flags: .command)
            session.seek(to: 6)
            await key(w, code: 9, "v", flags: .command)
            let pasted = clips().filter { abs($0.start - 6) < 1e-6 }
            check("⌘C y ⌘V pegan el ítem en el cursor", session.clipboard != nil && pasted.count == 1
                      && abs(session.editCursor - (6 + pieces[0].duration)) < 1e-6 && session.selectedClipIDs == Set(pasted.map(\.id)),
                  "\(clips().count) clips; cursor \(String(format: "%.2f", session.editCursor))")
            await key(w, code: 7, "x", flags: .command)
            check("⌘X corta el ítem", clips().allSatisfy { abs($0.start - 6) > 1e-6 } && session.clipboard != nil)

            // Varios seleccionados se mueven juntos.
            let ids = Set(clips().prefix(2).map(\.id))
            session.selectedClipIDs = ids
            let starts = clips().prefix(2).map(\.start)
            session.moveItems(ids, by: 0.5, lanes: 0)
            check("Mover varios ítems seleccionados juntos", zip(clips().prefix(2).map(\.start), starts).allSatisfy { abs($0 - $1 - 0.5) < 1e-6 })
            session.undo()

            // Orden de las pistas: subir y bajar.
            let index = session.project.trackIndex(trackID) ?? 0
            session.moveTrack(trackID, by: -1)
            let up = session.project.trackIndex(trackID)
            session.moveTrack(trackID, by: 1)
            check("Subir y bajar la pista", up == index - 1 && session.project.trackIndex(trackID) == index, "\(index) → \(up ?? -1) → \(session.project.trackIndex(trackID) ?? -1)")

            // Automatización de volumen: tono parejo; la línea baja de 0 dB (1 s) a silencio (1,5 s).
            let toneURL = writeTestAudio("tono.caf", seconds: 4, rate: rate) { _, t in 0.5 * sin(Float(t * 2 * .pi * 440)) }
            session.addTrack()
            guard let autoID = session.selectedTrackID else { return }
            session.importAudio(urls: [toneURL], to: autoID, at: 0)
            _ = await waitUntil(15) { session.project.tracks.first { $0.id == autoID }?.clips.isEmpty == false }
            session.toggleEnvelopeVisible(autoID)
            session.updateEnvelope(autoID) { env in
                env.addPoint(time: 1, value: 0)
                env.addPoint(time: 1.5, value: Decibels.silence)
            }
            await wait(0.5)
            await snapshot("automatizacion-volumen")
            let masterBefore = session.project.masterVolumeDB
            session.edit(undoable: false) { p in
                p.masterVolumeDB = 0
                for i in p.tracks.indices where p.tracks[i].id != autoID { p.tracks[i].isMuted = true }
            }
            session.lastExportURL = nil
            session.exportMix()
            var loud: Float = -1, quiet: Float = -1
            if await waitUntil(120, { session.exportProgress == nil && session.lastExportURL != nil }), let url = session.lastExportURL {
                loud = peak(of: url, from: 0.2, to: 0.9)
                quiet = peak(of: url, from: 1.6, to: 3.5)
                try? FileManager.default.removeItem(at: url)
            }
            check("La exportación sigue la automatización de volumen", loud > 0.4 && quiet < 0.001,
                  String(format: "antes del punto %.3f; después %.4f", loud, quiet))

            // En vivo: el medidor de la pista baja cuando la línea baja.
            session.edit(undoable: false) { $0.masterVolumeDB = Decibels.silence }
            session.seek(to: 0)
            session.play()
            await wait(0.6)
            let liveLoud = session.audio.meters.read(autoID)
            await wait(1.6)
            var liveQuiet: Float = 0
            for _ in 0..<5 {
                await wait(0.1)
                liveQuiet = max(liveQuiet, session.audio.meters.read(autoID))
            }
            session.stop()
            check("Al sonar, el volumen sigue la línea", liveLoud > 0.15 && liveQuiet < 0.01,
                  String(format: "a 0,6 s %.3f; a 2,2 s %.4f", liveLoud, liveQuiet))

            session.updateEnvelope(autoID, undoable: false) { $0.isActive = false }
            check("Desactivar la automatización (sin borrar los puntos)",
                  session.project.tracks.first { $0.id == autoID }?.volumeEnvelope.points.count == 2)
            session.toggleEnvelopeVisible(autoID)

            await testFreeEditing(session, window: w, audioTrack: trackID, toneTrack: autoID)

            // Limpiar: volver a como estaba.
            session.edit(undoable: false) { p in
                p.masterVolumeDB = masterBefore
                for i in p.tracks.indices { p.tracks[i].isMuted = false }
            }
            session.removeTrack(autoID)
            session.removeTrack(trackID)
        }

        /// Arrastre del mouse dentro de la ventana (coordenadas de la ventana, origen abajo a la izquierda).
        func drag(_ window: NSWindow, from a: NSPoint, to b: NSPoint, steps: Int = 8) async {
            await ensureKey(window)
            func post(_ type: NSEvent.EventType, _ p: NSPoint) {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            post(.leftMouseDown, a)
            await wait(0.05)
            for i in 1...steps {
                let t = CGFloat(i) / CGFloat(steps)
                post(.leftMouseDragged, NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
                await wait(0.03)
            }
            post(.leftMouseUp, b)
            await wait(0.4)
        }

        /// Rueda del mouse (no trackpad) en un punto de la ventana.
        func wheel(_ window: NSWindow, at p: NSPoint, lines: Int32, flags: CGEventFlags = []) async {
            await ensureKey(window)
            guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: lines, wheel2: 0, wheel3: 0) else { return }
            let screen = window.convertPoint(toScreen: p)
            let mainHeight = NSScreen.screens.first?.frame.height ?? 0
            cg.location = CGPoint(x: screen.x, y: mainHeight - screen.y)
            cg.flags = flags
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            cg.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            if let e = NSEvent(cgEvent: cg) { NSApp.postEvent(e, atStart: false) }
            await wait(0.3)
        }

        /// Imán, selección con rectángulo, rueda del mouse, alto de pista, estirar con ⌥ y aplicar efectos.
        func testFreeEditing(_ session: Session, window w: NSWindow, audioTrack: UUID, toneTrack: UUID) async {
            // Imán: con él, a la grilla visible; sin él, cualquier punto.
            session.pixelsPerSecond = 48
            session.snapEnabled = true
            let snapped = session.snap(1.3)
            session.snapEnabled = false
            let free = session.snap(1.3)
            check("Imán prendido ajusta a la grilla; apagado deja moverse libre",
                  abs(snapped - session.project.timeline.secondsPerBeat * (1.3 / session.project.timeline.secondsPerBeat).rounded()) < 1e-9
                      && abs(free - 1.3) < 1e-12 && UserDefaults.standard.object(forKey: "editor.snap") as? Bool == false,
                  String(format: "con imán %.3f, sin imán %.3f", snapped, free))

            // Grilla elegida (como en REAPER): corcheas, con líneas visibles sobre los clips.
            session.setGrid(0.5)
            session.snapEnabled = true
            let eighth = session.project.timeline.secondsPerBeat / 2
            let onEighth = session.snap(1.3)
            session.toggleGridTriplet()
            let triplet = session.snap(1.3)
            session.toggleGridTriplet()
            session.snapEnabled = false
            check("Elegir la grilla (1/8 y tresillos)",
                  abs(onEighth - (1.3 / eighth).rounded() * eighth) < 1e-9
                      && abs(triplet - (1.3 / (eighth * 2 / 3)).rounded() * eighth * 2 / 3) < 1e-9
                      && GridChoice.shortLabel(session.project) == "1/8",
                  String(format: "1/8 → %.4f s, tresillo → %.4f s", onEighth, triplet))
            session.pixelsPerSecond = 160
            await wait(0.4)
            await snapshot("grilla-1-8")
            session.pixelsPerSecond = 48
            session.setGrid(nil)

            // Arrastrar en una zona vacía selecciona los ítems que toca (de varias pistas).
            let content = w.contentLayoutRect
            let lanesLeft = ArrangementWheelMonitor.lastArea.minX   // con o sin la barra lateral
            let pps = CGFloat(session.pixelsPerSecond)
            session.selectedClipID = nil
            // Pistas bajas para que todas entren en la pantalla (en la prueba completa hay muchas).
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = 40 } }
            await wait(0.5)
            let wanted = Set(session.project.tracks.filter { $0.id == audioTrack || $0.id == toneTrack }.flatMap { $0.clips.map(\.id) })
            await drag(w, from: NSPoint(x: lanesLeft + 12 * pps, y: content.maxY - 160),
                       to: NSPoint(x: lanesLeft + 0.3 * pps, y: content.minY + 30))
            check("Arrastrar en vacío selecciona los ítems del rectángulo",
                  !wanted.isEmpty && wanted.isSubset(of: session.selectedClipIDs) && session.marquee == nil,
                  "\(session.selectedClipIDs.count) seleccionados (esperados al menos \(wanted.count))")
            await snapshot("seleccion-rectangulo")
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = nil } }

            // Rueda del mouse: zoom horizontal donde está el mouse.
            let before = session.pixelsPerSecond
            await wheel(w, at: NSPoint(x: lanesLeft + 200, y: content.midY), lines: 3)
            let zoomedIn = session.pixelsPerSecond
            await wheel(w, at: NSPoint(x: lanesLeft + 200, y: content.midY), lines: -3)
            check("La rueda del mouse acerca y aleja (zoom)", zoomedIn > before * 1.1 && session.pixelsPerSecond < zoomedIn,
                  String(format: "%.0f → %.0f → %.0f px/s", before, zoomedIn, session.pixelsPerSecond))
            let heightBefore = session.project.tracks.first { $0.id == audioTrack }?.height ?? 76
            await wheel(w, at: NSPoint(x: lanesLeft + 200, y: content.midY), lines: 3, flags: .maskAlternate)
            let heightAfter = session.project.tracks.first { $0.id == audioTrack }?.height ?? 76
            check("⌥ + rueda agranda las pistas", heightAfter > heightBefore, String(format: "%.0f → %.0f px", heightBefore, heightAfter))

            // Seleccionar arrastrando hasta debajo de las pistas: el arreglo se corre solo y suma las pistas de abajo.
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = 170 } }
            await wait(0.6)
            session.selectedClipID = nil
            let lanes = ArrangementWheelMonitor.lastArea
            let toneClip = session.project.tracks.first { $0.id == toneTrack }?.clips.first?.id
            await ensureKey(w)
            func mouse(_ type: NSEvent.EventType, _ p: NSPoint) {
                if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    NSApp.postEvent(e, atStart: false)
                }
            }
            let startPoint = NSPoint(x: lanes.minX + 14 * pps, y: lanes.maxY - 20)
            let endPoint = NSPoint(x: lanes.minX + 0.3 * pps, y: lanes.minY - 30)   // debajo de las pistas
            mouse(.leftMouseDown, startPoint)
            await wait(0.05)
            for i in 1...10 {
                let t = CGFloat(i) / 10
                mouse(.leftMouseDragged, NSPoint(x: startPoint.x + (endPoint.x - startPoint.x) * t, y: startPoint.y + (endPoint.y - startPoint.y) * t))
                await wait(0.03)
            }
            await wait(2.5)                                     // quieto en el borde: se va desplazando
            let reached = toneClip.map { session.selectedClipIDs.contains($0) } ?? false
            await snapshot("seleccion-con-desplazamiento")
            mouse(.leftMouseUp, endPoint)
            await wait(0.4)
            check("Seleccionar arrastrando se corre solo hacia abajo y suma las pistas de abajo", reached,
                  "\(session.selectedClipIDs.count) ítems seleccionados")

            // Ver todas las pistas en la pantalla (mismo alto para todas).
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = nil } }
            await wait(0.3)

            // Pista achicada al mínimo: el borde de abajo se sigue pudiendo agarrar para agrandarla.
            session.pixelsPerSecond = 48
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = Session.minTrackHeight } }
            await wait(0.6)
            // Volver arriba (la prueba anterior dejó la vista corrida hacia abajo): ⌘ + rueda.
            let lanesArea = ArrangementWheelMonitor.lastArea
            for _ in 0..<4 { await wheel(w, at: NSPoint(x: lanesArea.midX, y: lanesArea.midY), lines: 40, flags: .maskCommand) }
            await wait(0.4)
            let firstID = session.project.tracks.first?.id
            let lanesTop = ArrangementWheelMonitor.lastArea.maxY   // arriba de las pistas (coordenadas de la ventana)
            let headerX = ArrangementWheelMonitor.lastArea.minX - 120
            let edge = lanesTop - CGFloat(Session.minTrackHeight)  // línea entre la primera y la segunda pista
            await drag(w, from: NSPoint(x: headerX, y: edge), to: NSPoint(x: headerX, y: edge - 70), steps: 10)
            let grown = session.project.tracks.first { $0.id == firstID }?.height ?? 0
            await snapshot("pista-minima-agrandada")
            check("Una pista achicada al mínimo se puede volver a agrandar con el borde", grown > 90,
                  String(format: "%.0f → %.0f px", Session.minTrackHeight, grown))
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = nil } }

            // Alto de una pista (lo que hace arrastrar el borde de la cabecera).
            session.setTrackHeight(audioTrack, to: 160)
            await wait(0.4)
            await snapshot("pista-alta")
            check("Cambiar el alto de una pista", session.project.tracks.first { $0.id == audioTrack }?.height == 160)
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].height = nil } }

            // ⌥ + borde: estirar el audio al doble de largo sin cambiar el tono.
            guard let tone = session.project.tracks.first(where: { $0.id == toneTrack })?.clips.first else { return }
            session.stretchClip(tone.id, start: tone.start, end: tone.start + tone.duration * 2)
            _ = await waitUntil(60) { session.tempoAdjustProgress == nil }
            let stretched = session.project.tracks.first { $0.id == toneTrack }?.clips.first
            let stretchedLength = stretched.flatMap { c in
                try? AVAudioFile(forReading: ProjectStore.audioDirectory(of: session.url).appendingPathComponent(c.fileName))
            }.map { Double($0.length) / $0.processingFormat.sampleRate } ?? 0
            check("⌥ + arrastrar el borde estira el audio", abs((stretched?.duration ?? 0) - tone.duration * 2) < 1e-6
                      && stretched?.fileName == stretched?.requiredFileName && abs(stretchedLength - tone.duration * 2) < 0.05,
                  String(format: "%.2f s → %.2f s (archivo %.2f s)", tone.duration, stretched?.duration ?? 0, stretchedLength))
            session.undo()
            _ = await waitUntil(30) { session.tempoAdjustProgress == nil }

            // Aplicar los efectos prendidos: un pasa altos de Apple (corta en 6,9 kHz) casi apaga el tono de 440 Hz.
            let highPass = PluginRef(name: "AUHighPass", manufacturerName: "Apple",
                                     componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_HighPassFilter,
                                     componentManufacturer: kAudioUnitManufacturer_Apple)
            session.edit { p in
                if let i = p.trackIndex(toneTrack) { p.tracks[i].inserts = [highPass] }
            }
            await wait(1)
            guard let toneClip = session.project.tracks.first(where: { $0.id == toneTrack })?.clips.first else { return }
            let dry = levels(session, file: toneClip.fileName, from: toneClip.offset + 0.5, to: toneClip.offset + 1.5).first ?? 0
            session.applyTrackFX(to: [toneClip.id])
            _ = await waitUntil(30) { !session.isProcessingAudio }
            let applied = session.project.tracks.first { $0.id == toneTrack }
            let wet = applied?.clips.first.map { levels(session, file: $0.fileName, from: $0.offset + 0.5, to: $0.offset + 1.5) }?.first ?? 1
            check("Aplicar los efectos de la pista al audio", applied?.clips.first?.fileName.contains("-fx-") == true && wet < dry * 0.2
                      && abs((applied?.clips.first?.duration ?? 0) - toneClip.duration) < 1e-6,
                  String(format: "nivel %.3f → %.4f", dry, wet))
            check("Después de aplicarlos, el efecto queda apagado en la pista (no suena dos veces)",
                  applied?.inserts.first?.isBypassed == true)

            // Botón de FX de la pista (como REAPER): apaga toda la cadena sin perder el estado de cada plugin.
            let lowPass = PluginRef(name: "AULowPass", manufacturerName: "Apple",
                                    componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_LowPassFilter,
                                    componentManufacturer: kAudioUnitManufacturer_Apple)
            var hpOn = highPass; hpOn.id = UUID(); hpOn.isBypassed = false
            var lpOff = lowPass; lpOff.isBypassed = true
            session.edit { p in
                if let i = p.trackIndex(toneTrack) { p.tracks[i].inserts = [hpOn, lpOff]; p.tracks[i].fxBypassed = false }
            }
            _ = await waitUntil(10) { session.audio.pluginUnit(trackID: toneTrack, pluginID: lpOff.id) != nil }
            await wait(0.5)
            func unitsBypassed() -> [Bool] {
                [hpOn.id, lpOff.id].map { session.audio.pluginUnit(trackID: toneTrack, pluginID: $0)?.auAudioUnit.shouldBypassEffect ?? false }
            }
            let fxBefore = unitsBypassed()
            // a la vista: mezclador abierto y la pista seleccionada (el inspector muestra sus plugins)
            session.selectedTrackID = toneTrack
            NotificationCenter.default.post(name: .worshipToggleMixer, object: nil)
            await wait(0.8)
            await snapshot("fx-de-la-pista-prendidos")
            session.toggleTrackFX(toneTrack)
            await wait(0.4)
            await snapshot("fx-de-la-pista-apagados")
            let off = unitsBypassed()
            let track = session.project.tracks.first { $0.id == toneTrack }
            check("Botón FX de la pista: apaga todos sus plugins", track?.fxBypassed == true && off == [true, true],
                  "antes \(fxBefore) → \(off)")
            check("Cada plugin conserva su propio prendido/apagado",
                  track?.inserts.map(\.isBypassed) == [false, true])
            let fileBefore = track?.clips.first?.fileName
            session.applyTrackFX(to: Set(track?.clips.map(\.id) ?? []))
            _ = await waitUntil(10) { !session.isProcessingAudio }
            check("Con la cadena apagada, \"aplicar efectos\" no procesa nada",
                  session.project.tracks.first { $0.id == toneTrack }?.clips.first?.fileName == fileBefore)
            session.toggleTrackFX(toneTrack)
            await wait(0.4)
            check("Al prenderla, cada plugin vuelve a como estaba", unitsBypassed() == [false, true], "\(unitsBypassed())")
            session.toggleBypass(hpOn.id, trackID: toneTrack)
            await wait(0.3)
            check("Botón al lado de cada plugin: lo apaga solo a él", unitsBypassed() == [true, true]
                      && session.project.tracks.first { $0.id == toneTrack }?.fxBypassed == false)
            await snapshot("un-plugin-apagado")
            session.toggleBypass(hpOn.id, trackID: toneTrack)
            NotificationCenter.default.post(name: .worshipToggleMixer, object: nil)
            await wait(0.4)
            // Paneo de una pista: todo a la izquierda / todo a la derecha (la mezcla exportada lo muestra).
            let panURL = writeTestAudio("paneo.caf", seconds: 2, rate: session.project.sampleRate) { _, t in 0.4 * sin(Float(t * 2 * .pi * 330)) }
            session.addTrack()
            if let panID = session.selectedTrackID {
                session.importAudio(urls: [panURL], to: panID, at: 0)
                _ = await waitUntil(15) { session.project.tracks.first { $0.id == panID }?.clips.isEmpty == false }
                // el autotest deja el master en silencio (no sonar por los parlantes); para exportar va a 0 dB
                let masterBefore = session.project.masterVolumeDB
                session.edit(undoable: false) { $0.masterVolumeDB = 0 }
                session.updateTrack(panID) { $0.isSolo = true; $0.pan = 0 }
                await wait(0.4)
                let centre = await exportChannelLevels(session)
                session.updateTrack(panID) { $0.pan = -1 }
                await wait(0.4)
                await snapshot("paneo-izquierda")
                let left = await exportChannelLevels(session)
                session.updateTrack(panID) { $0.pan = 1 }
                await wait(0.4)
                let right = await exportChannelLevels(session)
                func ratio(_ v: [Float]) -> String { v.count == 2 ? String(format: "L %.3f  R %.3f", v[0], v[1]) : "sin datos" }
                check("Paneo al centro: suena igual en los dos lados",
                      centre.count == 2 && centre[0] > 0.01 && abs(centre[0] - centre[1]) < centre[0] * 0.05, ratio(centre))
                check("Paneo todo a la izquierda: el lado derecho queda en silencio",
                      left.count == 2 && left[0] > 0.01 && left[1] < left[0] * 0.02, ratio(left))
                check("Paneo todo a la derecha: el lado izquierdo queda en silencio",
                      right.count == 2 && right[1] > 0.01 && right[0] < right[1] * 0.02, ratio(right))
                session.updateTrack(panID) { $0.isSolo = false; $0.pan = 0 }
                session.edit(undoable: false) { $0.masterVolumeDB = masterBefore }
            }
            // master
            session.toggleTrackFX(Session.masterID)
            check("Botón FX del master", session.project.masterFXBypassed == true)
            session.toggleTrackFX(Session.masterID)
            // se guarda con el proyecto (y los proyectos viejos abren con todo prendido)
            if var t = session.project.tracks.first(where: { $0.id == toneTrack }) {
                t.fxBypassed = true
                let data = try? JSONEncoder().encode(t)
                let back = data.flatMap { try? JSONDecoder().decode(Track.self, from: $0) }
                var old = (try? JSONSerialization.jsonObject(with: data ?? Data())) as? [String: Any] ?? [:]
                old.removeValue(forKey: "fxBypassed")
                let oldBack = (try? JSONSerialization.data(withJSONObject: old)).flatMap { try? JSONDecoder().decode(Track.self, from: $0) }
                check("El apagado de la pista se guarda; proyectos viejos abren con los efectos prendidos",
                      back?.fxBypassed == true && oldBack?.fxBypassed == false)
            }
        }

        /// Canción completa con IA: estructura, pistas, sonidos de WorshipKeys, que suene y que sea rápida.
        func testAISong() async {
            // El proyecto de prueba se reemplaza por la canción nueva (que también se borra al terminar).
            if let old = app.session?.url, old.lastPathComponent.hasPrefix("Prueba automática DAW") {
                app.closeSession()
                try? FileManager.default.removeItem(at: old)
            }
            let started = Date()
            await app.createAISong(name: "Prueba automática DAW · canción IA", key: SongKey(tonic: 2, isMinor: false),
                                   bpm: 84, feel: .mid, includeStrings: true)
            let elapsed = Date().timeIntervalSince(started)
            guard let session = app.session else {
                check("Canción con IA: crear", false)
                return
            }
            let p = session.project
            let names = p.tracks.map(\.name)
            check("Canción con IA: estructura completa y pistas", p.sections.count == 10 && p.bpm == 84 && p.key == "D"
                      && ["Melodía", "Bajo", "Batería", "Piano", "Pad", "Cuerdas"].allSatisfy(names.contains)
                      && p.tracks.allSatisfy { !$0.midiClips.isEmpty },
                  "\(p.sections.map(\.name).joined(separator: ", ")) · pistas: \(names.joined(separator: ", "))")
            check("Canción con IA: se escribe rápido", elapsed < 4, String(format: "%.2f s", elapsed))
            await wait(1)
            await snapshot("cancion-ia")
            // Sonidos de arranque de WorshipKeys (melodía y pad), con el pad integrado apagado.
            func unit(_ name: String) -> AVAudioUnit? {
                p.tracks.first { $0.name == name }.flatMap { session.audio.strips[$0.id]?.instrument?.unit }
            }
            _ = await waitUntil(40) { ["Melodía", "Bajo", "Batería", "Piano", "Pad", "Cuerdas"].allSatisfy { unit($0) != nil } }
            await wait(2)
            let melodyPreset = unit("Melodía")?.auAudioUnit.currentPreset?.name ?? "—"
            let padUnit = unit("Pad")
            let padPreset = padUnit?.auAudioUnit.currentPreset?.name ?? "—"
            let integratedPad = padUnit?.auAudioUnit.parameterTree?.allParameters.first { $0.identifier == "pad_on" || $0.displayName == "Pad on" }?.value
            let isWorshipKeys = p.tracks.first { $0.name == "Pad" }?.instrument?.name.contains("WorshipKeys") == true
            check("Canción con IA: cada pista con su sonido (WorshipKeys) y el pad integrado apagado",
                  !isWorshipKeys || (melodyPreset == SongPart.melody.startingSound && padPreset == "Synth Pad Shimmer" && (integratedPad ?? 1) < 0.5),
                  "melodía: \(melodyPreset), pad: \(padPreset), pad integrado: \(integratedPad.map { "\($0)" } ?? "—")")
            // Que suene: melodía, bajo y batería (desde el primer verso).
            await wait(6)                                          // WorshipDrumms carga su kit del disco
            session.edit(undoable: false) { $0.masterVolumeDB = Decibels.silence }
            let verse = p.sections.first { $0.kind == .verse }?.start ?? 0
            session.seek(to: verse)
            session.play()
            var peaks: [String: Float] = [:]
            for _ in 0..<40 {
                await wait(0.1)
                for name in ["Melodía", "Bajo", "Batería", "Piano", "Pad", "Cuerdas"] {
                    if let id = p.tracks.first(where: { $0.name == name })?.id {
                        peaks[name] = max(peaks[name] ?? 0, session.audio.meters.read(id))
                    }
                }
            }
            session.stop()
            let melodyTrack = session.project.tracks.first { $0.name == "Melodía" }
            notes_append("melodía: \(melodyTrack?.midiClips.count ?? 0) ítems, primeras notas \(melodyTrack?.midiClips.first.map { "\($0.start) " + $0.notes.prefix(3).map { "\($0.pitch)@\($0.start)" }.joined(separator: " ") } ?? "—"), instrumento \(melodyTrack?.instrument?.name ?? "—"), solo/mute \(melodyTrack?.isSolo ?? false)/\(melodyTrack?.isMuted ?? false), vol \(melodyTrack?.volumeDB ?? 0)")
            check("Canción con IA: suenan todas las pistas (melodía, bajo, batería, piano, pad, cuerdas)",
                  ["Melodía", "Bajo", "Batería", "Piano", "Pad"].allSatisfy { (peaks[$0] ?? 0) > 0.001 },
                  peaks.sorted { $0.key < $1.key }.map { String(format: "%@ %.3f", $0.key, $0.value) }.joined(separator: ", "))
        }

        /// Carga de plugins segura: Analog Lab V (se caía si se creaba fuera del hilo principal), WorshipKeys con el
        /// pad apagado y plugins desactivados después de cerrar la app.
        /// Cuánto tarda el hilo principal en atender (promedio de demora de pausas de 5 ms, en ms).
        /// Si está lleno dibujando, sube mucho: es lo que se siente como "el DAW está lento".
        func mainThreadDelay(seconds: Double) async -> Double {
            var total = 0.0
            var count = 0
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                let t0 = Date()
                try? await Task.sleep(for: .milliseconds(5))
                total += max(0, Date().timeIntervalSince(t0) - 0.005)
                count += 1
            }
            return count > 0 ? total / Double(count) * 1000 : 0
        }

        /// Ventanas de plugins: cerradas no se dibujan, y cambiar un VST3 con su ventana abierta no cierra la app.
        func testPluginWindows(_ session: Session) async {
            let effects = await PluginCatalog.load(instruments: false)
            let instruments = await PluginCatalog.load(instruments: true)
            // 1) Plugins que se redibujan solos todo el tiempo, abiertos y después cerrados.
            let heavy = ["WorshipGuitar", "WorshipMastering"].compactMap { name in
                effects.first { $0.name == name && $0.format == .audioUnit }
            }
            var refs: [(PluginRef, UUID)] = []
            if let track = session.project.tracks.first(where: { !$0.isInstrument }) {
                for plugin in heavy {
                    session.pick(plugin, for: PluginPickerRequest(trackID: track.id, kind: .effects))
                    if let ref = session.project.tracks.first(where: { $0.id == track.id })?.inserts.last {
                        _ = await waitUntil(20) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
                        refs.append((ref, track.id))
                    }
                }
            }
            if refs.isEmpty {
                notes_append("WorshipGuitar/WorshipMastering no están instalados: se omite la prueba de ventanas ocultas")
            } else {
                await wait(1.5)
                let open = refs.allSatisfy { PluginWindowManager.shared.controller(for: $0.0.id)?.isDrawing == true }
                let delayOpen = await mainThreadDelay(seconds: 4)
                for (ref, _) in refs { PluginWindowManager.shared.controller(for: ref.id)?.close() }
                await wait(1)
                let hidden = refs.allSatisfy { PluginWindowManager.shared.controller(for: $0.0.id)?.isDrawing == false }
                let delayClosed = await mainThreadDelay(seconds: 4)
                check("Ventanas de plugins: abiertas se dibujan, cerradas no", open && hidden,
                      "abiertas \(open), cerradas sin dibujar \(hidden)")
                check("Con las ventanas cerradas el hilo principal queda libre",
                      delayClosed < 2, String(format: "demora con ventanas abiertas %.1f ms, cerradas %.1f ms", delayOpen, delayClosed))
                // Al volver a abrir, se dibuja de nuevo.
                if let (ref, trackID) = refs.first {
                    session.openPlugin(ref, trackID: trackID)
                    await wait(1)
                    check("Ventana de plugin reabierta se vuelve a dibujar",
                          PluginWindowManager.shared.controller(for: ref.id)?.isDrawing == true)
                    PluginWindowManager.shared.controller(for: ref.id)?.close()
                }
            }
            // 2) Cambiar un instrumento VST3 con su ventana abierta (se cerraba la app: Analog Lab V, 2026-12-09).
            if let vst = instruments.first(where: { $0.format == .vst3 && $0.name.localizedCaseInsensitiveContains("Analog Lab") })
                ?? instruments.first(where: { $0.format == .vst3 }),
               let other = instruments.first(where: { $0.name.localizedCaseInsensitiveContains("WorshipKeys") && $0.format == .audioUnit })
                ?? instruments.first(where: { $0.format == .audioUnit }) {
                session.addTrack(role: .instrument)
                session.pluginPicker = nil
                if let id = session.selectedTrackID {
                    session.pick(vst, for: PluginPickerRequest(trackID: id, kind: .instruments))
                    let ref = session.project.tracks.first { $0.id == id }?.instrument
                    let loaded = await waitUntil(25) {
                        ref.flatMap { PluginWindowManager.shared.controller(for: $0.id)?.didFinishLoading } == true
                    }
                    await wait(2)
                    session.pick(other, for: PluginPickerRequest(trackID: id, kind: .instruments))
                    await wait(3)
                    let oldGone = ref.map { PluginWindowManager.shared.controller(for: $0.id) == nil } ?? false
                    check("Cambiar un instrumento VST3 con su ventana abierta no cierra la app",
                          loaded && oldGone, "\(vst.name) → \(other.name); cargó \(loaded), ventana vieja cerrada \(oldGone)")
                    PluginWindowManager.shared.closeAll()
                    session.removeTrack(id)
                }
            } else {
                notes_append("No hay instrumentos VST3: se omite la prueba de cambiar un VST3 con la ventana abierta")
            }
        }

        func testPluginSafety(_ session: Session) async {
            let instruments = await PluginCatalog.load(instruments: true)
            if let analog = instruments.first(where: { $0.name.localizedCaseInsensitiveContains("Analog Lab") && $0.format == .audioUnit }) {
                session.addTrack(role: .instrument)
                session.pluginPicker = nil
                if let id = session.selectedTrackID {
                    session.updateTrack(id) { $0.instrument = analog.makeRef() }
                    let loaded = await waitUntil(20) { session.audio.strips[id]?.instrument?.ref.name == analog.name }
                    await wait(4)                          // se caía un instante después de cargar
                    check("Analog Lab V carga sin cerrar la app (creado en el hilo principal)", loaded, analog.name)
                    // Abrir su ventana, cerrarla y volver a abrirla: tiene que verse igual las dos veces.
                    if let ref = session.project.tracks.first(where: { $0.id == id })?.instrument {
                        func openAndMeasure(_ label: String) async -> (Bool, NSSize) {
                            session.openPlugin(ref, trackID: id)
                            _ = await waitUntil(25) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
                            await wait(1.5)
                            await snapshot(label)
                            let c = PluginWindowManager.shared.controller(for: ref.id)
                            return (c?.pluginView != nil && c?.window.isVisible == true, c?.pluginView?.frame.size ?? .zero)
                        }
                        let first = await openAndMeasure("analog-lab-primera")
                        PluginWindowManager.shared.controller(for: ref.id)?.close()
                        await wait(1.5)
                        let second = await openAndMeasure("analog-lab-segunda")
                        check("Analog Lab V: cerrar y volver a abrir su ventana la muestra igual",
                              first.0 && second.0 && first.1 == second.1 && first.1.width > 300,
                              "primera \(first.0) \(Int(first.1.width))×\(Int(first.1.height)); segunda \(second.0) \(Int(second.1.width))×\(Int(second.1.height))")
                        PluginWindowManager.shared.controller(for: ref.id)?.close()
                    }
                    session.removeTrack(id)
                }
            } else {
                notes_append("Analog Lab V no está instalado: se omite su prueba")
            }
            if let keys = instruments.first(where: { $0.name.localizedCaseInsensitiveContains("WorshipKeys") && $0.format == .audioUnit }),
               let unit = try? await PluginCatalog.instantiate(keys.makeRef()) {
                let pad = unit.auAudioUnit.parameterTree?.allParameters.first { $0.identifier == "pad_on" || $0.displayName == "Pad on" }
                check("WorshipKeys nuevo: el pad integrado arranca apagado", pad != nil && (pad?.value ?? 1) < 0.5,
                      pad.map { "\($0.displayName) = \($0.value)" } ?? "sin parámetro")
            }
            // Un plugin que estaba cargándose cuando se cayó la app queda desactivado al volver a abrir.
            let fake = PluginRef(name: "Plugin de prueba que se cae", manufacturerName: "Prueba", componentType: 0x6175_6D75,
                                 componentSubType: 0x5445_5354, componentManufacturer: 0x5445_5354)
            PluginGuard.markLoadingInDeadProcess(fake)
            let blockedNames = PluginGuard.blockCrashedOnLaunch()
            var refused = false
            do { _ = try await PluginCatalog.instantiate(fake) } catch PluginError.blocked { refused = true } catch {}
            PluginGuard.unblock(PluginGuard.key(fake))
            check("Plugin que cerró la app: se desactiva y se puede reactivar",
                  blockedNames.contains(fake.name) && refused && !PluginGuard.isBlocked(fake))
        }

        /// Asistente de ideas: lee acordes del MIDI y del audio, suma bajo y batería que suenan, variantes y quitar.
        func testIdeas(_ session: Session) async {
            if session.isPlaying { session.stop() }
            let rate = session.project.sampleRate
            let bar = session.project.timeline.secondsPerBar
            // Las pistas de pruebas anteriores, en mute: el asistente no escucha las pistas silenciadas.
            let mutedBefore = Set(session.project.tracks.filter(\.isMuted).map(\.id))
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].isMuted = true } }
            // Acordes en MIDI (compases 1–4): D A Bm G.
            session.addTrack(role: .instrument)
            PluginWindowManager.shared.closeAll()
            session.pluginPicker = nil
            guard let chordsTrack = session.selectedTrackID else { return }
            let triads = [[62, 66, 69], [57, 61, 64], [59, 62, 66], [55, 59, 62]]
            var notes: [MIDINote] = []
            for (i, t) in triads.enumerated() { for p in t { notes.append(MIDINote(pitch: p, velocity: 90, start: Double(i) * bar, duration: bar * 0.95)) } }
            session.edit { $0.addMIDIClip(MIDIClip(name: "acordes", start: 0, duration: bar * 4, notes: notes), toTrack: chordsTrack) }
            // Acorde de Sol en audio (compases 5 y 6): solo audio, sin MIDI.
            let gURL = writeTestAudio("sol.caf", seconds: bar * 2, rate: rate) { _, t in
                Float(0.25 * (sin(t * 2 * .pi * 196) + sin(t * 2 * .pi * 246.94) + sin(t * 2 * .pi * 293.66)))
            }
            session.addTrack()
            guard let audioTrack = session.selectedTrackID else { return }
            session.updateTrack(audioTrack) { $0.name = "Guitarra prueba" }
            session.importAudio(urls: [gURL], to: audioTrack, at: bar * 4)
            _ = await waitUntil(15) { session.project.tracks.first { $0.id == audioTrack }?.clips.isEmpty == false }

            session.pluginPicker = nil
            await wait(1.2)                                    // que termine de cerrarse la hoja de instrumentos
            session.showIdeas = true
            _ = await waitUntil(30) { !session.isAnalyzingIdeas && session.ideasAnalysis != nil }
            await wait(0.8)
            guard let a = session.ideasAnalysis else {
                check("Ideas: analizar la canción", false)
                return
            }
            check("Ideas: lee los acordes del MIDI", a.chords.prefix(4).map(\.name) == ["D", "A", "Bm", "G"],
                  a.chords.prefix(6).map(\.name).joined(separator: " "))
            check("Ideas: lee el acorde del audio grabado", a.chords[4].name == "G" && a.chordSources[4] == .audio,
                  "\(a.chords[4].name) (\(a.chordSources[4].rawValue))")
            await snapshot("ideas-panel")

            // Sumar bajo y batería: pistas nuevas, un ítem por sección, con el plugin de Worship Sounds si está.
            await session.addIdea(.bass, range: .song, energy: .auto)
            await session.addIdea(.drums, range: .song, energy: .auto)
            let bass = session.ideaTrack(.bass), drums = session.ideaTrack(.drums)
            let bassNotes = bass?.midiClips.reduce(0) { $0 + $1.notes.count } ?? 0
            check("Ideas: suma bajo y batería como pistas MIDI (un ítem por sección)",
                  bass != nil && drums != nil && bassNotes > 0 && bass?.midiClips.count == a.sections.count,
                  "bajo: \(bass?.instrument?.name ?? "—"), \(bass?.midiClips.count ?? 0) ítems, \(bassNotes) notas; batería: \(drums?.instrument?.name ?? "—")")
            let firstBassRoots = bass?.midiClips.first.map { clip in
                (0..<4).compactMap { b in clip.notes.first { abs($0.start - Double(b) * bar) < 1e-6 }?.pitch }.map { $0 % 12 }
            } ?? []
            check("Ideas: el bajo toca la fundamental de cada acorde", firstBassRoots == [2, 9, 11, 7], "\(firstBassRoots)")

            // Otra variante cambia las notas; deshacer vuelve atrás.
            await session.addIdea(.counterMelody, range: .song, energy: .auto)
            let before = session.ideaTrack(.counterMelody)?.midiClips.flatMap { c in c.notes.map { "\($0.pitch)@\(String(format: "%.2f", c.start + $0.start))" } } ?? []
            session.regenerateIdea(.counterMelody, range: .song, energy: .auto)
            let after = session.ideaTrack(.counterMelody)?.midiClips.flatMap { c in c.notes.map { "\($0.pitch)@\(String(format: "%.2f", c.start + $0.start))" } } ?? []
            check("Ideas: otra variante del contracanto", !before.isEmpty && before != after, "\(before.prefix(6)) → \(after.prefix(6))")

            // Suenan: el bajo y la batería mueven sus medidores al dar Play.
            // Que carguen los instrumentos (los de Worship Sounds leen sus muestras del disco).
            let loaded = await waitUntil(30) {
                [bass?.id, drums?.id].allSatisfy { id in id.flatMap { session.audio.strips[$0]?.instrument } != nil }
            }
            // WorshipDrumms carga el kit del disco después de abrir (puede tardar): hasta tres intentos.
            var bassPeak: Float = 0, drumPeak: Float = 0
            // Desde el primer verso (en la intro la batería entra recién a la mitad).
            let verseStart = session.project.sections.first { $0.kind == .verse }?.start ?? 0
            for _ in 0..<3 where drumPeak <= 0.001 || bassPeak <= 0.001 {
                await wait(6)
                session.seek(to: verseStart)
                session.play()
                for _ in 0..<30 {
                    await wait(0.1)
                    if let id = bass?.id { bassPeak = max(bassPeak, session.audio.meters.read(id)) }
                    if let id = drums?.id { drumPeak = max(drumPeak, session.audio.meters.read(id)) }
                }
                session.stop()
            }
            check("Ideas: el bajo y la batería suenan", bassPeak > 0.001 && drumPeak > 0.001,
                  String(format: "bajo %.3f, batería %.3f (instrumentos cargados: %@)", bassPeak, drumPeak, loaded ? "sí" : "no"))

            session.removeIdea(.counterMelody)
            check("Ideas: quitar una parte", session.ideaTrack(.counterMelody) == nil)
            session.showIdeas = false
            await wait(0.5)
            // Limpiar: las pistas de esta prueba no siguen en el resto.
            for part in [ArrangementPart.bass, .drums] { session.removeIdea(part) }
            session.removeTrack(audioTrack)
            session.removeTrack(chordsTrack)
            session.edit(undoable: false) { p in
                for i in p.tracks.indices { p.tracks[i].isMuted = mutedBefore.contains(p.tracks[i].id) }
            }
        }

        func testRouting(_ session: Session) async {
            guard let source = session.project.tracks.first(where: { $0.isInstrument && !$0.midiClips.isEmpty }) else {
                check("Envíos: pista de instrumento con MIDI", false)
                return
            }
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].isArmed = false } }
            session.selectedTrackID = source.id
            session.refreshLiveMIDI()

            // Pista de envío nueva desde la pista: queda enviando y ofrece elegir el efecto.
            guard let busID = session.createSendTrack(from: source.id) else { return }
            let offered = session.pluginPicker?.trackID == busID && session.pluginPicker?.kind == .effects
            session.pluginPicker = nil
            check("Pista de envío nueva con el envío de la pista", session.project.send(from: source.id, to: busID) != nil && offered,
                  session.trackName(busID))
            let effects = await PluginCatalog.load(instruments: false).filter { $0.manufacturerName == "Apple" }
            if let reverb = effects.first(where: { $0.name.localizedCaseInsensitiveContains("Reverb") }) {
                session.pick(reverb, for: PluginPickerRequest(trackID: busID, kind: .effects))
                if let ref = session.project.tracks.first(where: { $0.id == busID })?.inserts.last {
                    _ = await waitUntil(10) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
                    PluginWindowManager.shared.controller(for: ref.id)?.close()
                }
            }
            session.selectedTrackID = source.id
            session.refreshLiveMIDI()
            await wait(0.5)

            let busPeak = await playAndMeasure(session, meterID: busID)
            check("El envío llega a la pista de envío (con reverb)", busPeak > 0.001, String(format: "pico %.3f", busPeak))

            session.updateTrack(source.id, undoable: false) { $0.isMuted = true }
            // Esperar que se apague la cola de la reverb de las notas anteriores.
            _ = await waitUntil(8) { session.audio.meters.read(busID) < 0.0002 }
            let mutedPeak = await playAndMeasure(session, meterID: busID)
            check("Pista muteada: su envío también se calla", mutedPeak < 0.0005, String(format: "pico %.4f", mutedPeak))
            session.updateTrack(source.id, undoable: false) { $0.isMuted = false }

            // Antes del fader: aunque el fader de la pista esté abajo, el envío suena.
            if let sendID = session.project.send(from: source.id, to: busID)?.id {
                session.updateTrack(source.id, undoable: false) { $0.volumeDB = Decibels.silence }
                session.updateSend(sendID, undoable: false) { $0.isPreFader = true }
                await wait(0.3)
                let prePeak = await playAndMeasure(session, meterID: busID)
                check("Envío antes del fader suena con el fader abajo", prePeak > 0.001, String(format: "pico %.3f", prePeak))
                session.updateSend(sendID, undoable: false) { $0.isPreFader = false }
                session.updateTrack(source.id, undoable: false) { $0.volumeDB = 0 }
                await wait(0.3)
                let postPeak = await playAndMeasure(session, meterID: busID)
                check("Después del fader vuelve a sonar normal", postPeak > 0.001, String(format: "pico %.3f", postPeak))
            }

            // Solo de la pista: su reverb se sigue escuchando.
            session.updateTrack(source.id, undoable: false) { $0.isSolo = true }
            let soloPeak = await playAndMeasure(session, meterID: busID)
            check("Solo de la pista: su envío sigue sonando", soloPeak > 0.001, String(format: "pico %.3f", soloPeak))
            session.updateTrack(source.id, undoable: false) { $0.isSolo = false }

            // Circuito: la pista de envío no puede volver a la pista que le envía.
            session.toggleSend(from: busID, to: source.id)
            check("No permite armar un circuito de envíos", session.project.send(from: busID, to: source.id) == nil && session.errorMessage != nil)
            session.errorMessage = nil

            // Plugin en el master.
            let masterFX = effects.first(where: { $0.name.localizedCaseInsensitiveContains("Limiter") })
                ?? effects.first(where: { $0.name.localizedCaseInsensitiveContains("Dynamics") }) ?? effects.first
            if let masterFX {
                session.pick(masterFX, for: PluginPickerRequest(trackID: Session.masterID, kind: .effects))
                if let ref = session.project.masterInserts.last {
                    let loaded = await waitUntil(10) { session.audio.pluginUnit(trackID: Session.masterID, pluginID: ref.id) != nil }
                    let window = await waitUntil(10) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
                    check("Plugin en el master (\(masterFX.name)) con su ventana", loaded && window)
                    await snapshot("plugin-master")
                    PluginWindowManager.shared.controller(for: ref.id)?.close()
                }
            }

            // Exportar: la mezcla pasa por el envío y por el master (solo la pista con MIDI y su envío).
            let masterBefore = session.project.masterVolumeDB
            session.edit(undoable: false) { p in
                p.masterVolumeDB = 0
                for i in p.tracks.indices where p.tracks[i].id != source.id && p.tracks[i].id != busID { p.tracks[i].isMuted = true }
            }
            let peakWithSend = await exportPeak(session)
            session.edit(undoable: false) { p in
                for i in p.tracks.indices where p.tracks[i].id == source.id { p.tracks[i].isMuted = true }
            }
            let peakOnlyBus = await exportPeak(session)
            session.edit(undoable: false) { p in
                p.masterVolumeDB = masterBefore
                for i in p.tracks.indices { p.tracks[i].isMuted = false }
            }
            check("La exportación pasa por el master y el envío", peakWithSend > 0.001 && peakOnlyBus < 0.0005,
                  String(format: "pico %.3f; con la pista muteada %.4f", peakWithSend, peakOnlyBus))

            // Guardado.
            session.saveNow()
            let saved = try? ProjectStore.load(from: session.url)
            check("Envíos y plugins del master guardados en el proyecto",
                  saved?.tracks.first { $0.id == source.id }?.sends.contains { $0.destinationID == busID } == true
                      && saved?.masterInserts.isEmpty == false && saved?.masterInserts.first?.state != nil,
                  "\(saved?.masterInserts.count ?? 0) plugin(s) en el master")
        }

        /// Primer golpe fuerte (> 0,4) después de `after` segundos, en segundos.
        func onsets(in url: URL) -> [Double] {
            guard let file = try? AVAudioFile(forReading: url),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: buffer)) != nil, let data = buffer.floatChannelData?[0] else { return [] }
            var found: [Double] = []
            var last = -10.0
            let rate = file.processingFormat.sampleRate
            for i in 0..<Int(buffer.frameLength) where abs(data[i]) > 0.4 {
                let t = Double(i) / rate
                if t - last > 0.5 { found.append(t) }
                last = t
            }
            return found
        }

        /// Lo que el plugin (AUv2) recibe del DAW al pedir tiempo y tempo por sus host callbacks.
        func hostBeatAndTempo(_ unit: AVAudioUnit) -> (beat: Double, tempo: Double) {
            var info = HostCallbackInfo()
            var size = UInt32(MemoryLayout<HostCallbackInfo>.size)
            guard AudioUnitGetProperty(unit.audioUnit, kAudioUnitProperty_HostCallbacks, kAudioUnitScope_Global, 0,
                                       &info, &size) == noErr, let proc = info.beatAndTempoProc else { return (0, 0) }
            var beat = 0.0, tempo = 0.0
            _ = proc(info.hostUserData, &beat, &tempo)
            return (beat, tempo)
        }

        func testTempo(_ session: Session) async {
            let bpm = session.project.bpm                              // 96
            let bar = session.project.timeline.secondsPerBar           // 2,5 s
            // Audio de prueba: golpes al comienzo de los compases 2, 3 y 4 (y un tono suave de fondo).
            let rate = session.project.sampleRate
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
            let frames = AVAudioFrameCount(rate * bar * 5)
            let url = out.appendingPathComponent("golpes.caf")
            if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) {
                buffer.frameLength = frames
                for c in 0..<2 {
                    let d = buffer.floatChannelData![c]
                    for i in 0..<Int(frames) { d[i] = 0.05 * sin(Float(i) * 2 * .pi * 220 / Float(rate)) }
                    for b in 1...3 {
                        let s0 = Int(Double(b) * bar * rate)
                        for k in 0..<240 { d[s0 + k] = k % 2 == 0 ? 0.9 : -0.9 }
                    }
                }
                try? FileManager.default.removeItem(at: url)
                if let file = try? AVAudioFile(forWriting: url, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false) {
                    try? file.write(from: buffer)
                }
            }
            session.addTrack()
            guard let audioTrack = session.selectedTrackID else { return }
            session.importAudio(urls: [url], to: audioTrack, at: 0)
            let imported = await waitUntil(15) { session.project.tracks.first { $0.id == audioTrack }?.clips.isEmpty == false }
            guard imported, let midiTrack = session.project.tracks.first(where: { $0.isInstrument && !$0.midiClips.isEmpty }),
                  let midiClip = midiTrack.midiClips.first else {
                check("Tempo: preparar audio y MIDI", false)
                return
            }
            let timeline = session.project.timeline
            let midiBar = timeline.barBeat(at: midiClip.start)
            let sectionBars = session.project.sections.map { timeline.barBeat(at: $0.start).bar }

            // Candado abierto: se ajusta todo.
            session.edit(undoable: false) { $0.tempoAdjustsTracks = true }
            session.setTempo(120)
            let newTimeline = session.project.timeline
            let movedMIDI = session.project.tracks.first { $0.id == midiTrack.id }?.midiClips.first { $0.id == midiClip.id }
            check("Tempo 96 → 120: el MIDI y las secciones siguen en el mismo compás",
                  movedMIDI.map { newTimeline.barBeat(at: $0.start) == midiBar } == true
                      && session.project.sections.map { newTimeline.barBeat(at: $0.start).bar } == sectionBars,
                  "ítem MIDI en \(midiBar.bar).\(midiBar.beat)")
            let adjusted = await waitUntil(60) { session.tempoAdjustProgress == nil }
            let clip = session.project.tracks.first { $0.id == audioTrack }?.clips.first
            let stretchedURL = clip.map { ProjectStore.audioDirectory(of: session.url).appendingPathComponent($0.fileName) }
            let found = stretchedURL.map(onsets(in:)) ?? []
            let expected = [1.0, 2.0, 3.0].map { $0 * newTimeline.secondsPerBar }     // compases 2, 3 y 4 a 120 BPM
            let aligned = found.count >= 3 && zip(found, expected).allSatisfy { abs($0 - $1) < 0.015 }
            check("El audio se estira al tempo nuevo y sus golpes caen en los compases", adjusted && clip?.fileName == clip?.requiredFileName && aligned,
                  "golpes en " + found.prefix(3).map { String(format: "%.3f", $0) }.joined(separator: ", ")
                      + " (esperado " + expected.map { String(format: "%.3f", $0) }.joined(separator: ", ") + ")")

            // Volver al tempo original: vuelve el archivo original.
            session.setTempo(bpm)
            _ = await waitUntil(30) { session.tempoAdjustProgress == nil }
            let back = session.project.tracks.first { $0.id == audioTrack }?.clips.first
            check("Volver a \(Int(bpm)) BPM usa el audio original", back?.fileName == back?.originalFileName && abs((back?.start ?? 1)) < 1e-6)

            // Candado cerrado: solo cambia el tempo y la grilla.
            session.edit(undoable: false) { $0.tempoAdjustsTracks = false }
            let before = session.project.tracks.first { $0.id == midiTrack.id }?.midiClips.first?.start
            session.setTempo(110)
            let after = session.project.tracks.first { $0.id == midiTrack.id }?.midiClips.first?.start
            let audioAfter = session.project.tracks.first { $0.id == audioTrack }?.clips.first
            check("Candado cerrado: cambia solo el tempo, las pistas no se mueven",
                  session.project.bpm == 110 && before == after && audioAfter?.stretch == 1 && session.tempoAdjustProgress == nil)
            session.setTempo(bpm)
            session.edit(undoable: false) { $0.tempoAdjustsTracks = true }

            // Plugins: reciben la posición del cursor (compás 5 = tiempo 16) y el tempo.
            session.seek(to: session.project.timeline.secondsPerBar * 4)
            var beat = 0.0, tempo = 0.0
            if let unit = session.audio.pluginUnit(trackID: midiTrack.id, pluginID: midiTrack.instrument?.id ?? UUID()) {
                (beat, tempo) = hostBeatAndTempo(unit)
            }
            let instrumentUnit = session.audio.pluginUnit(trackID: midiTrack.id, pluginID: midiTrack.instrument?.id ?? UUID())
            check("Los plugins reciben tempo y posición (cursor en el compás 5)", abs(beat - 16) < 1e-6 && abs(tempo - bpm) < 1e-6,
                  String(format: "tiempo %.2f a %.0f BPM", beat, tempo)
                      + " · plugin \(instrumentUnit.map { $0.name } ?? "no encontrado") en \(midiTrack.name), HostSync \(String(format: "%.2f", HostSync.shared.snapshot().beats))")
            session.play()
            await wait(1.0)
            var playingBeat = 0.0
            if let unit = session.audio.pluginUnit(trackID: midiTrack.id, pluginID: midiTrack.instrument?.id ?? UUID()) {
                playingBeat = hostBeatAndTempo(unit).beat
            }
            session.stop()
            check("Al dar Play, los plugins avanzan desde el cursor", playingBeat > 16.5 && playingBeat < 19,
                  String(format: "tiempo %.2f después de 1 s", playingBeat))
            session.seek(to: 0)
        }

        func testMonitoring(_ session: Session) async {
            guard let track = session.project.tracks.first(where: { !$0.isInstrument && !$0.isBus && !$0.inserts.isEmpty })
                    ?? session.project.tracks.first(where: { !$0.isInstrument && !$0.isBus }) else { return }
            session.edit(undoable: false) { p in
                for i in p.tracks.indices { p.tracks[i].isArmed = false; p.tracks[i].monitor = .off }
            }
            await wait(0.3)
            session.toggleMonitoring(track.id)
            let armed = session.project.tracks.first { $0.id == track.id }
            let on = await waitUntil(5) { session.audio.isMonitoringInput(trackID: track.id) }
            await wait(1)
            let level = session.audio.meters.read(track.id)
            check("Auriculares: la entrada pasa por los plugins de la pista", armed?.isArmed == true && armed?.monitor == .on && on,
                  "\(track.name) con \(track.inserts.map(\.name).joined(separator: ", ")); nivel de entrada \(String(format: "%.4f", level))")
            await snapshot("monitoreo-encendido")
            // Sigue escuchándose mientras suena la canción (para tocar encima).
            session.play()
            await wait(0.8)
            let whilePlaying = session.audio.isMonitoringInput(trackID: track.id)
            session.stop()
            check("Se escucha la entrada también mientras suena la canción", whilePlaying)
            session.toggleMonitoring(track.id)
            let off = await waitUntil(3) { !session.audio.isMonitoringInput(trackID: track.id) }
            check("Auriculares apagados: deja de escucharse la entrada", off && session.project.tracks.first { $0.id == track.id }?.monitor == .off)
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].isArmed = false } }
        }

        func testVST3(_ session: Session) async {
            let catalog = VST3Catalog.shared
            let scanned = await waitUntil(240) { !catalog.isScanning }
            check("Escaneo de plugins VST3", scanned && !catalog.plugins.isEmpty,
                  "\(catalog.plugins.count) VST3 (\(catalog.plugins(instruments: true).count) instrumentos), \(catalog.failures.count) no se pudieron leer")
            if !catalog.failures.isEmpty {
                notes_append("VST3 que no se pudieron leer: " + catalog.failures.map { "\($0.name) (\($0.reason))" }.joined(separator: ", "))
            }
            let instruments = await PluginCatalog.load(instruments: true).filter { $0.format == .vst3 }
            let effects = await PluginCatalog.load(instruments: false).filter { $0.format == .vst3 }
            check("Los VST3 aparecen en el navegador de plugins", !instruments.isEmpty && !effects.isEmpty,
                  "\(instruments.count) instrumentos y \(effects.count) efectos VST3")
            let preferred = UserDefaults.standard.string(forKey: "WorshipSelfTestVST3") ?? "Podolski"
            guard let instrument = instruments.first(where: { $0.name.localizedCaseInsensitiveContains(preferred) })
                    ?? instruments.first(where: { $0.name.localizedCaseInsensitiveContains("WorshipKeys") }) ?? instruments.first else { return }

            // Instrumento VST3 en una pista nueva.
            session.addTrack(role: .instrument)
            session.pluginPicker = nil
            guard let trackID = session.selectedTrackID else { return }
            session.pick(instrument, for: PluginPickerRequest(trackID: trackID, kind: .instruments))
            guard let ref = session.project.tracks.first(where: { $0.id == trackID })?.instrument else { return }
            let loaded = await waitUntil(30) { session.audio.pluginUnit(trackID: trackID, pluginID: ref.id) != nil }
            check("Cargar instrumento VST3 (\(instrument.name))", loaded)
            guard loaded else { return }

            // Ventana del instrumento VST3.
            let windowOK = await waitUntil(20) { PluginWindowManager.shared.controller(for: ref.id)?.didFinishLoading == true }
            await wait(1.5)
            let pw = PluginWindowManager.shared.controller(for: ref.id)
            let viewSize = pw?.pluginView?.frame.size ?? .zero
            let inner = pw?.pluginView?.subviews.first?.frame.size ?? .zero
            let content = pw?.window.contentLayoutRect.size ?? .zero
            let fits = content.width + 1 >= inner.width && content.height + 1 >= inner.height
            check("Ventana del instrumento VST3 muestra la interfaz completa", windowOK && viewSize.width > 100 && fits,
                  "contenedor \(Int(viewSize.width))×\(Int(viewSize.height)), interfaz \(Int(inner.width))×\(Int(inner.height)), ventana \(Int(content.width))×\(Int(content.height))")
            await snapshot("vst3-instrumento")
            pw?.close()

            // Tocar notas en vivo: el medidor de la pista tiene que moverse.
            // (El teclado toca las pistas armadas; si no hay ninguna, la seleccionada.)
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].isArmed = false } }
            session.selectedTrackID = trackID
            session.refreshLiveMIDI()
            await wait(0.3)
            let pitches: [UInt8] = instrument.name.localizedCaseInsensitiveContains("Drum") ? [36, 38, 42, 36] : [60, 64, 67, 72]
            var peak: Float = 0
            for pitch in pitches {
                LiveMIDIRouter.shared.handle(RawMIDI(status: 0x90, data1: pitch, data2: 120), hostTime: mach_absolute_time())
                for _ in 0..<6 {
                    await wait(0.05)
                    peak = max(peak, session.audio.meters.read(trackID))
                }
                LiveMIDIRouter.shared.handle(RawMIDI(status: 0x80, data1: pitch, data2: 0), hostTime: mach_absolute_time())
            }
            let diag = session.audio.pluginUnit(trackID: trackID, pluginID: ref.id).map { WSVST3Host.diagnostics(for: $0.auAudioUnit) } ?? [:]
            check("El instrumento VST3 suena con MIDI en vivo", peak > 0.001, String(format: "pico %.3f ", peak) + "\(diag)")

            // Efecto VST3 en la misma pista: el sonido tiene que seguir pasando.
            if let effect = effects.first(where: { $0.name.localizedCaseInsensitiveContains("Nova") })
                ?? effects.first(where: { $0.name.localizedCaseInsensitiveContains("Valhalla") }) ?? effects.first {
                session.pick(effect, for: PluginPickerRequest(trackID: trackID, kind: .effects))
                guard let fxRef = session.project.tracks.first(where: { $0.id == trackID })?.inserts.last else { return }
                let fxLoaded = await waitUntil(30) { session.audio.pluginUnit(trackID: trackID, pluginID: fxRef.id) != nil }
                let fxWindow = await waitUntil(20) { PluginWindowManager.shared.controller(for: fxRef.id)?.didFinishLoading == true }
                await wait(1.5)
                let fw = PluginWindowManager.shared.controller(for: fxRef.id)
                let fxSize = fw?.pluginView?.frame.size ?? .zero
                check("Efecto VST3 (\(effect.name)) con su ventana", fxLoaded && fxWindow && fxSize.width > 100,
                      "\(Int(fxSize.width))×\(Int(fxSize.height))")
                await snapshot("vst3-efecto")
                fw?.close()
                await wait(0.5)
                var fxPeak: Float = 0
                for pitch in pitches {
                    LiveMIDIRouter.shared.handle(RawMIDI(status: 0x90, data1: pitch, data2: 120), hostTime: mach_absolute_time())
                    for _ in 0..<6 {
                        await wait(0.05)
                        fxPeak = max(fxPeak, session.audio.meters.read(trackID))
                    }
                    LiveMIDIRouter.shared.handle(RawMIDI(status: 0x80, data1: pitch, data2: 0), hostTime: mach_absolute_time())
                }
                check("El audio pasa por el efecto VST3", fxPeak > 0.001, String(format: "pico %.3f", fxPeak))
            }

            // Estado guardado en el proyecto.
            session.saveNow()
            let saved = try? ProjectStore.load(from: session.url)
            let savedTrack = saved?.tracks.first { $0.id == trackID }
            check("Ajustes del VST3 guardados en el proyecto", savedTrack?.instrument?.state?.isEmpty == false
                  && (savedTrack?.inserts.isEmpty ?? true || savedTrack?.inserts.last?.state?.isEmpty == false),
                  "instrumento \(savedTrack?.instrument?.state?.count ?? 0) bytes, efecto \(savedTrack?.inserts.last?.state?.count ?? 0) bytes")

            // Exportar: la mezcla tiene que incluir el sonido del VST3 (render sin conexión).
            let notes = pitches.enumerated().map { i, p in
                MIDINote(pitch: Int(p), velocity: 120, start: Double(i) * 0.4, duration: 0.3)
            }
            session.edit { $0.addMIDIClip(MIDIClip(name: "Prueba VST3", start: 0, duration: 2, notes: notes), toTrack: trackID) }
            let masterBefore = session.project.masterVolumeDB
            session.edit(undoable: false) { p in
                p.masterVolumeDB = 0
                for i in p.tracks.indices where p.tracks[i].id != trackID { p.tracks[i].isMuted = true }
            }
            session.exportMix()
            let exported = await waitUntil(120) { session.exportProgress == nil && session.lastExportURL != nil }
            session.edit(undoable: false) { $0.masterVolumeDB = masterBefore }
            var exportPeak: Float = 0
            if exported, let url = session.lastExportURL, let file = try? AVAudioFile(forReading: url),
               let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(min(file.length, 48_000 * 3))) {
                try? file.read(into: buffer)
                if let data = buffer.floatChannelData {
                    for c in 0..<Int(buffer.format.channelCount) {
                        for i in 0..<Int(buffer.frameLength) { exportPeak = max(exportPeak, abs(data[c][i])) }
                    }
                }
                try? FileManager.default.removeItem(at: url)
            }
            let exportDiag = session.audio.pluginUnit(trackID: trackID, pluginID: ref.id).map { WSVST3Host.diagnostics(for: $0.auAudioUnit) } ?? [:]
            check("La exportación incluye el VST3", exported && exportPeak > 0.001, String(format: "pico %.3f ", exportPeak) + "\(exportDiag)")
            session.edit(undoable: false) { p in for i in p.tracks.indices { p.tracks[i].isMuted = false } }

            // MT-PowerDrumKit: muestra una pantalla de donación y suena después de tocar «INICIO».
            if let drums = instruments.first(where: { $0.name.localizedCaseInsensitiveContains("PowerDrumKit") }) {
                session.addTrack(role: .instrument)
                session.pluginPicker = nil
                guard let drumTrack = session.selectedTrackID else { return }
                session.pick(drums, for: PluginPickerRequest(trackID: drumTrack, kind: .instruments))
                guard let drumRef = session.project.tracks.first(where: { $0.id == drumTrack })?.instrument else { return }
                _ = await waitUntil(30) { PluginWindowManager.shared.controller(for: drumRef.id)?.didFinishLoading == true }
                await wait(2)
                if let window = PluginWindowManager.shared.controller(for: drumRef.id)?.window {
                    // Botón «INICIO», abajo a la derecha de la ventana del plugin (945×582).
                    let content = window.contentLayoutRect
                    await click(window, at: NSPoint(x: content.minX + 870, y: content.minY + 42))
                    await wait(1.5)
                    await snapshot("vst3-batería-inicio")
                    PluginWindowManager.shared.controller(for: drumRef.id)?.close()
                }
                session.selectedTrackID = drumTrack
                session.refreshLiveMIDI()
                await wait(0.5)
                var drumPeak: Float = 0
                for pitch: UInt8 in [36, 38, 42, 36, 38] {
                    LiveMIDIRouter.shared.handle(RawMIDI(status: 0x90, data1: pitch, data2: 120), hostTime: mach_absolute_time())
                    for _ in 0..<6 {
                        await wait(0.05)
                        drumPeak = max(drumPeak, session.audio.meters.read(drumTrack))
                    }
                    LiveMIDIRouter.shared.handle(RawMIDI(status: 0x80, data1: pitch, data2: 0), hostTime: mach_absolute_time())
                }
                check("MT-PowerDrumKit (VST3) suena después de «INICIO»", drumPeak > 0.001, String(format: "pico %.3f", drumPeak))
            }
        }

        /// Vitrina (-WorshipSelfTestOnly showcase): pistas con audio de ejemplo y el mezclador abierto, para la captura
        /// de la ventana principal (antes / después de un cambio de diseño).
        func showcase(_ session: Session) async {
            if let w = mainWindow {
                w.setFrame(NSRect(x: 40, y: 40, width: 1560, height: 980), display: true)
            }
            let placements: [(String, Double, Double)] = [   // (pista, inicio en compases, duración en compases)
                ("Voz", 0, 9), ("Guitarra", 1, 8), ("Piano", 4, 5), ("Pad", 2, 8), ("Coros", 2.5, 7),
            ]
            let bar = session.project.timeline.secondsPerBar
            for (i, (name, startBars, lengthBars)) in placements.enumerated() {
                guard let track = session.project.tracks.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) else { continue }
                let url = out.appendingPathComponent("vitrina-\(i).wav")
                writeDemoAudio(url, seconds: lengthBars * bar, seed: UInt64(i + 1))
                session.importAudio(urls: [url], to: track.id, at: startBars * bar)
                _ = await waitUntil(10) { session.project.tracks.first { $0.id == track.id }?.clips.isEmpty == false }
            }
            if let voice = session.project.tracks.first(where: { $0.name.localizedCaseInsensitiveContains("Voz") }) {
                session.selectedTrackID = voice.id
            }
            session.seek(to: bar * 1.5)
            session.edit(undoable: false) { $0.masterVolumeDB = 0 }   // sin reproducir: no suena nada
            // Mezclador alto para la captura (se devuelve la altura que tenía el usuario).
            let defaults = UserDefaults.standard
            let previousMixerHeight = defaults.object(forKey: "editor.mixerHeight")
            defaults.set(430.0, forKey: "editor.mixerHeight")
            defer {
                if let previousMixerHeight { defaults.set(previousMixerHeight, forKey: "editor.mixerHeight") }
                else { defaults.removeObject(forKey: "editor.mixerHeight") }
            }
            NotificationCenter.default.post(name: .worshipToggleMixer, object: nil)
            await wait(2.5)
            await snapshot("ventana-principal")
            check("Vitrina: clips de ejemplo cargados", session.project.tracks.filter { !$0.clips.isEmpty }.count >= 4)
        }

        /// Audio de ejemplo: ruido con frases y respiraciones (para que se vea una forma de onda real).
        func writeDemoAudio(_ url: URL, seconds: Double, seed: UInt64) {
            let rate = 44_100.0
            guard let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
                  let file = try? AVAudioFile(forWriting: url, settings: format.settings),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(seconds * rate)) else { return }
            buffer.frameLength = buffer.frameCapacity
            var state = seed &* 0x9E3779B97F4A7C15
            func rnd() -> Float {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return Float((state >> 40) & 0xFFFF) / 32768 - 1
            }
            let data = buffer.floatChannelData![0]
            var phrase: Float = 0.5
            for i in 0..<Int(buffer.frameLength) {
                let t = Double(i) / rate
                if i % 11025 == 0 { phrase = 0.25 + abs(rnd()) * 0.75 }
                let syllable = Float(0.55 + 0.45 * sin(t * 2 * .pi * (1.7 + Double(seed) * 0.3)))
                let breath: Float = (t.truncatingRemainder(dividingBy: 4) > 3.6) ? 0.06 : 1
                data[i] = rnd() * 0.5 * phrase * syllable * breath
            }
            try? file.write(from: buffer)
        }

        func notes_append(_ s: String) { notes.append(s.trimmingCharacters(in: .whitespacesAndNewlines)) }

        func finish() {
            let url = app.session?.url
            app.closeSession()
            if let url, url.lastPathComponent.hasPrefix("Prueba automática DAW") {
                try? FileManager.default.removeItem(at: url)
                // Su carpeta de exportaciones (y "Exportaciones" si quedó vacía).
                let exports = url.deletingLastPathComponent().appendingPathComponent("Exportaciones", isDirectory: true)
                try? FileManager.default.removeItem(at: exports.appendingPathComponent(url.deletingPathExtension().lastPathComponent))
                if (try? FileManager.default.contentsOfDirectory(atPath: exports.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: exports)
                }
            }
            let failed = results.filter { ($0["ok"] as? Bool) != true }.count
            let report: [String: Any] = ["passed": results.count - failed, "failed": failed, "results": results, "notes": notes]
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: out.appendingPathComponent("report.json"))
            }
            NSApp.terminate(nil)
        }
    }
}

private extension Process {
    static func run(_ path: String, _ args: [String]) -> String? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        do { try p.run() } catch { return nil }
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
#endif
