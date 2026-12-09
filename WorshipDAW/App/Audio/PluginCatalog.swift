import AVFoundation
import AudioToolbox
import CoreAudioKit
import WorshipDAWCore

#if os(macOS)
import AppKit
typealias PlatformViewController = NSViewController
#else
import UIKit
typealias PlatformViewController = UIViewController
#endif

/// Formato del plugin: Audio Unit (de macOS/iOS) o VST3 (alojado por la app, solo en Mac).
enum PluginFormat: String, Hashable {
    case audioUnit = "AU"
    case vst3 = "VST3"
}

/// Un plugin instalado en el sistema: Audio Unit (AUv2 en Mac, AUv3 en Mac y iPhone) o VST3 (Mac).
/// Aquí aparecen también los plugins Worship Sounds (Vocal Rack, Guitar, Mastering).
struct AvailablePlugin: Identifiable, Hashable {
    let name: String
    let manufacturerName: String
    let componentType: UInt32
    let componentSubType: UInt32
    let componentManufacturer: UInt32
    var format: PluginFormat = .audioUnit

    var id: String { "\(componentType)-\(componentSubType)-\(componentManufacturer)" }

    var isWorshipSounds: Bool {
        manufacturerName.localizedCaseInsensitiveContains("worship")
            || name.localizedCaseInsensitiveContains("worship")
    }

    func makeRef() -> PluginRef {
        PluginRef(name: name, manufacturerName: manufacturerName, componentType: componentType,
                  componentSubType: componentSubType, componentManufacturer: componentManufacturer)
    }
}

enum PluginError: LocalizedError {
    case instantiationFailed(String)
    /// Cerró la app al cargarse: queda desactivado hasta que se reactive en Preferencias › Plugins.
    case blocked(String)
    var errorDescription: String? {
        switch self {
        case .instantiationFailed(let name): String(format: tr("No se pudo cargar el plugin %@."), "\(name)")
        case .blocked(let name):
            String(format: tr("%@ está desactivado porque cerró Worship DAW al cargarse. Puedes reactivarlo en Preferencias › Plugins."), name)
        }
    }
}

/// Protección contra plugins que cierran la app al cargarse (como hace REAPER): mientras un plugin se carga queda
/// anotado; si la app se cae en ese momento, al volver a abrirla ese plugin se desactiva y los proyectos abren igual.
@MainActor
enum PluginGuard {
    static let loadingKey = "plugins.loading"
    static let blockedKey = "plugins.blocked"

    static func key(_ ref: PluginRef) -> String {
        "\(ref.componentType)-\(ref.componentSubType)-\(ref.componentManufacturer)"
    }

    /// Plugins cargándose ahora, de cada copia abierta de la app: "pid:clave" → nombre.
    private static var loading: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: loadingKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: loadingKey) }
    }

    private static var pid: Int32 { ProcessInfo.processInfo.processIdentifier }
    private static func entry(_ ref: PluginRef) -> String { "\(pid):\(key(ref))" }

    /// Plugins desactivados (clave → nombre).
    static var blocked: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: blockedKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: blockedKey) }
    }

    static func isBlocked(_ ref: PluginRef) -> Bool { blocked[key(ref)] != nil }

    static func willLoad(_ ref: PluginRef) {
        loading[entry(ref)] = ref.name
    }

    /// Para la prueba automática: anota una carga de una copia de la app que ya no existe (como si se hubiera caído).
    static func markLoadingInDeadProcess(_ ref: PluginRef) {
        loading["999999:\(key(ref))"] = ref.name
    }

    /// Algunos plugins se caen un instante después de abrir (al preparar su interfaz): se espera unos segundos.
    static func didLoad(_ ref: PluginRef) {
        let k = entry(ref)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
            MainActor.assumeIsolated { loading[k] = nil }
        }
    }

    /// Al cerrar la app normalmente no queda nada "cargándose" (solo lo de esta copia de la app).
    static func clearLoading() {
        loading = loading.filter { !$0.key.hasPrefix("\(pid):") }
    }

    /// Al abrir la app: lo que una copia que ya no está abierta estaba cargando cuando se cerró queda desactivado.
    /// (Las cargas de otra copia que sigue abierta no cuentan.) Devuelve los nombres.
    static func blockCrashedOnLaunch() -> [String] {
        var crashed: [String: String] = [:]
        var remaining: [String: String] = [:]
        for (entry, name) in loading {
            let parts = entry.split(separator: ":", maxSplits: 1)
            guard parts.count == 2, let owner = Int32(parts[0]) else { continue }
            if owner == pid || kill(owner, 0) == 0 {
                remaining[entry] = name                // esta copia, u otra que sigue abierta
            } else {
                crashed[String(parts[1])] = name
            }
        }
        loading = remaining
        guard !crashed.isEmpty else { return [] }
        var list = blocked
        for (k, name) in crashed { list[k] = name }
        blocked = list
        return crashed.values.sorted()
    }

    static func unblock(_ key: String) {
        var list = blocked
        list[key] = nil
        blocked = list
    }
}

