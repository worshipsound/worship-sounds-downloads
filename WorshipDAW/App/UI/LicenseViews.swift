import SwiftUI
#if os(macOS)
import AppKit
#endif

/// ¿Se puede usar el DAW? (en iPad/iPhone siempre: la licencia es solo de la versión para Mac que se vende en la web)
@MainActor enum WSLicenseGate { static var allowed = true }

#if os(macOS)

/// Etiqueta chica ("PRUEBA · 87 DÍAS"): abre el panel de licencia.
struct LicenseBadge: View {
    let license: WSLicenseManager
    @Binding var showPanel: Bool

    var body: some View {
        let st = license.status
        Button { showPanel = true } label: {
            Text(text(st))
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(color(st))
                .padding(.horizontal, 10).padding(.vertical, 3)
                .background(Capsule().fill(Color.black.opacity(0.75)))
                .overlay(Capsule().strokeBorder(color(st).opacity(st.state == .licensed ? 0.45 : 0.9), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help(tr("Licencia de Worship DAW"))
    }

    private func text(_ st: WSLicense.Status) -> String {
        switch st.state {
        case .licensed: return st.kind == "subscription" ? tr("PLAN MENSUAL ✓") : tr("LICENCIA ✓")
        case .expired: return tr("ACTIVAR LICENCIA")
        case .trial: return tr("PRUEBA") + " · \(st.daysLeft) " + (st.daysLeft == 1 ? tr("DÍA") : tr("DÍAS"))
        }
    }
    private func color(_ st: WSLicense.Status) -> Color {
        switch st.state { case .licensed: return .green; case .expired: return .red; case .trial: return HW.gold }
    }
}

/// Panel: estado, activar con la clave, comprar para siempre, liberar esta computadora.
struct LicensePanel: View {
    let license: WSLicenseManager
    var canClose = true
    var onClose: () -> Void = {}
    @State private var key = ""
    @State private var message = ""
    @State private var good = false

    var body: some View {
        let st = license.status
        VStack(alignment: .leading, spacing: 14) {
            Text(license.productName).font(.system(size: 22, weight: .bold)).foregroundStyle(HW.gold)
            Text(statusText(st))
                .font(.system(size: 13.5))
                .foregroundStyle(st.state == .expired ? Color.red : Color.white.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
            if st.state != .licensed {
                Text(tr("Tu clave (la recibís al comprar):")).font(.system(size: 11.5)).foregroundStyle(HW.dim)
                HStack {
                    TextField("WS-XXXX-XXXX-XXXX-XXXX", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 15, design: .monospaced))
                        .onSubmit(activate)
                    Button(license.busy ? "…" : tr("ACTIVAR"), action: activate)
                        .disabled(license.busy)
                        .keyboardShortcut(.defaultAction)
                }
            }
            if !message.isEmpty {
                Text(message).font(.system(size: 12.5)).foregroundStyle(good ? Color.green : Color.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(tr("COMPRAR PARA SIEMPRE · USD 99")) { NSWorkspace.shared.open(license.buyURL) }
                Spacer()
                if st.state == .licensed {
                    Button(tr("LIBERAR ESTA COMPUTADORA")) {
                        Task { let r = await license.deactivate(); good = r.0; message = r.1 }
                    }.disabled(license.busy)
                }
                if canClose || st.state != .expired { Button(tr("CERRAR"), action: onClose) }
            }
            Text(tr("Se paga una sola vez y es tuya para siempre. La licencia se puede usar en 2 computadoras y anda sin internet. Tus proyectos no se pierden."))
                .font(.system(size: 10.5)).foregroundStyle(HW.dim).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 520)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(hex: 0x15181D)))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(HW.gold.opacity(0.6), lineWidth: 1))
    }

    private func statusText(_ st: WSLicense.Status) -> String {
        switch st.state {
        case .licensed:
            return st.kind == "subscription"
                ? tr("Activado con el plan mensual") + " (\(st.key ?? ""))."
                : tr("Licencia para siempre activada en esta computadora") + " (\(st.key ?? ""))."
        case .expired: return tr(st.message)
        case .trial:
            return tr("Período de prueba: te quedan") + " \(st.daysLeft) " + tr("días con todo funcionando. Después, comprá la licencia: una sola vez y para siempre.")
        }
    }

    private func activate() {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !k.isEmpty else { message = tr("Escribí o pegá tu clave."); good = false; return }
        message = tr("Activando…"); good = true
        Task {
            let r = await license.activate(k)
            good = r.0; message = r.1
            if r.0 { key = "" }
        }
    }
}

/// Encima de toda la app: la etiqueta, el panel, y si terminó la prueba, el panel sin poder usar el DAW.
struct LicenseLayer: ViewModifier {
    @State private var license = WSLicenseManager(product: "daw", productName: "Worship DAW")
    @State private var showPanel = false
    private let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    func body(content: Content) -> some View {
        let expired = license.status.state == .expired
        content
            .allowsHitTesting(!expired)
            .blur(radius: expired ? 6 : 0)
            .overlay(alignment: .bottomLeading) {
                if !expired { LicenseBadge(license: license, showPanel: $showPanel).padding(8) }
            }
            .overlay {
                if expired || showPanel {
                    ZStack {
                        Color.black.opacity(0.6).ignoresSafeArea()
                            .onTapGesture { if !expired { showPanel = false } }
                        LicensePanel(license: license, canClose: !expired) { showPanel = false }
                    }
                }
            }
            .task { await license.refresh() }
            .onReceive(tick) { _ in license.recompute() }
            .onChange(of: license.status, initial: true) { _, st in WSLicenseGate.allowed = st.state != .expired }
    }
}

extension View {
    func worshipLicense() -> some View { modifier(LicenseLayer()) }
}
#endif
