import Foundation

/// Envío de una pista a otra (send en REAPER): una copia de la señal, con su propio nivel, va a la pista destino.
/// Lo típico es enviar varias pistas a una pista de envío (bus) con una reverb o un delay.
public struct TrackSend: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var destinationID: UUID
    /// Nivel del envío en dB (0 = la misma señal).
    public var volumeDB: Double
    /// Panorama del envío, -1 … 1.
    public var pan: Double
    /// Antes del fader: el envío no depende del volumen de la pista (útil para monitoreo).
    public var isPreFader: Bool
    public var isMuted: Bool

    /// Nivel con que nace un envío nuevo. A 0 dB, varias pistas enviadas a una reverb suman la mezcla entera otra vez
    /// y el master se pasa del máximo (suena roto); −12 dB es un nivel típico de envío a reverb o delay.
    public static let defaultVolumeDB: Double = -12

    public init(id: UUID = UUID(), destinationID: UUID, volumeDB: Double = 0, pan: Double = 0,
                isPreFader: Bool = false, isMuted: Bool = false) {
        self.id = id
        self.destinationID = destinationID
        self.volumeDB = volumeDB
        self.pan = pan
        self.isPreFader = isPreFader
        self.isMuted = isMuted
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        destinationID = try c.decode(UUID.self, forKey: .destinationID)
        volumeDB = try c.decodeIfPresent(Double.self, forKey: .volumeDB) ?? 0
        pan = try c.decodeIfPresent(Double.self, forKey: .pan) ?? 0
        isPreFader = try c.decodeIfPresent(Bool.self, forKey: .isPreFader) ?? false
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
    }
}

public extension Project {
    /// Pistas que envían a `trackID` (las "adheridas" a una pista de envío).
    func sources(of trackID: UUID) -> [Track] {
        tracks.filter { $0.sends.contains { $0.destinationID == trackID } }
    }

    func send(from sourceID: UUID, to destinationID: UUID) -> TrackSend? {
        tracks.first { $0.id == sourceID }?.sends.first { $0.destinationID == destinationID }
    }

    /// ¿Se puede enviar de una pista a otra? No a sí misma, no dos veces, y sin armar un circuito
    /// (A → B → A), que dejaría el audio en un bucle.
    func canAddSend(from sourceID: UUID, to destinationID: UUID) -> Bool {
        guard sourceID != destinationID, trackIndex(sourceID) != nil, trackIndex(destinationID) != nil,
              send(from: sourceID, to: destinationID) == nil else { return false }
        return !reaches(from: destinationID, to: sourceID)
    }

    /// ¿Hay un camino de envíos de `start` a `target`?
    func reaches(from start: UUID, to target: UUID) -> Bool {
        var pending = [start]
        var seen: Set<UUID> = []
        while let current = pending.popLast() {
            if current == target { return true }
            guard seen.insert(current).inserted, let i = trackIndex(current) else { continue }
            pending.append(contentsOf: tracks[i].sends.map(\.destinationID))
        }
        return false
    }

    /// ¿Recibe (directa o indirectamente) envíos de una pista en solo?
    func receivesFromSoloed(_ trackID: UUID) -> Bool {
        tracks.contains { $0.isSolo && $0.id != trackID && reaches(from: $0.id, to: trackID) }
    }

    /// Un envío suena si la pista de origen no está muteada y, con pistas en solo, si el origen o el destino
    /// están en solo (o el origen recibe de una en solo).
    func isSendAudible(_ send: TrackSend, from source: Track) -> Bool {
        if source.isMuted || send.isMuted { return false }
        guard hasSoloedTrack else { return true }
        if source.isSolo || receivesFromSoloed(source.id) { return true }
        return tracks.first { $0.id == send.destinationID }?.isSolo == true
    }

    @discardableResult
    mutating func addSend(from sourceID: UUID, to destinationID: UUID,
                          volumeDB: Double = TrackSend.defaultVolumeDB) -> UUID? {
        guard canAddSend(from: sourceID, to: destinationID), let i = trackIndex(sourceID) else { return nil }
        let send = TrackSend(destinationID: destinationID, volumeDB: volumeDB)
        tracks[i].sends.append(send)
        return send.id
    }

    mutating func removeSend(from sourceID: UUID, to destinationID: UUID) {
        guard let i = trackIndex(sourceID) else { return }
        tracks[i].sends.removeAll { $0.destinationID == destinationID }
    }

    mutating func updateSend(_ sendID: UUID, _ change: (inout TrackSend) -> Void) {
        for t in tracks.indices {
            if let s = tracks[t].sends.firstIndex(where: { $0.id == sendID }) {
                change(&tracks[t].sends[s])
                return
            }
        }
    }
}
