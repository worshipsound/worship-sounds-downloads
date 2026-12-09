import XCTest
@testable import WorshipDAWCore

final class TimelineTests: XCTestCase {
    func testBarBeatAt72BPM() {
        let t = Timeline(bpm: 72, beatsPerBar: 4)
        XCTAssertEqual(t.secondsPerBeat, 60.0 / 72.0, accuracy: 1e-9)
        XCTAssertEqual(t.barBeatString(at: 0), "1.1.00")
        XCTAssertEqual(t.barBeat(at: t.secondsPerBar).bar, 2)
        XCTAssertEqual(t.barBeat(at: t.secondsPerBeat * 6).beat, 3)
    }

    func testSnap() {
        let t = Timeline(bpm: 120, beatsPerBar: 4)
        XCTAssertEqual(t.snap(0.26), 0.5, accuracy: 1e-9)
        XCTAssertEqual(t.snap(0.24), 0.0, accuracy: 1e-9)
        XCTAssertEqual(t.snap(1.1, division: 4), 2.0, accuracy: 1e-9)
    }

    func testTimecode() {
        XCTAssertEqual(Timeline.timecode(83.5), "1:23.500")
    }
}

final class EditingTests: XCTestCase {
    private func projectWithClip() -> (Project, UUID, UUID) {
        var p = Project(name: "Test", bpm: 120)
        let track = p.addTrack(name: "Voz")
        let clip = Clip(name: "Toma 1", fileName: "a.caf", start: 2, offset: 0, duration: 10)
        p.addClip(clip, toTrack: track.id)
        return (p, track.id, clip.id)
    }

    func testSplit() {
        var (p, _, clipID) = projectWithClip()
        let rightID = p.splitClip(clipID, at: 5)
        XCTAssertNotNil(rightID)
        let clips = p.tracks[0].clips
        XCTAssertEqual(clips.count, 2)
        XCTAssertEqual(clips[0].duration, 3, accuracy: 1e-9)
        XCTAssertEqual(clips[1].start, 5, accuracy: 1e-9)
        XCTAssertEqual(clips[1].offset, 3, accuracy: 1e-9)
        XCTAssertEqual(clips[1].duration, 7, accuracy: 1e-9)
        XCTAssertNil(p.splitClip(clipID, at: 100))
    }

    func testTrimRespectsSource() {
        var (p, _, clipID) = projectWithClip()
        p.trimClipStart(clipID, to: 4)
        XCTAssertEqual(p.tracks[0].clips[0].offset, 2, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[0].clips[0].duration, 8, accuracy: 1e-9)
        // No se puede extender antes del inicio del archivo
        p.trimClipStart(clipID, to: 0)
        XCTAssertEqual(p.tracks[0].clips[0].start, 2, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[0].clips[0].offset, 0, accuracy: 1e-9)
        // Ni después del final del archivo
        p.trimClipEnd(clipID, to: 100)
        XCTAssertEqual(p.tracks[0].clips[0].end, 12, accuracy: 1e-9)
    }

    func testMoveBetweenTracks() {
        var (p, _, clipID) = projectWithClip()
        let other = p.addTrack(name: "Coros")
        p.moveClip(clipID, to: 8, trackID: other.id)
        XCTAssertTrue(p.tracks[0].clips.isEmpty)
        XCTAssertEqual(p.tracks[1].clips.first?.start, 8)
    }

    func testSoloLogic() {
        var p = Project(name: "Solo")
        p.addTrack(name: "A")
        p.addTrack(name: "B")
        XCTAssertTrue(p.isAudible(p.tracks[0]))
        p.tracks[1].isSolo = true
        XCTAssertFalse(p.isAudible(p.tracks[0]))
        XCTAssertTrue(p.isAudible(p.tracks[1]))
    }

    func testSectionsAndNavigation() {
        let p = ProjectTemplate.fullBand.makeProject(name: "Gracia", bpm: 60)
        // 60 BPM, 4/4 → 4 s por compás. Intro 4 compases = 16 s.
        XCTAssertEqual(p.sections.first?.kind, .intro)
        XCTAssertEqual(p.sections.first?.length ?? 0, 16, accuracy: 1e-9)
        XCTAssertEqual(p.section(at: 17)?.name, "Verso 1")
        XCTAssertEqual(p.nextSection(after: 0)?.name, "Verso 1")
        XCTAssertEqual(p.previousSection(before: 16.5)?.kind, .intro)
        XCTAssertEqual(p.previousSection(before: 20)?.name, "Verso 1")
    }

    func testMoveTracks() {
        var p = Project(name: "Orden")
        ["A", "B", "C", "D"].forEach { p.addTrack(name: $0) }
        p.moveTracks(from: IndexSet(integer: 0), to: 3)
        XCTAssertEqual(p.tracks.map(\.name), ["B", "C", "A", "D"])
    }
}

final class StoreTests: XCTestCase {
    func testRoundTrip() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ProjectStore(rootURL: root)
        let project = ProjectTemplate.multitracks.makeProject(name: "Way Maker / Live", bpm: 68, key: "E")
        let url = try store.create(project)
        XCTAssertEqual(url.pathExtension, "worship")
        XCTAssertFalse(url.lastPathComponent.contains("/"))
        let loaded = try ProjectStore.load(from: url)
        XCTAssertEqual(loaded.name, project.name)
        XCTAssertEqual(loaded.tracks.count, project.tracks.count)
        XCTAssertEqual(try store.list().count, 1)
        let second = try store.create(project)
        XCTAssertNotEqual(url, second)
    }
}

final class ReaperParityTests: XCTestCase {
    func testMarkersNumberingAndNavigation() {
        var p = ProjectTemplate.fullBand.makeProject(name: "M", bpm: 60)
        p.addMarker(at: 10)
        p.addMarker(at: 5)
        XCTAssertEqual(p.markers.map(\.number), [2, 1])
        p.removeMarker(p.marker(number: 1)!.id)
        XCTAssertEqual(p.addMarker(at: 30).number, 1)
        // Quedan los marcadores 2 (5 s) y 1 (30 s); las secciones empiezan en 0, 16, 48…
        XCTAssertEqual(p.marker(number: 1)?.time, 30)
        XCTAssertEqual(p.nextStop(after: 0), 5)
        XCTAssertEqual(p.nextStop(after: 5), 16)
        XCTAssertEqual(p.previousStop(before: 16), 5)
    }

    func testTrackInputChannelMap() {
        XCTAssertEqual(TrackInput.mono(2).channelMap, [2, 2])
        XCTAssertEqual(TrackInput.stereo(0).channelMap, [0, 1])
        XCTAssertNil(TrackInput.off.channelMap)
        var p = Project(name: "In")
        p.addTrack(name: "A"); p.addTrack(name: "B")
        p.tracks[0].isArmed = true; p.tracks[0].input = .mono(3)
        p.tracks[1].isArmed = true; p.tracks[1].input = .stereo(4)
        XCTAssertEqual(p.highestArmedInputChannel, 5)
    }

