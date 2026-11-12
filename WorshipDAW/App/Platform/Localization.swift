import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Traduce un texto de la interfaz al idioma de la app. La clave es el texto en español (el idioma base):
/// si no hay traducción, se muestra tal cual. Para textos que llegan como `String` (menús armados en
/// código, nombres de opciones, avisos); los literales de SwiftUI (`Text("…")`) se traducen solos.
func tr(_ key: String) -> String {
    Bundle.main.localizedString(forKey: key, value: key, table: nil)
}

/// Idioma de la app (Preferencias › General › Idioma). Español por defecto; se aplica al abrir la app.
enum AppLanguage: String, CaseIterable, Identifiable {
    case spanish = "es"
    case english = "en"
    /// El idioma de la Mac (o del iPhone).
    case system

    static let defaultsKey = "app.language"

    var id: String { rawValue }

    /// Nombre en su propio idioma (así se reconoce aunque la app esté en otro).
    var displayName: String {
        switch self {
        case .spanish: "Español"
        case .english: "English"
        case .system: tr("Idioma del sistema")
        }
    }

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(AppLanguage.init(rawValue:)) ?? .spanish
    }

    /// Lo llama `EntryPoint` antes de que se lea cualquier texto: así toda la app (y sus menús) salen en ese idioma.
    static func applyAtLaunch() {
        let defaults = UserDefaults.standard
        switch current {
        case .system: defaults.removeObject(forKey: "AppleLanguages")
        case let language: defaults.set([language.rawValue], forKey: "AppleLanguages")
        }
    }

    /// Guarda el idioma; se aplica al volver a abrir la app.
    static func choose(_ language: AppLanguage) {
        UserDefaults.standard.set(language.rawValue, forKey: defaultsKey)
    }

    /// Idioma con el que está funcionando ahora.
    static var running: String { Bundle.main.preferredLocalizations.first ?? "es" }

    #if os(macOS)
    /// Cierra y vuelve a abrir la app (después de guardar), para aplicar el idioma nuevo.
    @MainActor
    static func relaunch(saving app: AppModel) {
        app.session?.saveNow()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        let url = Bundle.main.bundleURL
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in }
            NSApp.terminate(nil)
        }
    }
    #endif
}

/// Preferencias › General: idioma.
struct GeneralPreferences: View {
    let app: AppModel
    @State private var selected = AppLanguage.current

    var body: some View {
        Form {
            Section {
                Picker("Idioma", selection: $selected) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .onChange(of: selected) { _, language in AppLanguage.choose(language) }
            } header: {
                Text("Idioma")
            } footer: {
                Text("El idioma nuevo se aplica al volver a abrir Worship DAW (el proyecto se guarda antes).")
            }
            if selected != AppLanguage.current || needsRestart {
                Section {
                    #if os(macOS)
                    Button("Reiniciar ahora") { AppLanguage.relaunch(saving: app) }
                    #else
                    Text("Cierra y vuelve a abrir la app para ver el idioma nuevo.")
                    #endif
                }
            }
        }
        .formStyle(.grouped)
    }

    /// El idioma elegido no es el que está funcionando.
    private var needsRestart: Bool {
        switch selected {
        case .system: false
        case let language: !AppLanguage.running.hasPrefix(language.rawValue)
        }
    }
}
