import Foundation

/// Archivos MIDI estándar (.mid): exportar ítems o pistas e importar archivos de otros programas.
///
/// Los tiempos se guardan en tiempos musicales (pulsos), así el archivo queda en la grilla del proyecto
/// y al importarlo se acomoda al tempo de la canción, igual que en REAPER o Logic.
public enum StandardMIDIFile {
    /// Resolución: pulsos (ticks) por negra.
    public static let ticksPerQuarter = 960

    public enum ReadError: LocalizedError, Equatable {
        case notAMIDIFile
        case unsupportedTimeDivision
        case truncated

        public var errorDescription: String? {
            switch self {
            case .notAMIDIFile: "El archivo no es un MIDI estándar (.mid)."
            case .unsupportedTimeDivision: "Este archivo MIDI usa tiempo SMPTE, que todavía no se puede importar."
            case .truncated: "El archivo MIDI está incompleto o dañado."
            }
        }
    }

    /// Resultado de leer un archivo.
    public struct Contents: Sendable {
        /// Nombre de la primera pista (meta evento "Track Name"), si lo tiene.
        public var name: String?
        /// Notas con tiempos en segundos según el `secondsPerBeat` pedido, desde el inicio del archivo.
        public var notes: [MIDINote]
        /// Tempo guardado en el archivo (el primero), si lo tiene.
        public var fileBPM: Double?
    }

    // MARK: - Escribir

    /// Archivo MIDI formato 0 con tempo, compás, nombre y las notas (tiempos en segundos desde el inicio).
    public static func data(notes: [MIDINote], bpm: Double, beatsPerBar: Int, name: String) -> Data {
        let ppq = Double(ticksPerQuarter)
        let ticksPerSecond = bpm / 60 * ppq
        func tick(_ seconds: TimeInterval) -> Int { max(0, Int((seconds * ticksPerSecond).rounded())) }

        // (tick, orden, bytes): en el mismo pulso los note off van antes que los note on.
        var events: [(tick: Int, order: Int, bytes: [UInt8])] = []
        let nameBytes = Array(name.utf8.prefix(200))
        events.append((0, 0, [0xFF, 0x03] + vlq(nameBytes.count) + nameBytes))
        let microsPerQuarter = max(1, min(0xFFFFFF, Int((60_000_000 / max(1, bpm)).rounded())))
        events.append((0, 0, [0xFF, 0x51, 0x03, UInt8(microsPerQuarter >> 16 & 0xFF),
                              UInt8(microsPerQuarter >> 8 & 0xFF), UInt8(microsPerQuarter & 0xFF)]))
        events.append((0, 0, [0xFF, 0x58, 0x04, UInt8(clamping: max(1, beatsPerBar)), 2, 24, 8]))   // n/4
        for n in notes {
            let ch = UInt8(max(0, min(15, n.channel - 1)))
            let pitch = UInt8(max(0, min(127, n.pitch)))
            let on = tick(n.start)
            let off = max(on + 1, tick(n.end))
            events.append((on, 2, [0x90 | ch, pitch, UInt8(max(1, min(127, n.velocity)))]))
            events.append((off, 1, [0x80 | ch, pitch, 0]))
        }
        events.sort { ($0.tick, $0.order) < ($1.tick, $1.order) }

        var track: [UInt8] = []
        var last = 0
        for e in events {
            track += vlq(e.tick - last)
            track += e.bytes
            last = e.tick
        }
        track += [0x00, 0xFF, 0x2F, 0x00]   // fin de pista

        var out: [UInt8] = Array("MThd".utf8) + be32(6) + be16(0) + be16(1) + be16(ticksPerQuarter)
        out += Array("MTrk".utf8) + be32(track.count) + track
        return Data(out)
    }

    /// Número de longitud variable (VLQ) de los archivos MIDI.
    static func vlq(_ value: Int) -> [UInt8] {
        var v = max(0, min(value, 0x0FFF_FFFF))
        var bytes = [UInt8(v & 0x7F)]
        v >>= 7
        while v > 0 {
            bytes.insert(UInt8(v & 0x7F) | 0x80, at: 0)
            v >>= 7
        }
        return bytes
    }