enum PluginCatalog {
    /// Listas ya escaneadas: el navegador abre al instante y se actualiza en segundo plano.
    @MainActor private static var cachedEffects: [AvailablePlugin]?
    @MainActor private static var cachedInstruments: [AvailablePlugin]?

    @MainActor static func cached(instruments: Bool) -> [AvailablePlugin]? {
        instruments ? cachedInstruments : cachedEffects
    }

    /// Escanea los Audio Units instalados fuera del hilo principal, suma los VST3 y guarda el resultado.
    @MainActor static func load(instruments: Bool) async -> [AvailablePlugin] {
        var list = await Task.detached(priority: .userInitiated) {
            instruments ? availableInstruments() : availableEffects()
        }.value
        #if os(macOS)
        list += VST3Catalog.shared.plugins(instruments: instruments)
        list.sort(by: sortOrder)
        #endif
        if instruments { cachedInstruments = list } else { cachedEffects = list }
        return list
    }

    /// Worship Sounds primero; después por nombre; con el mismo nombre, el AU antes que el VST3.
    static func sortOrder(_ lhs: AvailablePlugin, _ rhs: AvailablePlugin) -> Bool {
        if lhs.isWorshipSounds != rhs.isWorshipSounds { return lhs.isWorshipSounds }
        let byName = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
        if byName != .orderedSame { return byName == .orderedAscending }
        return lhs.format == .audioUnit && rhs.format == .vst3
    }

    /// Los VST3 se registran como Audio Units con este fabricante: no se listan dos veces.
    private static var isVST3Code: (UInt32) -> Bool {
        { $0 == 0x5753_5633 }   // "WSV3"
    }

    /// Deja las dos listas preparadas al abrir un proyecto.
    @MainActor static func warmUp() {
        Task {
            if cachedInstruments == nil { _ = await load(instruments: true) }
            if cachedEffects == nil { _ = await load(instruments: false) }
        }
    }

    static func availableEffects() -> [AvailablePlugin] {
        let manager = AVAudioUnitComponentManager.shared()
        let types: [OSType] = [kAudioUnitType_Effect, kAudioUnitType_MusicEffect]
        let components = types.flatMap { type in
            manager.components(matching: AudioComponentDescription(
                componentType: type, componentSubType: 0, componentManufacturer: 0,
                componentFlags: 0, componentFlagsMask: 0))
        }
        var seen = Set<String>()
        return components.compactMap { c -> AvailablePlugin? in
            let d = c.audioComponentDescription
            guard !isVST3Code(d.componentManufacturer) else { return nil }
            let plugin = AvailablePlugin(name: c.name, manufacturerName: c.manufacturerName,
                                         componentType: d.componentType, componentSubType: d.componentSubType,
                                         componentManufacturer: d.componentManufacturer)
            return seen.insert(plugin.id).inserted ? plugin : nil
        }
        .sorted(by: sortOrder)
    }

