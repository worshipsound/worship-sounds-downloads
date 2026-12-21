import SwiftUI
import WorshipDAWCore

/// Sistema visual "hardware" de Worship Sounds: pizarra oscura de metal cepillado con acentos dorados,
/// la misma paleta que los plugins (`ProSkin.h` → `HW`).
enum Theme {
    static let background = HW.bg                                           // #141619
    static let panel = Color(hex: 0x1C1F24)
    static let elevated = Color(hex: 0x2A2F36)
    static let lane = Color(hex: 0x16181C)
    static let laneAlt = Color(hex: 0x1A1D21)
    static let stroke = Color.black.opacity(0.75)
    static let strokeStrong = Color.white.opacity(0.12)
    static let textPrimary = HW.text
    static let textSecondary = HW.dim
    static let textTertiary = HW.faint

    static let accent = HW.gold                                             // dorado
    static let accent2 = HW.blue                                            // azul
    static let record = HW.red
    static let solo = HW.gold
    static let mute = HW.amber
    static let playhead = Color.white
    static let loop = HW.blue

    static let accentGradient = LinearGradient(colors: [HW.goldHi, HW.gold, HW.goldLo], startPoint: .top, endPoint: .bottom)

    static let corner: CGFloat = 5
    static let smallCorner: CGFloat = 4

    static func display(_ size: CGFloat, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func mono(_ size: CGFloat, weight: Font.Weight = .medium) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

extension TrackColor {
    var color: Color {
        switch self {
        case .violet: Color(red: 0.62, green: 0.48, blue: 1.0)
        case .indigo: Color(red: 0.42, green: 0.47, blue: 1.0)
        case .sky: Color(red: 0.33, green: 0.72, blue: 1.0)
        case .teal: Color(red: 0.2, green: 0.83, blue: 0.8)
        case .mint: Color(red: 0.38, green: 0.9, blue: 0.62)
        case .lime: Color(red: 0.7, green: 0.9, blue: 0.3)
        case .amber: Color(red: 1.0, green: 0.74, blue: 0.27)
        case .coral: Color(red: 1.0, green: 0.5, blue: 0.4)
        case .rose: Color(red: 1.0, green: 0.42, blue: 0.62)
        case .slate: Color(red: 0.6, green: 0.64, blue: 0.74)
        }
    }

    var displayName: String {
        switch self {
        case .violet: tr("Violeta")
        case .indigo: tr("Índigo")
        case .sky: tr("Cielo")
        case .teal: tr("Turquesa")
        case .mint: tr("Menta")
        case .lime: tr("Lima")
        case .amber: tr("Ámbar")
        case .coral: tr("Coral")
        case .rose: tr("Rosa")
        case .slate: tr("Pizarra")
        }
    }
}

extension SectionKind {
    var color: Color { defaultColor.color }
}

// MARK: - Modificadores

struct PanelBackground: ViewModifier {
    var corner: CGFloat = Theme.corner
    func body(content: Content) -> some View {
        content.metalPlate(radius: corner)
    }
}

extension View {
    func panel(corner: CGFloat = Theme.corner) -> some View {
        modifier(PanelBackground(corner: corner))
    }
}

/// Tecla metálica cuadrada (M / S / R, etc.): encendida se ilumina con su color.
struct PillToggle: View {
    let label: String
    let isOn: Bool
    let tint: Color
    var size: CGFloat = 24
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: size * 0.44, weight: .heavy))
                .frame(width: size, height: size * 0.86)
                .foregroundStyle(isOn ? Color.black.opacity(0.85) : HW.text.opacity(0.85))
                .background(MetalKeyFace(isOn: isOn, tint: tint))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}