    private static func be32(_ v: Int) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
    private static func be16(_ v: Int) -> [UInt8] { [UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }

    // MARK: - Leer

    /// Lee un archivo formato 0 o 1. Los pulsos se convierten a segundos con `secondsPerBeat` (el tempo del proyecto).
    public static func read(_ data: Data, secondsPerBeat: Double) throws -> Contents {
        let bytes = [UInt8](data)
        var reader = ByteReader(bytes: bytes)
        guard reader.remaining >= 14, try reader.tag() == "MThd" else { throw ReadError.notAMIDIFile }
        let headerLength = try reader.u32()
        guard headerLength >= 6 else { throw ReadError.notAMIDIFile }
        _ = try reader.u16()                                  // formato
        let trackCount = try reader.u16()
        let division = try reader.u16()
        try reader.skip(headerLength - 6)
        guard division & 0x8000 == 0, division > 0 else { throw ReadError.unsupportedTimeDivision }
        let ppq = Double(division)

        var name: String?
        var bpm: Double?
        var notes: [MIDINote] = []
        for _ in 0..<trackCount {
            guard reader.remaining >= 8 else { break }
            let tag = try reader.tag()
            let length = try reader.u32()
            guard tag == "MTrk" else {
                try reader.skip(length)
                continue
            }
            let end = min(bytes.count, reader.position + length)
            var tick = 0
            var running: UInt8 = 0
            var open: [Int: [(tick: Int, velocity: Int)]] = [:]
            func close(_ key: Int, at endTick: Int) {
                guard var stack = open[key], !stack.isEmpty else { return }
                let first = stack.removeFirst()
                open[key] = stack
                let start = Double(first.tick) / ppq * secondsPerBeat
                let duration = Double(max(1, endTick - first.tick)) / ppq * secondsPerBeat
                notes.append(MIDINote(pitch: key & 0x7F, velocity: first.velocity, channel: (key >> 8) + 1,
                                      start: start, duration: duration))
            }
            while reader.position < end {
                tick += try reader.vlq()
                var status = try reader.u8()
                if status < 0x80 {
                    // Running status: el byte leído es el primer dato.
                    guard running != 0 else { throw ReadError.truncated }
                    reader.position -= 1
                    status = running
                }
                switch status {
                case 0xFF:
                    let type = try reader.u8()
                    let len = try reader.vlq()
                    let payload = try reader.read(len)
                    if type == 0x03, name == nil, let text = String(bytes: payload, encoding: .utf8) ?? String(bytes: payload, encoding: .isoLatin1),
                       !text.trimmingCharacters(in: .whitespaces).isEmpty {
                        name = text
                    } else if type == 0x51, bpm == nil, payload.count == 3 {
                        let micros = Int(payload[0]) << 16 | Int(payload[1]) << 8 | Int(payload[2])
                        if micros > 0 { bpm = 60_000_000 / Double(micros) }
                    } else if type == 0x2F {
                        reader.position = end
                    }
                    running = 0
                case 0xF0, 0xF7:
                    try reader.skip(try reader.vlq())
                    running = 0
                default:
                    running = status
                    let kind = status & 0xF0
                    let channel = Int(status & 0x0F)
                    let d1 = try reader.u8()
                    let d2: UInt8 = (kind == 0xC0 || kind == 0xD0) ? 0 : try reader.u8()
                    let key = channel << 8 | Int(d1 & 0x7F)
                    if kind == 0x90 && d2 > 0 {
                        open[key, default: []].append((tick, Int(d2)))
                    } else if kind == 0x80 || (kind == 0x90 && d2 == 0) {
                        close(key, at: tick)
                    }
                }
            }
            for (key, stack) in open { for _ in stack { close(key, at: tick) } }
            reader.position = end
        }
        notes.sort { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
        return Contents(name: name, notes: notes, fileBPM: bpm)
    }

    private struct ByteReader {
        let bytes: [UInt8]
        var position = 0

        var remaining: Int { bytes.count - position }

        mutating func u8() throws -> UInt8 {
            guard position < bytes.count else { throw ReadError.truncated }
            defer { position += 1 }
            return bytes[position]
        }

        mutating func u16() throws -> Int { Int(try u8()) << 8 | Int(try u8()) }

        mutating func u32() throws -> Int { try u16() << 16 | (try u16()) }

        mutating func tag() throws -> String { String(decoding: try read(4), as: UTF8.self) }

        mutating func read(_ count: Int) throws -> [UInt8] {
            guard count >= 0, position + count <= bytes.count else { throw ReadError.truncated }
            defer { position += count }
            return Array(bytes[position..<position + count])
        }

        mutating func skip(_ count: Int) throws { _ = try read(count) }

        mutating func vlq() throws -> Int {
            var value = 0
            for _ in 0..<4 {
                let b = try u8()
                value = value << 7 | Int(b & 0x7F)
                if b & 0x80 == 0 { return value }
            }
            throw ReadError.truncated
        }
    }
}

public extension Project {
    /// Notas de un ítem MIDI listas para exportar (tiempos desde el inicio del ítem; lo que pasa el final se recorta).
    func midiExportNotes(clipID: UUID) -> [MIDINote]? {
        guard let loc = midiClipLocation(clipID) else { return nil }
        let clip = tracks[loc.track].midiClips[loc.clip]
        return clip.notes.compactMap { n in
            guard n.start < clip.duration else { return nil }
            var copy = n
            copy.duration = min(n.duration, clip.duration - n.start)
            return copy
        }
    }

    /// Todas las notas de una pista en tiempo del proyecto (desde el compás 1), para exportar la pista entera.
    func midiExportNotes(trackID: UUID) -> [MIDINote]? {
        guard let t = trackIndex(trackID) else { return nil }
        var notes: [MIDINote] = []
        for clip in tracks[t].midiClips {
            for n in clip.notes where n.start < clip.duration {
                var copy = n
                copy.start = clip.start + n.start
                copy.duration = min(n.duration, clip.duration - n.start)
                notes.append(copy)
            }
        }
        return notes.sorted { ($0.start, $0.pitch) < ($1.start, $1.pitch) }
    }
}