    /// Instrumentos virtuales (AU de tipo MusicDevice): pianos, pads, sintes, samplers.
    static func availableInstruments() -> [AvailablePlugin] {
        let manager = AVAudioUnitComponentManager.shared()
        let components = manager.components(matching: AudioComponentDescription(
            componentType: kAudioUnitType_MusicDevice, componentSubType: 0, componentManufacturer: 0,
            componentFlags: 0, componentFlagsMask: 0))
        var seen = Set<String>()
        return components.compactMap { c -> AvailablePlugin? in
            let d = c.audioComponentDescription
            guard !isVST3Code(d.componentManufacturer) else { return nil }
            let plugin = AvailablePlugin(name: c.name, manufacturerName: c.manufacturerName,
                                         componentType: d.componentType, componentSubType: d.componentSubType,
                                         componentManufacturer: d.componentManufacturer)
            return seen.insert(plugin.id).inserted ? plugin : nil
        }
        .sorted(by: sortOrder)
    }

    /// Instrumento por defecto de Apple: piano General MIDI en Mac, sampler en iPhone.
    static var defaultInstrument: PluginRef {
        #if os(macOS)
        PluginRef(name: "Piano (Apple DLS)", manufacturerName: "Apple", componentType: kAudioUnitType_MusicDevice,
                  componentSubType: kAudioUnitSubType_DLSSynth, componentManufacturer: kAudioUnitManufacturer_Apple)
        #else
        PluginRef(name: "Sampler (Apple)", manufacturerName: "Apple", componentType: kAudioUnitType_MusicDevice,
                  componentSubType: kAudioUnitSubType_Sampler, componentManufacturer: kAudioUnitManufacturer_Apple)
        #endif
    }

    static func description(for ref: PluginRef) -> AudioComponentDescription {
        AudioComponentDescription(componentType: ref.componentType, componentSubType: ref.componentSubType,
                                  componentManufacturer: ref.componentManufacturer,
                                  componentFlags: 0, componentFlagsMask: 0)
    }

