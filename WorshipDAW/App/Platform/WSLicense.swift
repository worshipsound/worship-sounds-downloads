// Worship Sounds - licencias en el DAW (macOS). Copia idéntica en Worship DAW: App/Platform/WSLicense.swift
// Mismas reglas y mismos archivos que los plugins (client/juce/WSLicense.h): el plan mensual activado en
// cualquiera de los dos habilita todo. Origen: ~/code/worship-sounds-licensing/client/swift (editar allá).
#if os(macOS)
import Foundation
import CryptoKit
import Security
import IOKit

enum WSLicense {
    // tools/set-server.sh cambia la primera línea en todas las copias.
    static let server = "https://wydayvywmqulnofvjcmr.supabase.co/functions/v1"
    static let site = "https://josiasbongiovanni-cmd.github.io/worship-sounds-web"
    static let trialDays = 90
    static let refreshDays = 7
    static let publicKeyPKCS1 = "MIIBCgKCAQEA0O+egQkMjuv8XCBWe2ErnVm7whLvUO3QLuSmmE12muC515+K3CFQ9H5F/FD9gsJg6VCJtmYQGcaZgUpqpHMOcjUY98DwJmUlf3LyZLKqoagvG8PrdSArWt81J4Zx6Bi1IOTUkGDa5L90VrSxvseFmxLH3cY+qVdm2vszSPJeVCjPTteJkeKx0Rto0juEgFHThsW3f5k191voDaGWGM/OhpCEPCcD9lRpCQ6wlY04e/c1Fn5wkC6F4aD2N6sVoF4GfP714O93hUTAr/6qmInelYd2MNEmT1kRzcrI6EsOxjcCXdv/QL/Dw6uhK2+tgyh+mmpwmZIx9pdXFwiovUF1uQIDAQAB"

    /// SHA-256("worship-sounds:" + UUID del equipo), 32 caracteres (igual que los plugins).
    static let machineId: String = {
        var raw = ""
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        if service != 0 {
            if let p = IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String { raw = p }
            IOObjectRelease(service)
        }
        if raw.isEmpty { raw = Host.current().localizedName ?? "mac" }
        let digest = SHA256.hash(data: Data(("worship-sounds:" + raw.trimmingCharacters(in: .whitespaces).uppercased()).utf8))
        return String(digest.map { String(format: "%02x", $0) }.joined().prefix(32))
    }()

    static var computerName: String { String((Host.current().localizedName ?? "Mac").prefix(60)) }

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Worship Sounds/Licencias", isDirectory: true)
    }
    static var backupFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Preferences/.com.worshipsounds", isDirectory: true)
    }

    struct Token {
        var key: String?
        var product: String
        var type: String          // perpetual | subscription | trial
        var machine: String
        var iat: Int64, exp: Int64, until: Int64
    }

    private static let publicKey: SecKey? = {
        guard let data = Data(base64Encoded: publicKeyPKCS1) else { return nil }
        let attrs: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic, kSecAttrKeySizeInBits: 2048]
        return SecKeyCreateWithData(data as CFData, attrs as CFDictionary, nil)
    }()

    static func b64url(_ s: Substring) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while t.count % 4 != 0 { t += "=" }
        return Data(base64Encoded: t)
    }

    /// Permiso firmado por el servidor, de ESTA computadora (nil si no vale).
    static func read(_ raw: String) -> Token? {
        let parts = raw.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ".")
        guard parts.count == 2, let body = b64url(parts[0]), let sig = b64url(parts[1]), let key = publicKey,
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, body as CFData, sig as CFData, nil),
              let o = try? JSONSerialization.jsonObject(with: body) as? [String: Any], (o["v"] as? Int) == 1 else { return nil }
        let t = Token(key: o["k"] as? String, product: o["p"] as? String ?? "", type: o["t"] as? String ?? "",
                      machine: o["m"] as? String ?? "", iat: (o["iat"] as? NSNumber)?.int64Value ?? 0,
                      exp: (o["exp"] as? NSNumber)?.int64Value ?? 0, until: (o["until"] as? NSNumber)?.int64Value ?? 0)
        return t.machine == machineId ? t : nil
    }

    enum State: Equatable { case trial, licensed, expired }
    struct Status: Equatable {
        var state: State = .trial
        var kind = "trial"        // trial | perpetual | subscription
        var daysLeft = 0
        var key: String?
        var message = ""
    }

    static func post(_ body: [String: Any]) async -> (ok: Bool, json: [String: Any], error: String) {
        guard let url = URL(string: server + "/ws-license") else { return (false, [:], "Servidor inválido") }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        do {
            let (data, _) = try await URLSession.shared.data(for: req)
            let j = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            return ((j["ok"] as? Bool) == true, j, j["message"] as? String ?? "El servidor no respondió bien.")
        } catch {
            return (false, [:], "Sin conexión a internet.")
        }
    }
}

/// Licencia de un producto (el DAW usa "daw"). Lee los mismos archivos que los plugins.
@MainActor @Observable
final class WSLicenseManager {
    let product: String
    let productName: String
    private(set) var status = WSLicense.Status()
    var busy = false

    init(product: String, productName: String) {
        self.product = product
        self.productName = productName
        try? FileManager.default.createDirectory(at: WSLicense.folder, withIntermediateDirectories: true)
        recompute()
    }

