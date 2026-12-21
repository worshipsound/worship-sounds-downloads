import SwiftUI
import WorshipDAWCore

/// Perilla rotativa con arrastre vertical. Doble toque = valor por defecto.
struct Knob: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var defaultValue: Double = 0
    var label: String
    var tint: Color = Theme.accent
    var size: CGFloat = 34
    var format: (Double) -> String = { String(format: "%.1f", $0) }
    var onBegin: () -> Void = {}

    @State private var dragStart: Double?

    private var normalized: Double {
        (value - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    var body: some View {
        VStack(spacing: 3) {
            KnobFace(value: normalized, size: size, accent: tint == Theme.textSecondary ? HW.gold : tint,
                     bipolar: range.lowerBound < 0 && range.upperBound > 0)
            .frame(width: size, height: size)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { g in
                        if dragStart == nil {
                            dragStart = value
                            onBegin()
                        }
                        let span = range.upperBound - range.lowerBound
                        let delta = Double(-g.translation.height + g.translation.width * 0.5) / 160 * span
                        value = min(range.upperBound, max(range.lowerBound, (dragStart ?? value) + delta))
                    }
                    .onEnded { _ in dragStart = nil }
            )
            .onTapGesture(count: 2) {
                onBegin()
                value = defaultValue
            }
            Text(dragStart != nil ? format(value) : tr(label).uppercased())
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(dragStart != nil ? HW.gold : HW.dim)
                .lineLimit(1)
        }
        .accessibilityElement()
        .accessibilityLabel(tr(label))
        .accessibilityValue(format(value))
        .accessibilityAdjustableAction { direction in
            let step = (range.upperBound - range.lowerBound) / 40
            switch direction {
            case .increment: value = min(range.upperBound, value + step)
            case .decrement: value = max(range.lowerBound, value - step)
            @unknown default: break
            }
        }
    }
}

/// Fader vertical en dB con escala no lineal (más resolución cerca de 0 dB).
struct Fader: View {
    @Binding var db: Double
    var meterLevel: Float = 0
    var tint: Color = Theme.accent
    var onBegin: () -> Void = {}

    @State private var dragStartPos: Double?

    static let maxDB = 6.0
    static let capHeight: CGFloat = 30

    /// Curva: 0 dB ≈ 0.78 del recorrido (la misma que usa la automatización de volumen).
    static func position(for db: Double) -> Double { VolumeScale.position(for: db) }

    static func db(for position: Double) -> Double { VolumeScale.db(for: position) }

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let pos = Fader.position(for: db)
            let meterDB = Decibels.fromLinear(meterLevel)
            let meterPos = Fader.position(for: meterDB)
            HStack(alignment: .bottom, spacing: 5) {
                ZStack(alignment: .bottom) {
                    // Escala
                    ForEach([6.0, 0, -6, -12, -24, -48], id: \.self) { mark in
                        Rectangle()
                            .fill(mark == 0 ? HW.dim : HW.tick)
                            .frame(width: mark == 0 ? 30 : 22, height: 1)
                            .offset(y: -(Self.capHeight / 2) - (h - Self.capHeight) * Fader.position(for: mark))
                    }
                    // Ranura
                    Capsule()
                        .fill(Color.black)
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                        .frame(width: 4)
                        .padding(.vertical, Self.capHeight / 2 - 2)
                    // Tapa metálica del fader
                    FaderCap(width: 24, height: Self.capHeight)
                        .overlay(Rectangle().fill(tint).frame(height: 1.5).opacity(0.9))
                        .offset(y: -(h - Self.capHeight) * pos)
                }
                .frame(width: 32)
                .frame(maxHeight: .infinity, alignment: .bottom)
                // Medidor de segmentos verde / ámbar / rojo
                SegmentMeter(level: meterPos, segmentHeight: 3.5)
                    .frame(width: 7)
                    .padding(.bottom, Self.capHeight / 2 - 4)
                    .padding(.top, Self.capHeight / 2 - 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if dragStartPos == nil {
                            dragStartPos = pos
                            onBegin()
                        }
                        let newPos = (dragStartPos ?? pos) - Double(g.translation.height / max(1, h - Self.capHeight))
                        db = (Fader.db(for: newPos) * 10).rounded() / 10
                    }
                    .onEnded { _ in dragStartPos = nil }
            )
            .onTapGesture(count: 2) {
                onBegin()
                db = 0
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Volumen")
        .accessibilityValue(String(format: "%.1f dB", db))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: db = min(Fader.maxDB, db + 1)
            case .decrement: db = max(Decibels.silence, db - 1)
            @unknown default: break
            }
        }
    }
}

/// Medidor horizontal compacto (cabecera de pista).
struct MiniMeter: View {
    let level: Float

    var body: some View {
        SegmentBar(level: Fader.position(for: Decibels.fromLinear(level)), segmentWidth: 3)
            .frame(height: 5)
    }
}

/// Perilla chica de paneo (cabecera de la pista, mezclador compacto): arrastrar a la derecha o hacia arriba
/// lleva el sonido a la derecha; a la izquierda o hacia abajo, a la izquierda. Doble clic = centro.
/// Clic derecho: posiciones rápidas (L100 … R100).
struct MiniPanKnob: View {
    @Binding var pan: Double
    var size: CGFloat = 18
    var showValue = true
    var onBegin: () -> Void = {}

    @State private var dragStart: Double?

    var body: some View {
        HStack(spacing: 3) {
            KnobFace(value: (pan + 1) / 2, size: size, accent: HW.gold, bipolar: true)
                .frame(width: size, height: size)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { g in
                            if dragStart == nil { dragStart = pan; onBegin() }
                            let delta = Double(g.translation.width - g.translation.height) / 120
                            pan = (min(1, max(-1, (dragStart ?? pan) + delta)) * 100).rounded() / 100
                        }
                        .onEnded { _ in dragStart = nil }
                )
                .onTapGesture(count: 2) { onBegin(); pan = 0 }
            if showValue {
                Text(formatPan(pan))
                    .font(Theme.mono(8.5))
                    .foregroundStyle(abs(pan) < 0.01 ? HW.dim : HW.gold)
                    .frame(width: 26, alignment: .leading)
            }
        }
        .help(tr("Paneo") + " " + formatPan(pan) + " · " + tr("Arrastrá a la izquierda o a la derecha. Doble clic = centro."))
        .contextMenu {
            ForEach([-1.0, -0.5, 0.0, 0.5, 1.0], id: \.self) { v in
                Button(formatPan(v)) { onBegin(); pan = v }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(tr("Paneo"))
        .accessibilityValue(formatPan(pan))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: pan = min(1, pan + 0.05)
            case .decrement: pan = max(-1, pan - 0.05)
            @unknown default: break
            }
        }
    }
}

func formatDB(_ db: Double) -> String {
    db <= Decibels.silence ? "-∞" : String(format: "%+.1f", db)
}

func formatPan(_ pan: Double) -> String {
    if abs(pan) < 0.01 { return "C" }
    return pan < 0 ? "L\(Int(-pan * 100))" : "R\(Int(pan * 100))"
}
