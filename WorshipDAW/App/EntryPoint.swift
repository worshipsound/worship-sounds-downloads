import SwiftUI

/// Punto de entrada. En Mac la app también se usa como escáner de plugins VST3 en un proceso aparte
/// (`-WorshipScanVST3 <ruta>`): en ese caso escanea, imprime el resultado y termina sin abrir ventanas.
@main
enum EntryPoint {
    static func main() {
        #if os(macOS)
        VST3ScanTool.runIfRequested()
        #endif
        // Idioma elegido en Preferencias (español por defecto), antes de leer cualquier texto.
        AppLanguage.applyAtLaunch()
        WorshipDAWApp.main()
    }
}