    var buyURL: URL { URL(string: "\(WSLicense.site)/comprar.html?p=\(product)")! }
    var planURL: URL { URL(string: "\(WSLicense.site)/comprar.html?p=all")! }
    var allowed: Bool { status.state != .expired }

    private func file(_ name: String) -> URL { WSLicense.folder.appendingPathComponent(name) }
    private func text(_ name: String) -> String { (try? String(contentsOf: file(name), encoding: .utf8)) ?? "" }
    private func write(_ name: String, _ s: String) { try? s.write(to: file(name), atomically: true, encoding: .utf8) }

    private var now: Int64 { Int64(Date().timeIntervalSince1970) }

    /// Primera vez en esta computadora: dos copias, vale la más vieja.
    private func localFirstSeen() -> Int64 {
        let a = file(".\(product).primera"), b = WSLicense.backupFolder.appendingPathComponent(product)
        var first = now
        for f in [a, b] {
            if let v = Int64(((try? String(contentsOf: f, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)),
               v > 1_600_000_000, v <= now { first = min(first, v) }
        }
        for f in [a, b] where ((try? String(contentsOf: f, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) != String(first) {
            try? FileManager.default.createDirectory(at: f.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? String(first).write(to: f, atomically: true, encoding: .utf8)
        }
        return first
    }

    private func trialUntil() -> Int64 {
        if let t = WSLicense.read(text("prueba-\(product).token")), t.type == "trial", t.product == product { return t.until }
        return localFirstSeen() + Int64(WSLicense.trialDays) * 86400
    }

    func recompute() {
        var st = WSLicense.Status()
        var subExpired = false
        for name in ["all.token", "\(product).token"] {
            guard let t = WSLicense.read(text(name)) else { continue }
            if t.type == "perpetual", t.product == product, now < t.exp {
                st = .init(state: .licensed, kind: "perpetual", daysLeft: 0, key: t.key); break
            }
            if t.type == "subscription", t.product == "all" {
                let end = min(t.exp, t.until)
                if now < end { st = .init(state: .licensed, kind: "subscription", daysLeft: Int((end - now) / 86400), key: t.key); break }
                subExpired = true
                st.key = t.key
            }
        }
        if st.state != .licensed {
            let until = trialUntil()
            st.kind = "trial"
            if now < until { st.state = .trial; st.daysLeft = Int((until - now + 86399) / 86400) }
            else {
                st.state = .expired
                st.message = subExpired
                    ? "Tu plan mensual venció (o hace más de 30 días que no se conecta a internet). Conectate, o comprá la licencia para siempre."
                    : "Terminó la prueba de 3 meses. Comprá la licencia para seguir usándolo: se paga una sola vez y es tuya para siempre."
            }
        }
        if st != status { status = st }
    }

    private func body(_ action: String, key: String? = nil) -> [String: Any] {
        var b: [String: Any] = ["action": action, "product": product, "machine": WSLicense.machineId, "label": WSLicense.computerName]
        if let key { b["key"] = key }
        return b
    }

    private func save(_ raw: String) {
        guard let t = WSLicense.read(raw) else { return }
        write(t.type == "subscription" ? "all.token" : "\(product).token", raw)
    }
    private func forget(_ key: String) {
        for name in ["all.token", "\(product).token"] where WSLicense.read(text(name))?.key == key {
            try? FileManager.default.removeItem(at: file(name))
        }
    }

    /// Consulta al servidor si hace falta (prueba sin confirmar, licencia de hace más de 7 días).
    func refresh(force: Bool = false) async {
        var key: String?
        for name in ["all.token", "\(product).token"] {
            if let t = WSLicense.read(text(name)), let k = t.key,
               force || now - t.iat > Int64(WSLicense.refreshDays) * 86400 || now >= t.exp { key = k; break }
        }
        if let key {
            let r = await WSLicense.post(body("validate", key: key))
            if r.ok, let tok = r.json["token"] as? String { save(tok) }
            else if let code = r.json["code"] as? String, ["released", "expired", "key", "product"].contains(code) { forget(key) }
        }
        if WSLicense.read(text("prueba-\(product).token")) == nil {
            var b = body("trial")
            b["first_seen"] = localFirstSeen()
            let r = await WSLicense.post(b)
            if r.ok, let tok = r.json["token"] as? String { write("prueba-\(product).token", tok) }
        }
        recompute()
    }

    func activate(_ key: String) async -> (Bool, String) {
        busy = true; defer { busy = false }
        let r = await WSLicense.post(body("activate", key: key.trimmingCharacters(in: .whitespacesAndNewlines)))
        if r.ok, let tok = r.json["token"] as? String { save(tok) }
        recompute()
        return r.ok ? (true, "¡Listo! Licencia activada en esta computadora.") : (false, r.error)
    }

    func deactivate() async -> (Bool, String) {
        guard let key = status.key else { return (false, "No hay licencia activada.") }
        busy = true; defer { busy = false }
        let r = await WSLicense.post(body("deactivate", key: key))
        if r.ok { forget(key) }
        recompute()
        return r.ok ? (true, "Listo: esta computadora quedó liberada.") : (false, r.error)
    }
}
#endif
