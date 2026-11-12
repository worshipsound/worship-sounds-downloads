#if os(macOS)
import AppKit
import AudioToolbox
import Foundation
import Observation
import WorshipDAWCore

/// Plugins VST3 instalados (/Library y ~/Library › Audio › Plug-Ins › VST3).
///
/// Cada módulo se escanea en un proceso aparte (la misma app con `-WorshipScanVST3 <ruta>`), así un plugin que
/// se cuelga o se cierra al cargar no tira abajo el DAW. El resultado queda en una caché y solo se vuelve a
/// escanear un plugin cuando cambia (se instala o actualiza). Cada clase se registra como un Audio Unit dentro
/// del proceso, y desde ahí funciona igual que un AU: efectos, instrumentos, estado guardado y su ventana.
@Observable
@MainActor
final class VST3Catalog {
    static let shared = VST3Catalog()

    /// Código de fabricante con el que se registran los VST3 (para distinguirlos de los AU).
    static let manufacturerCode: OSType = fourCC("WSV3")

    private(set) var plugins: [AvailablePlugin] = []
    private(set) var isScanning = false
    /// Plugins que no se pudieron leer (nombre del archivo y motivo), para mostrarlos en Preferencias.
    private(set) var failures: [(name: String, reason: String)] = []

    @ObservationIgnored private var cache = Cache()
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var started = false

    struct CachedClass: Codable, Hashable {
        var uid: String
        var name: String
        var vendor: String
        var version: String
        var subCategories: String
        var instrument: Bool
    }

    struct CachedModule: Codable {
        var path: String
        var modified: Double
        var size: Int64
        var classes: [CachedClass]
        var error: String?
    }

    struct Cache: Codable {
        // Subir el número cuando cambia el escáner: así se vuelven a leer los plugins.
        var version = 2
        /// Fecha del ejecutable que escaneó: con una versión nueva de la app se reintentan los que fallaron.
        var scannerBuild: Double = 0
        var modules: [String: CachedModule] = [:]
    }

    private static var scannerBuild: Double {
        guard let url = Bundle.main.executableURL,
              let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date else { return 0 }
        return date.timeIntervalSince1970
    }