/// Botón de encendido de efectos, como el de REAPER: verde = prendido; gris = apagado (bypass).
/// Se usa al lado de cada plugin y, en la pista, para prender o apagar toda la cadena de efectos.
struct FXPowerButton: View {
    let isOn: Bool
    var size: CGFloat = 16
    var isEnabled: Bool = true
    var help: String = ""
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "power")
                .font(.system(size: size * 0.56, weight: .heavy))
                .frame(width: size, height: size * 0.86)
                .foregroundStyle(isOn && isEnabled ? Color.black.opacity(0.85) : HW.text.opacity(isEnabled ? 0.7 : 0.3))
                .background(MetalKeyFace(isOn: isOn && isEnabled, tint: HW.green))
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
        .disabled(!isEnabled)
        .help(help)
    }
}

/// Fondo de una tecla metálica (apagada: acero oscuro; encendida: color con brillo).
struct MetalKeyFace: View {
    var isOn: Bool
    var tint: Color
    var corner: CGFloat = 3

    var body: some View {
        RoundedRectangle(cornerRadius: corner, style: .continuous)
            .fill(isOn
                  ? AnyShapeStyle(LinearGradient(colors: [tint.mix(.white, 0.3), tint.opacity(0.9)], startPoint: .top, endPoint: .bottom))
                  : AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x4A5058), Color(hex: 0x2A2E34)], startPoint: .top, endPoint: .bottom)))
            .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(HW.edge, lineWidth: 1))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(isOn ? 0.4 : 0.16)).frame(height: 1).padding(.horizontal, 2).padding(.top, 1)
            }
            .shadow(color: isOn ? tint.opacity(0.6) : .black.opacity(0.5), radius: isOn ? 5 : 1, y: isOn ? 0 : 1)
    }
}

/// Botón de icono de la barra (tecla metálica cuadrada).
struct TransportButton: View {
    let systemName: String
    var isActive = false
    var tint: Color = Theme.textPrimary
    var size: CGFloat = 34
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size * 0.4, weight: .semibold))
                .foregroundStyle(isActive ? Color.black.opacity(0.85) : HW.text.opacity(0.88))
                .frame(width: size, height: size * 0.82)
                .background(MetalKeyFace(isOn: isActive, tint: tint == Theme.textPrimary ? HW.gold : tint))
        }
        .buttonStyle(.plain)
    }
}

extension View {
    /// Tamaño mínimo para hojas en Mac (en iPhone la hoja ocupa la pantalla).
    @ViewBuilder
    func macSheetFrame(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, minHeight: height)
        #else
        self
        #endif
    }
}

// MARK: - Regiones e iconos de pista (estilo hardware)

extension Track {
    private var lowerName: String { name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }

    /// Voces y guitarras van en dorado; el resto en azul (como en el diseño de referencia).
    var isVocalOrGuitar: Bool {
        let n = lowerName
        return ["voz", "vox", "vocal", "coro", "choir", "cant", "lead", "guit", "gtr", "acust", "electric"]
            .contains { n.contains($0) }
    }

    /// Color de los clips: el color elegido para la pista, apagado hacia el gris del panel (como los ítems de REAPER).
    var regionTint: Color { color.color.mix(Color(hex: 0x1C2027), 0.42) }

    /// Icono de la pista según su nombre o tipo.
    var symbol: String {
        if isBus { return "arrow.triangle.branch" }
        if role == .guide { return "person.wave.2.fill" }
        let n = lowerName
        if n.contains("coro") || n.contains("choir") { return "person.3.fill" }
        if n.contains("voz") || n.contains("vox") || n.contains("vocal") || n.contains("cant") { return "music.mic" }
        if n.contains("guit") || n.contains("gtr") { return "guitars.fill" }
        if n.contains("bajo") || n.contains("bass") { return "waveform.path" }
        if n.contains("bater") || n.contains("drum") || n.contains("kick") || n.contains("snare") || n.contains("perc") { return "circle.circle" }
        if n.contains("pad") || n.contains("synth") || n.contains("sinte") { return "waveform" }
        if isInstrument || n.contains("piano") || n.contains("key") || n.contains("teclad") { return "pianokeys" }
        return "waveform"
    }
}