    func testDecodesProjectsSavedBeforeNewFields() throws {
        let json = """
        {"version":1,"id":"\(UUID().uuidString)","name":"Viejo","bpm":70,"beatsPerBar":4,"key":"D",
         "sampleRate":48000,"sections":[],"loop":{"start":0,"end":8,"isEnabled":false},
         "isClickEnabled":true,"clickVolumeDB":-6,"masterVolumeDB":0,
         "createdAt":"2026-11-11T10:00:00Z","modifiedAt":"2026-11-11T10:00:00Z",
         "tracks":[{"id":"\(UUID().uuidString)","name":"Voz","color":"violet","role":"audio","volumeDB":0,"pan":0,
           "isMuted":false,"isSolo":false,"isArmed":false,"eq":{"lowGain":0,"midGain":0,"highGain":0,"isEnabled":true},
           "inserts":[],"clips":[]}]}
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let p = try decoder.decode(Project.self, from: Data(json.utf8))
        XCTAssertEqual(p.name, "Viejo")
        XCTAssertTrue(p.markers.isEmpty)
        XCTAssertEqual(p.tracks.first?.input, .mono(0))
        XCTAssertEqual(p.tracks.first?.monitor, .off)
    }

    func testMonitorModes() {
        XCTAssertFalse(MonitorMode.on.isMonitoring(armed: false, playing: false, recording: false))
        XCTAssertTrue(MonitorMode.on.isMonitoring(armed: true, playing: true, recording: false))
        // Estilo cinta: al reproducir se oye lo grabado, al grabar o detenido se oye la entrada.
        XCTAssertFalse(MonitorMode.auto.isMonitoring(armed: true, playing: true, recording: false))
        XCTAssertTrue(MonitorMode.auto.isMonitoring(armed: true, playing: true, recording: true))
        XCTAssertTrue(MonitorMode.auto.isMonitoring(armed: true, playing: false, recording: false))
        XCTAssertFalse(MonitorMode.off.isMonitoring(armed: true, playing: false, recording: true))
    }

    func testRecordingAlignment() {
        // Grabación que arrancó 0,25 s después del inicio de la reproducción, con 12 ms de latencia,
        // reproduciendo desde -2 s (cuenta previa) y cursor en 0: el ítem empieza en 0.
        let a = RecordingAlignment.compute(playFrom: -2, editCursor: 0, captureDelay: 0.25, latency: 0.012)
        XCTAssertEqual(a.start, 0, accuracy: 1e-9)
        // El archivo empezó en -1,762 s de la línea de tiempo: hay que saltar 1,762 s del archivo.
        XCTAssertEqual(a.fileOffset, 1.762, accuracy: 1e-9)
        // Sin cuenta previa: el ítem empieza en el cursor menos la latencia compensada.
        let b = RecordingAlignment.compute(playFrom: 10, editCursor: 10, captureDelay: 0.05, latency: 0.02)
        XCTAssertEqual(b.start, 10.03, accuracy: 1e-9)
        XCTAssertEqual(b.fileOffset, 0, accuracy: 1e-9)
    }
}


final class MIDITests: XCTestCase {
    func testRecordedEventsBecomeNotes() {
        let ev: [TimedMIDIEvent] = [
            .init(time: -0.5, status: 0x90, data1: 60, data2: 100),   // empezó en la cuenta previa
            .init(time: 0.2, status: 0x80, data1: 60, data2: 0),
            .init(time: 1.0, status: 0x90, data1: 64, data2: 90),
            .init(time: 1.5, status: 0x90, data1: 64, data2: 0),      // note on con velocidad 0 = off
            .init(time: 2.0, status: 0x91, data1: 67, data2: 80),     // canal 2, queda sonando
        ]
        let notes = MIDIRecording.notes(from: ev, start: 0, end: 3)
        XCTAssertEqual(notes.count, 3)
        XCTAssertEqual(notes[0].pitch, 60)
        XCTAssertEqual(notes[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(notes[0].duration, 0.2, accuracy: 1e-9)
        XCTAssertEqual(notes[1].duration, 0.5, accuracy: 1e-9)
        XCTAssertEqual(notes[2].channel, 2)
        XCTAssertEqual(notes[2].duration, 1.0, accuracy: 1e-9)
    }

    func testPlaybackEventsAndClipOps() {
        var p = Project(name: "MIDI")
        let keys = p.addTrack(name: "Keys", role: .instrument)
        let clip = MIDIClip(name: "Pad", start: 4, duration: 2,
                            notes: [MIDINote(pitch: 60, velocity: 100, start: 0, duration: 1),
                                    MIDINote(pitch: 64, velocity: 100, start: 1.5, duration: 1)])
        p.addMIDIClip(clip, toTrack: keys.id)
        let ev = MIDIRecording.playbackEvents(for: p.tracks[0].midiClips[0], from: 0)
        XCTAssertEqual(ev.count, 4)
        XCTAssertEqual(ev.last?.time ?? 0, 6, accuracy: 1e-9)   // la segunda nota se corta al final del ítem
        XCTAssertEqual(MIDIRecording.playbackEvents(for: clip, from: 5).count, 2)
        XCTAssertEqual(p.contentEnd, 6, accuracy: 1e-9)
        let dup = p.duplicateMIDIClip(clip.id)
        XCTAssertNotNil(dup)
        XCTAssertEqual(p.tracks[0].midiClips.count, 2)
        p.removeMIDIClip(clip.id)
        XCTAssertEqual(p.tracks[0].midiClips.first?.start, 6)
    }
}


final class PianoRollTests: XCTestCase {
    private func clip() -> MIDIClip {
        MIDIClip(name: "Keys", start: 1, duration: 4, notes: [
            MIDINote(pitch: 60, velocity: 90, start: 0.12, duration: 0.4),
            MIDINote(pitch: 64, velocity: 90, start: 1.04, duration: 0.3),
            MIDINote(pitch: 67, velocity: 90, start: 1.96, duration: 0.9),
        ])
    }

    func testGridSeconds() {
        let t = Timeline(bpm: 120, beatsPerBar: 4)
        XCTAssertEqual(MIDIGrid.sixteenth.seconds(in: t), 0.125, accuracy: 1e-9)
        XCTAssertEqual(MIDIGrid.eighthTriplet.seconds(in: t), 1.0 / 6, accuracy: 1e-9)
        XCTAssertEqual(MIDIGrid.bar.seconds(in: Timeline(bpm: 60, beatsPerBar: 3)), 3, accuracy: 1e-9)
    }

    func testQuantizeUsesProjectGrid() {
        var c = clip()
        // El ítem empieza en 1 s; la grilla de 0,5 s es del proyecto: 1,12 → 1,0 (relativo 0).
        c.quantize(grid: 0.5)
        XCTAssertEqual(c.notes.map(\.start), [0, 1, 2])
        var half = clip()
        half.quantize(grid: 0.5, strength: 0.5)
        XCTAssertEqual(half.notes[0].start, 0.06, accuracy: 1e-9)
        var lengths = clip()
        lengths.quantize(grid: 0.5, lengths: true)
        XCTAssertEqual(lengths.notes.map(\.duration), [0.5, 0.5, 1.0])
    }

    func testEditingOperations() {
        var c = clip()
        let first = c.notes[0].id
        c.transpose([first], semitones: 12)
        XCTAssertEqual(c.notes[0].pitch, 72)
        c.legato()
        XCTAssertEqual(c.notes[0].duration, 1.04 - 0.12, accuracy: 1e-9)
        XCTAssertEqual(c.notes[2].duration, 4 - 1.96, accuracy: 1e-9)
        c.move([c.notes[2].id], by: 3, semitones: -1)
        XCTAssertEqual(c.notes.last?.pitch, 66)
        XCTAssertGreaterThan(c.duration, 4)   // el ítem se alarga para contener la nota
        let new = c.duplicateNotes([first])
        XCTAssertEqual(new.count, 1)
        XCTAssertEqual(c.notes.count, 4)
        c.removeNotes(new)
        c.setVelocity([first], to: 200)
        XCTAssertEqual(c.notes.first { $0.id == first }?.velocity, 127)
        XCTAssertEqual(MIDINote.name(for: 60), "Do4")
        XCTAssertTrue(MIDINote.isBlackKey(61))
    }
}

final class StandardMIDIFileTests: XCTestCase {
    func testVariableLengthQuantities() {
        XCTAssertEqual(StandardMIDIFile.vlq(0), [0x00])
        XCTAssertEqual(StandardMIDIFile.vlq(0x7F), [0x7F])
        XCTAssertEqual(StandardMIDIFile.vlq(0x80), [0x81, 0x00])
        XCTAssertEqual(StandardMIDIFile.vlq(0x3FFF), [0xFF, 0x7F])
        XCTAssertEqual(StandardMIDIFile.vlq(0x200000), [0x81, 0x80, 0x80, 0x00])
    }

    func testHeaderIsFormatZeroWithOneTrack() {
        let data = StandardMIDIFile.data(notes: [], bpm: 120, beatsPerBar: 4, name: "Vacío")
        let b = [UInt8](data)
        XCTAssertEqual(Array(b[0..<4]), Array("MThd".utf8))
        XCTAssertEqual(Array(b[8..<14]), [0, 0, 0, 1, 0x03, 0xC0])   // formato 0, 1 pista, 960 ppq
        XCTAssertEqual(Array(b[14..<18]), Array("MTrk".utf8))
        XCTAssertEqual(Array(b.suffix(3)), [0xFF, 0x2F, 0x00])
    }

    func testRoundTripKeepsNotesTempoAndName() throws {
        let spb = 60.0 / 90.0
        let notes = [
            MIDINote(pitch: 60, velocity: 100, start: 0, duration: spb),
            MIDINote(pitch: 64, velocity: 80, start: spb, duration: spb / 2),
            MIDINote(pitch: 36, velocity: 127, channel: 10, start: spb * 2, duration: spb / 4),
            // Misma nota pegada a la anterior: el note off debe ir antes que el note on.
            MIDINote(pitch: 64, velocity: 70, start: spb * 1.5, duration: spb / 2),
        ]
        let data = StandardMIDIFile.data(notes: notes, bpm: 90, beatsPerBar: 4, name: "Teclado · Toma 1")
        let read = try StandardMIDIFile.read(data, secondsPerBeat: spb)
        XCTAssertEqual(read.name, "Teclado · Toma 1")
        XCTAssertEqual(read.fileBPM ?? 0, 90, accuracy: 0.01)
        XCTAssertEqual(read.notes.count, 4)
        let sorted = notes.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        for (a, b) in zip(read.notes, sorted) {
            XCTAssertEqual(a.pitch, b.pitch)
            XCTAssertEqual(a.velocity, b.velocity)
            XCTAssertEqual(a.channel, b.channel)
            XCTAssertEqual(a.start, b.start, accuracy: 0.001)
            XCTAssertEqual(a.duration, b.duration, accuracy: 0.001)
        }
    }

    func testImportFollowsProjectTempo() throws {
        // Una negra en un archivo a 120 BPM dura 1 tiempo también en un proyecto a 60 BPM.
        let data = StandardMIDIFile.data(notes: [MIDINote(pitch: 60, velocity: 100, start: 0.5, duration: 0.5)],
                                         bpm: 120, beatsPerBar: 4, name: "x")
        let read = try StandardMIDIFile.read(data, secondsPerBeat: 1.0)
        XCTAssertEqual(read.notes.first?.start ?? 0, 1.0, accuracy: 1e-6)
        XCTAssertEqual(read.notes.first?.duration ?? 0, 1.0, accuracy: 1e-6)
    }

    func testReadsRunningStatusAndNoteOnZeroVelocity() throws {
        // Formato 0, 96 ppq: nota 60 y 62 con running status; note on vel 0 como note off.
        let track: [UInt8] = [0x00, 0x90, 60, 100,  0x00, 62, 90,  0x60, 60, 0,  0x30, 62, 0,  0x00, 0xFF, 0x2F, 0x00]
        var bytes: [UInt8] = Array("MThd".utf8) + [0, 0, 0, 6, 0, 0, 0, 1, 0, 96]
        bytes += Array("MTrk".utf8) + [0, 0, 0, UInt8(track.count)] + track
        let read = try StandardMIDIFile.read(Data(bytes), secondsPerBeat: 0.5)
        XCTAssertEqual(read.notes.map(\.pitch), [60, 62])
        XCTAssertEqual(read.notes[0].duration, 0.5, accuracy: 1e-9)        // 96 ticks = 1 tiempo
        XCTAssertEqual(read.notes[1].duration, 0.75, accuracy: 1e-9)       // 144 ticks
        XCTAssertEqual(read.notes[1].velocity, 90)
    }

    func testRejectsOtherFiles() {
        XCTAssertThrowsError(try StandardMIDIFile.read(Data("hola".utf8), secondsPerBeat: 1))
        var bytes: [UInt8] = Array("MThd".utf8) + [0, 0, 0, 6, 0, 0, 0, 1, 0xE7, 0x28]   // SMPTE
        bytes += Array("MTrk".utf8) + [0, 0, 0, 0]
        XCTAssertThrowsError(try StandardMIDIFile.read(Data(bytes), secondsPerBeat: 1)) { error in
            XCTAssertEqual(error as? StandardMIDIFile.ReadError, .unsupportedTimeDivision)
        }
    }

    func testExportNotesClipAndTrack() {
        var p = Project(name: "T", bpm: 120)
        let track = p.addTrack(name: "Piano", role: .instrument)
        let clip = MIDIClip(name: "A", start: 4, duration: 2, notes: [
            MIDINote(pitch: 60, velocity: 100, start: 0.5, duration: 3),   // se recorta al final del ítem
            MIDINote(pitch: 62, velocity: 100, start: 2.5, duration: 1),   // fuera del ítem: no se exporta
        ])
        p.addMIDIClip(clip, toTrack: track.id)
        let clipNotes = p.midiExportNotes(clipID: clip.id) ?? []
        XCTAssertEqual(clipNotes.count, 1)
        XCTAssertEqual(clipNotes[0].duration, 1.5, accuracy: 1e-9)
        let trackNotes = p.midiExportNotes(trackID: track.id) ?? []
        XCTAssertEqual(trackNotes.first?.start ?? 0, 4.5, accuracy: 1e-9)
    }
}

final class LiveMIDIRecordingTests: XCTestCase {
    func testHeldNotesEndAtCurrentPosition() {
        // Vista previa mientras se graba: una nota todavía apretada llega hasta la posición actual.
        let events = [TimedMIDIEvent(time: 10.2, status: 0x90, data1: 60, data2: 100),
                      TimedMIDIEvent(time: 10.4, status: 0x90, data1: 64, data2: 90),
                      TimedMIDIEvent(time: 10.6, status: 0x80, data1: 60, data2: 0)]
        let notes = MIDIRecording.notes(from: events, start: 10, end: 11)
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes[0].duration, 0.4, accuracy: 1e-9)
        XCTAssertEqual(notes[1].start, 0.4, accuracy: 1e-9)
        XCTAssertEqual(notes[1].duration, 0.6, accuracy: 1e-9)
    }
}

final class MIDIClipTrimTests: XCTestCase {
    private func project() -> (Project, UUID) {
        var p = Project(name: "T", bpm: 120)
        let track = p.addTrack(name: "Piano", role: .instrument)
        let clip = MIDIClip(name: "A", start: 4, duration: 4, notes: [
            MIDINote(pitch: 60, velocity: 100, start: 0, duration: 0.5),
            MIDINote(pitch: 62, velocity: 100, start: 1, duration: 0.5),
            MIDINote(pitch: 64, velocity: 100, start: 2, duration: 0.5),
        ])
        p.addMIDIClip(clip, toTrack: track.id)
        return (p, clip.id)
    }

    func testTrimStartKeepsNotesInPlace() {
        var (p, id) = project()
        p.trimMIDIClipStart(id, to: 5)
        let clip = p.tracks[0].midiClips[0]
        XCTAssertEqual(clip.start, 5, accuracy: 1e-9)
        XCTAssertEqual(clip.duration, 3, accuracy: 1e-9)
        XCTAssertEqual(clip.notes.map(\.pitch), [62, 64])               // la primera nota quedó afuera
        XCTAssertEqual(clip.notes[0].start, 0, accuracy: 1e-9)          // 62 sigue sonando en el segundo 5
        XCTAssertEqual(clip.start + clip.notes[1].start, 6, accuracy: 1e-9)
    }

    func testExtendStartAddsSpace() {
        var (p, id) = project()
        p.trimMIDIClipStart(id, to: 3)
        let clip = p.tracks[0].midiClips[0]
        XCTAssertEqual(clip.duration, 5, accuracy: 1e-9)
        XCTAssertEqual(clip.notes.count, 3)
        XCTAssertEqual(clip.start + clip.notes[0].start, 4, accuracy: 1e-9)
    }

    func testTrimStartIsClamped() {
        var (p, id) = project()
        p.trimMIDIClipStart(id, to: 100, minimumLength: 0.25)
        XCTAssertEqual(p.tracks[0].midiClips[0].duration, 0.25, accuracy: 1e-9)
        var (q, id2) = project()
        q.trimMIDIClipStart(id2, to: -10)
        XCTAssertEqual(q.tracks[0].midiClips[0].start, 0, accuracy: 1e-9)
    }
}

final class RoutingTests: XCTestCase {
    private func project() -> (Project, voice: UUID, piano: UUID, reverb: UUID) {
        var p = Project(name: "Envíos")
        let voice = p.addTrack(name: "Voz").id
        let piano = p.addTrack(name: "Piano").id
        let reverb = p.addTrack(name: "Reverb", role: .bus).id
        return (p, voice, piano, reverb)
    }

    func testAddAndRemoveSends() {
        var (p, voice, piano, reverb) = project()
        XCTAssertNotNil(p.addSend(from: voice, to: reverb, volumeDB: -6))
        XCTAssertNotNil(p.addSend(from: piano, to: reverb))
        XCTAssertNil(p.addSend(from: voice, to: reverb), "no dos envíos iguales")
        XCTAssertEqual(Set(p.sources(of: reverb).map(\.id)), [voice, piano])
        XCTAssertEqual(p.send(from: voice, to: reverb)?.volumeDB ?? 0, -6, accuracy: 1e-9)
        XCTAssertEqual(p.send(from: piano, to: reverb)?.volumeDB ?? 0, TrackSend.defaultVolumeDB, accuracy: 1e-9,
                       "un envío nuevo no nace a 0 dB (sumaría la mezcla entera otra vez)")
        p.removeSend(from: piano, to: reverb)
        XCTAssertEqual(p.sources(of: reverb).map(\.id), [voice])
    }

    func testNoCycles() {
        var (p, voice, piano, reverb) = project()
        XCTAssertFalse(p.canAddSend(from: voice, to: voice))
        p.addSend(from: voice, to: reverb)
        p.addSend(from: reverb, to: piano)
        XCTAssertFalse(p.canAddSend(from: piano, to: voice), "voz → reverb → piano → voz sería un circuito")
        XCTAssertFalse(p.canAddSend(from: reverb, to: voice))
    }

    func testRemovingDestinationRemovesSends() {
        var (p, voice, _, reverb) = project()
        p.addSend(from: voice, to: reverb)
        p.removeTrack(reverb)
        XCTAssertTrue(p.tracks[0].sends.isEmpty)
    }

    func testSoloKeepsTheReverbOfTheSoloedTrack() {
        var (p, voice, piano, reverb) = project()
        p.addSend(from: voice, to: reverb)
        p.addSend(from: piano, to: reverb)
        p.tracks[0].isSolo = true                                     // solo de la voz
        let reverbTrack = p.tracks[2]
        XCTAssertTrue(p.isAudible(reverbTrack), "la reverb recibe de la voz en solo")
        XCTAssertFalse(p.isAudible(p.tracks[1]))
        XCTAssertTrue(p.isSendAudible(p.tracks[0].sends[0], from: p.tracks[0]))
        XCTAssertFalse(p.isSendAudible(p.tracks[1].sends[0], from: p.tracks[1]), "el piano no está en solo")
        // Solo de la reverb: se escuchan sus envíos, no la salida directa de las pistas.
        p.tracks[0].isSolo = false
        p.tracks[2].isSolo = true
        XCTAssertFalse(p.isAudible(p.tracks[0]))
        XCTAssertTrue(p.isSendAudible(p.tracks[0].sends[0], from: p.tracks[0]))
        _ = piano
    }

    func testMutedSourceMutesItsSends() {
        var (p, voice, _, reverb) = project()
        p.addSend(from: voice, to: reverb)
        p.tracks[0].isMuted = true
        XCTAssertFalse(p.isSendAudible(p.tracks[0].sends[0], from: p.tracks[0]))
    }

    func testOldProjectsWithoutSendsStillOpen() throws {
        var (p, voice, _, reverb) = project()
        p.addSend(from: voice, to: reverb)
        p.masterInserts = [PluginRef(name: "Limiter", manufacturerName: "Apple", componentType: 1, componentSubType: 2, componentManufacturer: 3)]
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertEqual(back.tracks[0].sends.count, 1)
        XCTAssertEqual(back.masterInserts.count, 1)
        // Un proyecto sin esos campos sigue abriendo.
        var json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        json["masterInserts"] = nil
        var tracks = json["tracks"] as! [[String: Any]]
        tracks[0]["sends"] = nil
        json["tracks"] = tracks
        let old = try JSONDecoder().decode(Project.self, from: JSONSerialization.data(withJSONObject: json))
        XCTAssertTrue(old.masterInserts.isEmpty)
        XCTAssertTrue(old.tracks[0].sends.isEmpty)
    }
}

final class TempoTests: XCTestCase {
    private func project() -> Project {
        var p = Project(name: "Tempo", bpm: 120)          // 2 s por compás
        let audio = p.addTrack(name: "Voz")
        p.addClip(Clip(name: "Toma", fileName: "voz.caf", start: 4, offset: 1, duration: 6, sourceDuration: 10), toTrack: audio.id)
        let keys = p.addTrack(name: "Piano", role: .instrument)
        p.addMIDIClip(MIDIClip(name: "A", start: 2, duration: 4, notes: [MIDINote(pitch: 60, velocity: 100, start: 1, duration: 0.5)]),
                      toTrack: keys.id)
        p.sections = [SongSection(kind: .verse, start: 0, length: 16)]
        p.markers = [Marker(number: 1, time: 8)]
        p.loop = LoopRegion(start: 4, end: 8, isEnabled: true)
        return p
    }

    func testAdjustKeepsEverythingOnTheSameBar() {
        var p = project()
        let barBefore = p.timeline.barBeat(at: p.tracks[1].midiClips[0].start).bar
        p.setTempo(60, adjustTracks: true)                 // la mitad de rápido: todo dura el doble
        XCTAssertEqual(p.bpm, 60)
        XCTAssertEqual(p.timeline.barBeat(at: p.tracks[1].midiClips[0].start).bar, barBefore)
        XCTAssertEqual(p.tracks[1].midiClips[0].start, 4, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[1].midiClips[0].notes[0].start, 2, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[1].midiClips[0].notes[0].duration, 1, accuracy: 1e-9)
        XCTAssertEqual(p.sections[0].length, 32, accuracy: 1e-9)
        XCTAssertEqual(p.markers[0].time, 16, accuracy: 1e-9)
        XCTAssertEqual(p.loop.end, 16, accuracy: 1e-9)
        let clip = p.tracks[0].clips[0]
        XCTAssertEqual(clip.start, 8, accuracy: 1e-9)
        XCTAssertEqual(clip.duration, 12, accuracy: 1e-9)
        XCTAssertEqual(clip.offset, 2, accuracy: 1e-9)
        XCTAssertEqual(clip.stretch, 2, accuracy: 1e-9)
        XCTAssertEqual(clip.originalFileName, "voz.caf")
        XCTAssertEqual(clip.requiredFileName, "voz@x2.00000.caf")
        XCTAssertEqual(p.pendingStretches.map(\.target), ["voz@x2.00000.caf"])
    }

    func testOnlyGridDoesNotMoveTracks() {
        var p = project()
        p.setTempo(90, adjustTracks: false)
        XCTAssertEqual(p.bpm, 90)
        XCTAssertEqual(p.tracks[0].clips[0].start, 4, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[1].midiClips[0].start, 2, accuracy: 1e-9)
        XCTAssertEqual(p.markers[0].time, 8, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[0].clips[0].stretch, 1)
        XCTAssertTrue(p.pendingStretches.isEmpty)
    }

    func testBackToOriginalTempoUsesTheOriginalFile() {
        var p = project()
        p.setTempo(100, adjustTracks: true)
        p.applyStretchedFiles { _ in true }
        XCTAssertNotEqual(p.tracks[0].clips[0].fileName, "voz.caf")
        p.setTempo(120, adjustTracks: true)
        XCTAssertEqual(p.tracks[0].clips[0].stretch, 1, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[0].clips[0].requiredFileName, "voz.caf")
        p.applyStretchedFiles { _ in true }
        XCTAssertEqual(p.tracks[0].clips[0].fileName, "voz.caf")
        XCTAssertEqual(p.tracks[0].clips[0].start, 4, accuracy: 1e-9)
    }

    func testOldClipsDecodeWithoutStretch() throws {
        let json = #"{"id":"6B1D3C47-6C3B-4E4E-9E0A-2F1C33B3A001","name":"a","fileName":"a.caf","start":1,"offset":0,"duration":2,"sourceDuration":2,"gainDB":0}"#
        let clip = try JSONDecoder().decode(Clip.self, from: Data(json.utf8))
        XCTAssertEqual(clip.stretch, 1)
        XCTAssertNil(clip.sourceFileName)
    }
}

final class EditingLikeReaperTests: XCTestCase {
    private func project() -> Project {
        var p = Project(name: "Edición", bpm: 120)
        let voz = p.addTrack(name: "Voz")
        let keys = p.addTrack(name: "Piano", role: .instrument)
        p.addTrack(name: "Guitarra")
        p.addClip(Clip(name: "voz", fileName: "voz.caf", start: 2, offset: 1, duration: 8, sourceDuration: 20), toTrack: voz.id)
        p.addMIDIClip(MIDIClip(name: "acordes", start: 0, duration: 4, notes: [
            MIDINote(pitch: 60, velocity: 100, start: 0, duration: 1),
            MIDINote(pitch: 64, velocity: 100, start: 1.5, duration: 1),   // cruza el corte en 2
            MIDINote(pitch: 67, velocity: 100, start: 3, duration: 0.5),
        ]), toTrack: keys.id)
        return p
    }

    func testSplitMIDICutsNotesThatCross() throws {
        var p = project()
        let id = p.tracks[1].midiClips[0].id
        let right = try XCTUnwrap(p.splitMIDIClip(id, at: 2))
        let left = p.tracks[1].midiClips[0]
        let r = try XCTUnwrap(p.tracks[1].midiClips.first { $0.id == right })
        XCTAssertEqual(left.duration, 2, accuracy: 1e-9)
        XCTAssertEqual(left.notes.map(\.pitch), [60, 64])
        XCTAssertEqual(left.notes[1].duration, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.start, 2, accuracy: 1e-9)
        XCTAssertEqual(r.notes.map(\.pitch), [64, 67])
        XCTAssertEqual(r.notes[0].start, 0, accuracy: 1e-9)
        XCTAssertEqual(r.notes[0].duration, 0.5, accuracy: 1e-9)
        XCTAssertEqual(r.notes[1].start, 1, accuracy: 1e-9)
    }

    func testSplitAllIncludesMIDI() {
        var p = project()
        p.splitAll(at: 3)
        XCTAssertEqual(p.tracks[0].clips.count, 2)
        XCTAssertEqual(p.tracks[1].midiClips.count, 2)
    }

    func testCopyPasteKeepsRelativePlaces() throws {
        var p = project()
        let audio = p.tracks[0].clips[0].id, midi = p.tracks[1].midiClips[0].id
        let clipboard = try XCTUnwrap(p.copyItems([audio, midi]))
        XCTAssertEqual(clipboard.length, 10, accuracy: 1e-9)      // de 0 (MIDI) a 10 (fin del audio)
        // Pegar en la pista de la voz en 20 s: el audio va a la voz (2 s después), el MIDI vuelve al piano.
        let ids = p.paste(clipboard, at: 20, trackID: p.tracks[0].id)
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(p.tracks[0].clips.count, 2)
        XCTAssertEqual(p.tracks[0].clips[1].start, 22, accuracy: 1e-9)
        XCTAssertEqual(p.tracks[1].midiClips.count, 2)
        XCTAssertEqual(p.tracks[1].midiClips[1].start, 20, accuracy: 1e-9)
        XCTAssertFalse(Set(ids).contains(audio))
    }

    func testReverseFlipsTheSameStretchOfAudio() {
        var clip = Clip(name: "v", fileName: "v.caf", start: 0, offset: 3, duration: 5, sourceDuration: 20)
        clip.toggleReverse()
        XCTAssertTrue(clip.isReversed)
        XCTAssertEqual(clip.offset, 12, accuracy: 1e-9)           // 20 − 3 − 5
        XCTAssertEqual(clip.requiredFileName, "v@rev.caf")
        clip.channelMode = .mono
        clip.stretch = 1.25
        XCTAssertEqual(clip.requiredFileName, "v@rev-mono-x1.25000.caf")
        clip.toggleReverse()
        XCTAssertEqual(clip.offset, 3, accuracy: 1e-9)
        XCTAssertEqual(clip.requiredFileName, "v@mono-x1.25000.caf")
    }

    func testPendingJobsCarryChannelsAndReverse() {
        var p = project()
        p.tracks[0].clips[0].channelMode = .left
        p.tracks[0].clips[0].isReversed = true
        let job = p.pendingStretches.first
        XCTAssertEqual(job?.target, "voz@rev-left.caf")
        XCTAssertEqual(job?.channelMode, .left)
        XCTAssertEqual(job?.reversed, true)
        XCTAssertEqual(job?.original, "voz.caf")
    }

    func testMoveTrackUpAndDown() {
        var p = project()
        let guitar = p.tracks[2].id
        p.moveTrack(guitar, by: -2)
        XCTAssertEqual(p.tracks.map(\.name), ["Guitarra", "Voz", "Piano"])
        p.moveTrack(guitar, by: 1)
        XCTAssertEqual(p.tracks.map(\.name), ["Voz", "Guitarra", "Piano"])
        p.moveTrack(guitar, by: 10)
        XCTAssertEqual(p.tracks.map(\.name), ["Voz", "Piano", "Guitarra"])
    }

    func testVolumeEnvelopeInterpolatesOnTheFaderScale() throws {
        var env = VolumeEnvelope()
        XCTAssertEqual(env.gain(at: 5), 1)
        env.addPoint(time: 0, value: 0)
        env.addPoint(time: 10, value: -60)
        XCTAssertEqual(try XCTUnwrap(env.db(at: -1)), 0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(env.db(at: 11)), -60, accuracy: 1e-9)
        // A mitad de camino: la mitad del recorrido del fader (no la mitad de los dB).
        let mid = try XCTUnwrap(env.db(at: 5))
        XCTAssertEqual(VolumeScale.position(for: mid), VolumeScale.position(for: 0) / 2, accuracy: 1e-6)
        XCTAssertEqual(env.gain(at: 10), 0)
        env.isActive = false
        XCTAssertEqual(env.gain(at: 10), 1)
        // Un punto en el mismo lugar reemplaza al anterior.
        env.addPoint(time: 10, value: -6)
        XCTAssertEqual(env.points.count, 2)
    }

    func testTempoMovesAutomationPoints() {
        var p = project()
        p.tracks[0].volumeEnvelope.addPoint(time: 8, value: -6)
        p.setTempo(60, adjustTracks: true)
        XCTAssertEqual(p.tracks[0].volumeEnvelope.points[0].time, 16, accuracy: 1e-9)
    }

    func testOldTracksDecodeWithoutEnvelope() throws {
        var p = project()
        p.tracks[0].volumeEnvelope.addPoint(time: 1, value: -3)
        let data = try JSONEncoder().encode(p)
        let back = try JSONDecoder().decode(Project.self, from: data)
        XCTAssertEqual(back.tracks[0].volumeEnvelope.points.count, 1)
        let json = #"{"id":"6B1D3C47-6C3B-4E4E-9E0A-2F1C33B3A002","name":"t"}"#
        let track = try JSONDecoder().decode(Track.self, from: Data(json.utf8))
        XCTAssertTrue(track.volumeEnvelope.points.isEmpty)
    }

    func testGridFollowsZoom() {
        let t = Timeline(bpm: 120, beatsPerBar: 4)          // negra = 0,5 s
        XCTAssertEqual(t.gridDivision(pixelsPerSecond: 10), 4)    // 5 px por negra: compases
        XCTAssertEqual(t.gridDivision(pixelsPerSecond: 48), 1)    // 24 px: negras
        XCTAssertEqual(t.gridDivision(pixelsPerSecond: 120), 0.5) // 60 px: corcheas
        XCTAssertEqual(t.gridDivision(pixelsPerSecond: 300), 0.25)
        XCTAssertEqual(t.snap(1.3, division: 0.25), 1.25, accuracy: 1e-9)
    }

    func testTimeStretchClip() {
        var clip = Clip(name: "v", fileName: "v.caf", start: 2, offset: 1, duration: 4, sourceDuration: 10)
        clip.timeStretch(toDuration: 8)
        XCTAssertEqual(clip.stretch, 2, accuracy: 1e-9)
        XCTAssertEqual(clip.offset, 2, accuracy: 1e-9)
        XCTAssertEqual(clip.sourceDuration, 20, accuracy: 1e-9)
        XCTAssertEqual(clip.originalFileName, "v.caf")
        XCTAssertEqual(clip.requiredFileName, "v@x2.00000.caf")
    }
}

final class ArrangerTests: XCTestCase {
    /// Canción en Sol a 120 BPM: piano con G – D – Em – C (un acorde por compás) y un verso + coro.
    private func song() -> Project {
        var p = Project(name: "Ideas", bpm: 120, key: "G")
        let piano = p.addTrack(name: "Piano", role: .instrument)
        let bar = p.timeline.secondsPerBar
        let chords = [[55, 59, 62], [50, 54, 57], [52, 55, 59], [48, 52, 55]]
        var notes: [MIDINote] = []
        for (i, chord) in chords.enumerated() {
            for pitch in chord { notes.append(MIDINote(pitch: pitch, velocity: 90, start: Double(i) * bar, duration: bar * 0.9)) }
        }
        p.addMIDIClip(MIDIClip(name: "acordes", start: 0, duration: bar * 4, notes: notes), toTrack: piano.id)
        p.sections = [SongSection(kind: .verse, start: 0, length: bar * 4), SongSection(kind: .chorus, start: bar * 4, length: bar * 4)]
        return p
    }

    func testKeyParsing() {
        XCTAssertEqual(SongKey(parsing: "G"), SongKey(tonic: 7, isMinor: false))
        XCTAssertEqual(SongKey(parsing: "Bb"), SongKey(tonic: 10, isMinor: false))
        XCTAssertEqual(SongKey(parsing: "F#m"), SongKey(tonic: 6, isMinor: true))
        XCTAssertEqual(SongKey(parsing: "Sol m"), SongKey(tonic: 7, isMinor: true))
        XCTAssertEqual(SongKey(parsing: "Re"), SongKey(tonic: 2, isMinor: false))
        XCTAssertEqual(SongKey(tonic: 4, isMinor: true).name, "Em")
    }

    func testFindsTheChordsOfEachBar() {
        let a = SongAnalyzer.analyze(song())
        XCTAssertEqual(a.barCount, 8)
        XCTAssertEqual(a.chords.prefix(4).map(\.name), ["G", "D", "Em", "C"])
        XCTAssertEqual(Array(a.chordSources.prefix(4)), [.midi, .midi, .midi, .midi])
        // El coro no tiene notas: repite la progresión de lo que hay (o una típica), marcada como sugerida.
        XCTAssertEqual(a.chordSources[5], .suggested)
        XCTAssertTrue(a.key.diatonicChords.contains(a.chords[6]))
        XCTAssertEqual(a.sections.map(\.bars), [0..<4, 4..<8])
        XCTAssertTrue(a.instruments.contains(.keys))
        XCTAssertNil(a.detectedKey)
    }

    func testChordsFromAudioChroma() {
        var p = Project(name: "Audio", bpm: 100, key: "D")
        p.addTrack(name: "Guitarra")
        var chroma: [Int: [Double]] = [:]
        // Compás 0: D (re, fa#, la); compás 1: Bm (si, re, fa#).
        var d = Array(repeating: 0.0, count: 12); d[2] = 1; d[6] = 0.8; d[9] = 0.9
        var bm = Array(repeating: 0.0, count: 12); bm[11] = 1; bm[2] = 0.8; bm[6] = 0.7
        chroma[0] = d
        chroma[1] = bm
        let a = SongAnalyzer.analyze(p, audioChroma: chroma)
        XCTAssertEqual(a.chords[0].name, "D")
        XCTAssertEqual(a.chords[1].name, "Bm")
        XCTAssertEqual(a.chordSources[0], .audio)
    }

    func testDetectsAKeyDifferentFromTheProject() {
        var p = song()
        p.key = "Eb"
        let a = SongAnalyzer.analyze(p)
        XCTAssertEqual(a.detectedKey?.name, "G")
    }

    func testBassPlaysTheRootsOnTheDownbeat() {
        let a = SongAnalyzer.analyze(song())
        let notes = PartGenerator.generate(.bass, analysis: a, bars: 0..<4, seed: 1)
        for bar in 0..<4 {
            let downbeat = notes.first { abs($0.start - Double(bar) * a.secondsPerBar) < 1e-6 }
            XCTAssertEqual(downbeat.map { $0.pitch % 12 }, a.chords[bar].root, "compás \(bar)")
            XCTAssertTrue((28...52).contains(downbeat?.pitch ?? 0))
        }
    }

    func testPadAndStringsStayOnChordTones() {
        let a = SongAnalyzer.analyze(song())
        for part in [ArrangementPart.pad, .strings, .keys] {
            let notes = PartGenerator.generate(part, analysis: a, bars: 0..<8, seed: 3)
            XCTAssertFalse(notes.isEmpty)
            for n in notes {
                let bar = Int((n.start + 1e-6) / a.secondsPerBar)
                XCTAssertTrue(a.chords[bar].tones.contains(n.pitch % 12), "\(part) \(n.pitch) en el compás \(bar)")
                XCTAssertLessThanOrEqual(n.end, Double(bar + 1) * a.secondsPerBar + a.secondsPerBar / 4)
            }
        }
    }

    func testCounterMelodyStaysInTheKey() {
        let a = SongAnalyzer.analyze(song())
        let notes = PartGenerator.generate(.counterMelody, analysis: a, bars: 0..<8, seed: 9)
        XCTAssertFalse(notes.isEmpty)
        XCTAssertTrue(notes.allSatisfy { a.key.contains($0.pitch) && (60...84).contains($0.pitch) })
    }

    func testDrumsFollowTheSectionEnergy() {
        let a = SongAnalyzer.analyze(song())
        let notes = PartGenerator.generate(.drums, analysis: a, bars: 0..<8, seed: 2)
        XCTAssertTrue(notes.allSatisfy { $0.channel == 10 })
        let bar = a.secondsPerBar, beat = bar / 4
        for b in 0..<8 { XCTAssertTrue(notes.contains { $0.pitch == 36 && abs($0.start - Double(b) * bar) < 1e-6 }, "bombo en el 1 del compás \(b)") }
        // Verso (energía media): caja en el 2. Coro: crash al empezar.
        XCTAssertTrue(notes.contains { $0.pitch == 38 && abs($0.start - beat) < 1e-6 })
        XCTAssertTrue(notes.contains { $0.pitch == 49 && abs($0.start - 4 * bar) < 1e-6 })
        // Redoble al final del verso (lo que viene es más intenso).
        XCTAssertTrue(notes.contains { [48, 45, 43].contains($0.pitch) && $0.start > 3 * bar })
    }

    func testVariantsAreReproducibleAndDifferent() {
        let a = SongAnalyzer.analyze(song())
        let one = PartGenerator.generate(.counterMelody, analysis: a, bars: 0..<8, seed: 11)
        let again = PartGenerator.generate(.counterMelody, analysis: a, bars: 0..<8, seed: 11)
        XCTAssertEqual(one.map(\.pitch), again.map(\.pitch))
        let others = (12..<20).map { PartGenerator.generate(.counterMelody, analysis: a, bars: 0..<8, seed: UInt64($0)).map(\.start) }
        XCTAssertTrue(others.contains { $0 != one.map(\.start) })
    }

    func testSuggestsWhatIsMissingFirst() {
        let a = SongAnalyzer.analyze(song())
        let s = ArrangementAdvisor.suggestions(for: a)
        XCTAssertEqual(s.first?.part, .bass)
        XCTAssertLessThan(s.firstIndex { $0.part == .keys }!, s.count)
        XCTAssertGreaterThan(s.first { $0.part == .pad }!.priority, s.first { $0.part == .keys }!.priority)
    }
}

final class SongWriterTests: XCTestCase {
    private func plan(_ seed: UInt64 = 5, feel: SongFeel = .mid) -> SongPlan {
        SongWriter.plan(key: SongKey(tonic: 2, isMinor: false), feel: feel, seed: seed)   // Re mayor
    }

    func testStructureAndHarmony() {
        let p = plan()
        XCTAssertEqual(p.sections.map(\.kind), [.intro, .verse, .preChorus, .chorus, .verse, .preChorus, .chorus, .bridge, .chorus, .outro])
        XCTAssertEqual(p.chords.count, 64)
        XCTAssertEqual(p.sections.last { $0.kind == .chorus }?.energy, 1.0)
        let a = p.analysis
        // El pre-coro termina en el V (La) y la canción en el I (Re); todo dentro de la tonalidad.
        for section in a.sections where section.kind == .preChorus {
            XCTAssertEqual(a.chords[section.bars.upperBound - 1].name, "A")
        }
        XCTAssertEqual(a.chords.last?.name, "D")
        XCTAssertTrue(a.chords.allSatisfy { chord in chord.tones.allSatisfy { p.key.contains($0) } })
        XCTAssertEqual(p.songSections.count, 10)
    }

    func testMelodyIsSingableAndTheChorusReturns() {
        let p = plan()
        let a = p.analysis
        let melody = SongWriter.notes(.melody, plan: p, seed: 5)
        XCTAssertGreaterThan(melody.count, 80)
        XCTAssertTrue(melody.allSatisfy { p.key.contains($0.pitch) && (57...81).contains($0.pitch) })
        // Sin saltos enormes entre notas seguidas (cantable).
        let leaps = zip(melody, melody.dropFirst()).map { abs($0.pitch - $1.pitch) }
        XCTAssertLessThanOrEqual(leaps.filter { $0 > 7 }.count, melody.count / 10)
        // Intro y final sin voz.
        let intro = a.sections[0].bars, outro = a.sections[9].bars
        XCTAssertFalse(melody.contains { Int($0.start / a.secondsPerBar) < intro.upperBound || Int($0.start / a.secondsPerBar) >= outro.lowerBound })
        // El primer y el segundo coro tienen la misma melodía; el coro final va más arriba.
        func notes(in s: SongAnalysis.Section) -> [MIDINote] {
            melody.filter { s.bars.contains(Int($0.start / a.secondsPerBar + 1e-6)) }
        }
        let choruses = a.sections.filter { $0.kind == .chorus }
        XCTAssertEqual(notes(in: choruses[0]).map(\.pitch), notes(in: choruses[1]).map(\.pitch))
        func average(_ n: [MIDINote]) -> Double { Double(n.map(\.pitch).reduce(0, +)) / Double(max(1, n.count)) }
        XCTAssertGreaterThan(average(notes(in: choruses[2])), average(notes(in: choruses[0])))
        XCTAssertGreaterThan(average(notes(in: choruses[0])), average(notes(in: a.sections[1])))
        // Cada coro termina en la fundamental del acorde (cierra la frase).
        if let last = notes(in: choruses[0]).last {
            let bar = Int(last.start / a.secondsPerBar + 1e-6)
            XCTAssertEqual(last.pitch % 12, a.chords[bar].root)
        }
    }

    func testBassGroovesChangeWithTheSection() {
        let p = plan()
        let a = p.analysis
        let bass = SongWriter.notes(.bass, plan: p, seed: 5)
        func count(_ s: SongAnalysis.Section) -> Double {
            Double(bass.filter { s.bars.contains(Int($0.start / a.secondsPerBar + 1e-6)) }.count) / Double(s.bars.count)
        }
        let verse = a.sections[1], chorus = a.sections[3], intro = a.sections[0]
        XCTAssertGreaterThan(count(chorus), count(verse))
        XCTAssertGreaterThan(count(verse), count(intro))
        // Octavas en el coro (juego del bajo) y todas las notas en la tonalidad o de paso.
        let chorusNotes = bass.filter { chorus.bars.contains(Int($0.start / a.secondsPerBar + 1e-6)) }
        XCTAssertTrue(Set(chorusNotes.map(\.pitch)).count >= 3)
        XCTAssertTrue(bass.allSatisfy { (24...60).contains($0.pitch) })
    }

    func testDrumsBuildAndPeak() {
        let p = plan()
        let a = p.analysis
        let drums = SongWriter.notes(.drums, plan: p, seed: 5)
        let pre = a.sections[2]
        let lastPreBar = pre.bars.upperBound - 1
        let build = drums.filter { $0.pitch == 38 && Int($0.start / a.secondsPerBar + 1e-6) == lastPreBar }
        XCTAssertGreaterThanOrEqual(build.count, 12)                       // redoble de caja hacia el coro
        let finalChorus = a.sections[8]
        let kicks = drums.filter { $0.pitch == 36 && Int($0.start / a.secondsPerBar + 1e-6) == finalChorus.bars.lowerBound + 1 }
        XCTAssertGreaterThanOrEqual(kicks.count, 4)                        // bombo en cada tiempo
        // La intro empieza sin batería.
        XCTAssertFalse(drums.contains { $0.start < a.secondsPerBar })
    }

    func testDifferentSeedsWriteDifferentSongs() {
        let one = SongWriter.notes(.melody, plan: plan(1), seed: 1).map(\.pitch)
        let two = SongWriter.notes(.melody, plan: plan(2), seed: 2).map(\.pitch)
        XCTAssertNotEqual(one, two)
    }
}