    private static var cacheURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("Worship DAW", isDirectory: true).appendingPathComponent("VST3Cache.json")
    }

    // MARK: Inicio

    /// Registra lo que ya está en la caché (rápido) y busca plugins nuevos o actualizados en segundo plano.
    func start() {
        guard !started else { return }
        started = true
        if let data = try? Data(contentsOf: Self.cacheURL),
           let stored = try? JSONDecoder().decode(Cache.self, from: data), stored.version == cache.version {
            cache = stored
        }
        let build = Self.scannerBuild
        if cache.scannerBuild != build {
            // App nueva (quizás con permisos o arreglos nuevos): volver a probar los plugins que fallaron.
            cache.modules = cache.modules.filter { $0.value.error == nil || !$0.value.classes.isEmpty }
            cache.scannerBuild = build
        }
        for module in cache.modules.values where FileManager.default.fileExists(atPath: module.path) {
            register(module)
        }
        rebuildList()
        rescan()
    }

    /// Vuelve a revisar las carpetas de plugins (también lo hace al abrir la app).
    func rescan(force: Bool = false) {
        guard scanTask == nil else { return }
        if force { cache.modules.removeAll() }
        isScanning = true
        scanTask = Task { [weak self] in
            await self?.scanChangedModules()
            self?.isScanning = false
            self?.scanTask = nil
        }
    }

    /// Espera a que termine el escaneo en curso (al abrir un proyecto con un VST3 recién instalado).
    func waitForScan() async {
        await scanTask?.value
    }

    // MARK: Escaneo

    private func scanChangedModules() async {
        let paths = WSVST3Host.modulePaths()
        var pending: [(path: String, modified: Double, size: Int64)] = []
        for path in paths {
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let size = Self.bundleSize(path)
            if let cached = cache.modules[path], cached.modified == modified, cached.size == size { continue }
            pending.append((path, modified, size))
        }
        // Quitar de la caché lo que ya no está instalado.
        let installed = Set(paths)
        for key in cache.modules.keys where !installed.contains(key) { cache.modules[key] = nil }

        // Varios a la vez, cada uno en su proceso.
        await withTaskGroup(of: CachedModule.self) { group in
            var iterator = pending.makeIterator()
            func addNext() {
                guard let item = iterator.next() else { return }
                group.addTask { await Self.scanInSeparateProcess(item.path, modified: item.modified, size: item.size) }
            }
            for _ in 0..<3 { addNext() }
            while let module = await group.next() {
                cache.modules[module.path] = module
                register(module)
                rebuildList()
                addNext()
            }
        }
        rebuildList()
        saveCache()
    }

    /// Tamaño del binario dentro del bundle (cambia al actualizar el plugin).
    nonisolated private static func bundleSize(_ path: String) -> Int64 {
        let macOS = URL(fileURLWithPath: path).appendingPathComponent("Contents/MacOS")
        let files = (try? FileManager.default.contentsOfDirectory(at: macOS, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    nonisolated private static func scanInSeparateProcess(_ path: String, modified: Double, size: Int64) async -> CachedModule {
        await Task.detached(priority: .utility) {
            var module = CachedModule(path: path, modified: modified, size: size, classes: [], error: nil)
            guard let executable = Bundle.main.executableURL else {
                module.error = tr("No se encontró el ejecutable")
                return module
            }
            let process = Process()
            process.executableURL = executable
            process.arguments = ["-WorshipScanVST3", path]
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch {
                module.error = error.localizedDescription
                return module
            }
            // Un plugin que no responde en 30 s se da por fallado.
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            timeout.cancel()
            guard process.terminationStatus == 0,
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                let crashed = process.terminationReason == .uncaughtSignal || process.terminationStatus == 3
                module.error = crashed ? tr("El plugin se cerró al cargarlo") : tr("No respondió al escanearlo")
                return module
            }
            if let error = object[tr("error")] as? String { module.error = error }
            let classes = object["classes"] as? [[String: Any]] ?? []
            module.classes = classes.compactMap { c in
                guard let uid = c["uid"] as? String, let name = c["name"] as? String else { return nil }
                return CachedClass(uid: uid, name: name, vendor: c["vendor"] as? String ?? "",
                                   version: c["version"] as? String ?? "", subCategories: c["subCategories"] as? String ?? "",
                                   instrument: c["instrument"] as? Bool ?? false)
            }
            return module
        }.value
    }

    private func saveCache() {
        do {
            try FileManager.default.createDirectory(at: Self.cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cache).write(to: Self.cacheURL, options: .atomic)
        } catch {
            NSLog("[VST3] no se pudo guardar la caché: %@", error.localizedDescription)
        }
    }

    // MARK: Registro y lista

    @ObservationIgnored private var registered: [String: AvailablePlugin] = [:]

    private func register(_ module: CachedModule) {
        for info in module.classes where registered[info.uid] == nil {
            let description = Self.componentDescription(for: info)
            let ok = WSVST3Host.registerPlugin(atPath: module.path, uid: info.uid, name: info.name, vendor: info.vendor,
                                               componentDescription: description)
            guard ok else { continue }
            registered[info.uid] = AvailablePlugin(name: info.name, manufacturerName: info.vendor.isEmpty ? "VST3" : info.vendor,
                                                   componentType: description.componentType,
                                                   componentSubType: description.componentSubType,
                                                   componentManufacturer: description.componentManufacturer,
                                                   format: .vst3)
        }
    }

    private func rebuildList() {
        plugins = registered.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        failures = cache.modules.values.compactMap { m in
            guard m.classes.isEmpty, let error = m.error else { return nil }
            return (URL(fileURLWithPath: m.path).deletingPathExtension().lastPathComponent, error)
        }.sorted { $0.name < $1.name }
    }

    func plugins(instruments: Bool) -> [AvailablePlugin] {
        plugins.filter { ($0.componentType == kAudioUnitType_MusicDevice) == instruments }
    }

    func isRegistered(_ ref: PluginRef) -> Bool {
        registered.values.contains { $0.componentSubType == ref.componentSubType && $0.componentType == ref.componentType }
    }

    /// Instrumento o efecto; el subtipo sale de un hash estable del identificador de la clase VST3.
    static func componentDescription(for info: CachedClass) -> AudioComponentDescription {
        var hash: UInt32 = 2_166_136_261
        for byte in info.uid.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return AudioComponentDescription(componentType: info.instrument ? kAudioUnitType_MusicDevice : kAudioUnitType_Effect,
                                         componentSubType: hash, componentManufacturer: manufacturerCode,
                                         componentFlags: 0, componentFlagsMask: 0)
    }

    static func fourCC(_ s: String) -> OSType {
        s.utf8.prefix(4).reduce(0) { ($0 << 8) | OSType($1) }
    }
}

/// Modo escáner: la app se lanza a sí misma con `-WorshipScanVST3 <ruta>`, lee las clases de un módulo,
/// las escribe en JSON por la salida estándar y termina (sin abrir ventanas).
enum VST3ScanTool {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "-WorshipScanVST3"), i + 1 < args.count else { return }
        // Si el plugin se cae al cargarse, salir en silencio: sin el aviso de macOS «se cerró inesperadamente»
        // (que confundiría con un cierre del DAW) ni reporte de error. El catálogo lo marca como no cargado.
        for fatal in [SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT, SIGTRAP, SIGSYS] {
            signal(fatal) { _ in _exit(3) }
        }
        // Algunos plugins esperan que exista la aplicación (NSApp) al cargarse; sin ícono en el Dock.
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        var error: NSString?
        let classes = WSVST3Host.scanModule(atPath: args[i + 1], error: &error)
        var result: [String: Any] = ["classes": classes ?? []]
        if let error { result["error"] = error as String }
        if let data = try? JSONSerialization.data(withJSONObject: result) {
            FileHandle.standardOutput.write(data)
        }
        // Salida inmediata, sin destructores: así ningún plugin se descarga (y no puede cerrarse mal).
        _exit(0)
    }
}
#endif