    /// Crea el plugin en el hilo principal: varios (Arturia, por ejemplo) se caen si se crean en otro hilo.
    @MainActor
    static func instantiate(_ ref: PluginRef, onSendBus: Bool = false) async throws -> AVAudioUnit {
        if PluginGuard.isBlocked(ref) { throw PluginError.blocked(ref.name) }
        #if os(macOS)
        // Un VST3 recién instalado puede estar escaneándose todavía: esperar a que quede registrado.
        if isVST3Code(ref.componentManufacturer), await !VST3Catalog.shared.isRegistered(ref) {
            await VST3Catalog.shared.waitForScan()
            guard await VST3Catalog.shared.isRegistered(ref) else {
                throw PluginError.instantiationFailed("\(ref.name) (VST3 no instalado)")
            }
        }
        #endif
        let desc = description(for: ref)
        PluginGuard.willLoad(ref)
        defer { PluginGuard.didLoad(ref) }
        let unit: AVAudioUnit = try await withCheckedThrowingContinuation { continuation in
            AVAudioUnit.instantiate(with: desc, options: []) { unit, error in
                if let unit {
                    continuation.resume(returning: unit)
                } else {
                    continuation.resume(throwing: error ?? PluginError.instantiationFailed(ref.name))
                }
            }
        }
        if let data = ref.state,
           let state = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            unit.auAudioUnit.fullState = state
        }
        if ref.state == nil { applyFreshDefaults(to: unit, ref: ref, onSendBus: onSendBus) }
        unit.auAudioUnit.shouldBypassEffect = ref.isBypassed
        return unit
    }

    /// Ajustes al cargar un plugin por primera vez (sin estado guardado).
    @MainActor
    static func applyFreshDefaults(to unit: AVAudioUnit, ref: PluginRef, onSendBus: Bool = false) {
        if onSendBus { makeFullyWet(unit) }
        // WorshipKeys trae el pad integrado prendido en su preset de inicio: arranca apagado y lo prende quien quiera.
        if ref.name.localizedCaseInsensitiveContains("WorshipKeys"),
           let pad = unit.auAudioUnit.parameterTree?.allParameters.first(where: {
               $0.identifier == "pad_on" || $0.displayName.caseInsensitiveCompare("Pad on") == .orderedSame
           }) {
            pad.value = 0
        }
    }

    /// En una pista de envío el efecto tiene que devolver solo el efecto (100 % "wet"): la señal original ya suena
    /// por cada pista. Si el plugin deja pasar parte de la original (casi todas las reverbs y delays arrancan al
    /// 50 %), esa parte se suma otra vez a la mezcla y el master se pasa del máximo: el audio sale roto.
    /// Pone al máximo la perilla de mezcla (Mix, Dry/Wet…) y al mínimo un nivel "Dry" aparte, si los tiene.
    /// Devuelve cuántos parámetros cambió.
    @MainActor @discardableResult
    static func makeFullyWet(_ unit: AVAudioUnit) -> Int {
        var changed = 0
        for p in unit.auAudioUnit.parameterTree?.allParameters ?? [] where p.flags.contains(.flag_IsWritable) {
            switch wetDryRole(of: p) {
            case .mix?:
                p.value = p.maxValue
                changed += 1
            case .dry?:
                p.value = p.minValue
                changed += 1
            case nil:
                break
            }
        }
        return changed
    }

    enum WetDryRole { case mix, dry }

    /// ¿Es la perilla de mezcla (seco/efecto) o un nivel "seco" aparte? Los nombres pueden venir traducidos
    /// (los plugins de Apple, en una Mac en español: "Mezcla seco/mojado").
    static func wetDryRole(of p: AUParameter) -> WetDryRole? {
        let mixNames: Set<String> = ["mix", "wetdry", "drywet", "drywetmix", "wetdrymix", "fxmix", "effectmix", "blend",
                                     "mezcla", "secomojado", "mojadoseco", "mezclasecomojado", "mezclamojadoseco",
                                     "mezclasecoefecto", "secoefecto", "mezcladeefecto", "mezclaefecto"]
        let dryNames: Set<String> = ["dry", "drylevel", "drygain", "drymix", "dryout", "seco", "nivelseco", "señalseca"]
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter } }
        let names = [key(p.displayName), key(p.identifier)]
        if names.contains(where: mixNames.contains) { return .mix }
        if names.contains(where: dryNames.contains) { return .dry }
        return nil
    }

    static func serializedState(of unit: AVAudioUnit) -> Data? {
        guard let state = unit.auAudioUnit.fullState else { return nil }
        return try? PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
    }

    @MainActor
    static func requestViewController(for unit: AVAudioUnit) async -> PlatformViewController? {
        let custom: PlatformViewController? = await withCheckedContinuation { continuation in
            unit.auAudioUnit.requestViewController { vc in
                // Algunos plugins responden desde otro hilo: volver siempre al principal.
                DispatchQueue.main.async { continuation.resume(returning: vc) }
            }
        }
        if let custom { return custom }
        #if os(macOS)
        // Sin interfaz propia (p. ej. el piano de Apple): mostrar los parámetros con la vista genérica.
        let generic = AUGenericView(audioUnit: unit.audioUnit, displayFlags: [.viewTitleDisplayFlag, .viewParametersDisplayFlag])
        generic.frame.size = NSSize(width: max(480, generic.frame.width), height: max(240, generic.frame.height))
        let controller = NSViewController()
        controller.view = generic
        controller.preferredContentSize = generic.frame.size
        return controller
        #else
        return nil
        #endif
    }
}
