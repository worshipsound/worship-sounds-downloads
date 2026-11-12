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
    var errorDescription: String? {
        switch self {
        case .instantiationFailed(let name): "No se pudo cargar el plugin \(name)."
        }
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

    static func instantiate(_ ref: PluginRef) async throws -> AVAudioUnit {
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
        unit.auAudioUnit.shouldBypassEffect = ref.isBypassed
        return unit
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
