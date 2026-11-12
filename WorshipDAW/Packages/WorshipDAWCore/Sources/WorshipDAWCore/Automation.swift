import Foundation

/// Escala de volumen de los faders (y de la automatización): más resolución cerca de 0 dB, como en REAPER.
public enum VolumeScale {
    public static let maxDB = 6.0

    /// Posición 0…1 del recorrido para un valor en dB (0 dB ≈ 0.78).
    public static func position(for db: Double) -> Double {
        if db <= Decibels.silence { return 0 }
        let x = (min(db, maxDB) - Decibels.silence) / (maxDB - Decibels.silence)
        return pow(x, 2.2)
    }

    /// Valor en dB para una posición 0…1 del recorrido.
    public static func db(for position: Double) -> Double {
        let p = min(1, max(0, position))
        if p <= 0.0005 { return Decibels.silence }
        return Decibels.silence + pow(p, 1 / 2.2) * (maxDB - Decibels.silence)
    }
}

/// Punto de automatización: un valor (dB) en un momento de la canción.
public struct AutomationPoint: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var time: TimeInterval
    /// Volumen en dB (-60 = silencio, +6 = máximo).
    public var value: Double

    public init(id: UUID = UUID(), time: TimeInterval, value: Double) {
        self.id = id
        self.time = max(0, time)
        self.value = min(VolumeScale.maxDB, max(Decibels.silence, value))
    }
}

/// Envolvente de volumen de una pista (la automatización de volumen de REAPER).
///
/// Entre dos puntos el volumen cambia en línea recta sobre la escala del fader; antes del primer punto vale
/// lo del primero y después del último, lo del último. Se multiplica con el fader: el fader queda como
/// ajuste general de la pista y la línea dibuja las subidas y bajadas.
public struct VolumeEnvelope: Codable, Hashable, Sendable {
    public var points: [AutomationPoint] = []
    /// Desactivada, la pista suena como si no hubiera automatización (sin borrar los puntos).
    public var isActive = true
    /// Se muestra la línea sobre la pista para editarla.
    public var isVisible = false

    public init(points: [AutomationPoint] = [], isActive: Bool = true, isVisible: Bool = false) {
        self.points = points.sorted { $0.time < $1.time }
        self.isActive = isActive
        self.isVisible = isVisible
    }

    /// ¿Cambia algo al sonar?
    public var isAffectingSound: Bool { isActive && !points.isEmpty }

    /// Volumen (dB) en un momento; nil si no hay puntos.
    public func db(at time: TimeInterval) -> Double? {
        guard let first = points.first, let last = points.last else { return nil }
        if time <= first.time { return first.value }
        if time >= last.time { return last.value }
        // Búsqueda binaria del tramo.
        var lo = 0, hi = points.count - 1
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if points[mid].time <= time { lo = mid } else { hi = mid }
        }
        let a = points[lo], b = points[hi]
        let span = b.time - a.time
        guard span > 1e-9 else { return b.value }
        let t = (time - a.time) / span
        let pa = VolumeScale.position(for: a.value), pb = VolumeScale.position(for: b.value)
        return VolumeScale.db(for: pa + (pb - pa) * t)
    }

    /// Ganancia lineal que se aplica en un momento (1 = sin cambio).
    public func gain(at time: TimeInterval) -> Float {
        guard isActive, let db = db(at: time) else { return 1 }
        return Decibels.toLinear(db)
    }

    @discardableResult
    public mutating func addPoint(time: TimeInterval, value: Double) -> UUID {
        let point = AutomationPoint(time: time, value: value)
        // Un punto en el mismo lugar que otro lo reemplaza.
        points.removeAll { abs($0.time - point.time) < 1e-4 }
        points.append(point)
        points.sort { $0.time < $1.time }
        return point.id
    }

    public mutating func movePoint(_ id: UUID, time: TimeInterval, value: Double) {
        guard let i = points.firstIndex(where: { $0.id == id }) else { return }
        points[i] = AutomationPoint(id: id, time: time, value: value)
        points.sort { $0.time < $1.time }
    }

    public mutating func removePoint(_ id: UUID) {
        points.removeAll { $0.id == id }
    }

    /// Escala los tiempos (cambio de tempo con "ajustar pistas").
    public mutating func scaleTimes(by factor: Double) {
        for i in points.indices { points[i].time *= factor }
    }
}

/// Texto de la interfaz en el idioma de la app (la clave es el texto en español; ver la app).
func tr(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}
