import SwiftUI

// Worship Sounds "hardware" skin for the DAW, the SwiftUI twin of the plugins' ProSkin.h:
// brushed dark-slate rack modules with screws, knurled knobs with a gold pointer, metal keys,
// recessed displays and segment meters. Same palette as `ws::pc` so the DAW and plugins match.

enum HW {
    // ws::pc
    static let bg = Color(hex: 0x141619)
    static let bar = Color(hex: 0x0C0E10)
    static let panelTop = Color(hex: 0x30353C)
    static let panelBot = Color(hex: 0x1E2227)
    static let plate = Color(hex: 0x2A2F36)
    static let edge = Color(hex: 0x050607)
    static let display = Color(hex: 0x0A0D11)
    static let text = Color(hex: 0xE8EAEE)
    static let dim = Color(hex: 0xA3AAB4)
    static let faint = Color(hex: 0x656C76)
    static let tick = Color(hex: 0x444A52)
    static let gold = Color(hex: 0xD9B468)
    static let goldHi = Color(hex: 0xF3D99F)
    static let goldLo = Color(hex: 0x8D6A2C)
    static let blue = Color(hex: 0x79B4FF)
    static let green = Color(hex: 0x6FE08A)
    static let amber = Color(hex: 0xFFB648)
    static let red = Color(hex: 0xFF5A4E)

    // DAW region colours (reference: gold for vocals/guitars, blue for the rest)
    static let regionGold = Color(hex: 0xB89650)
    static let regionBlue = Color(hex: 0x3D5F92)

    static func label(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .default)
    }

    static func readout(_ size: CGFloat) -> Font {
        .system(size: size, weight: .semibold, design: .monospaced)
    }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }
}

// MARK: - Brushed metal

/// Deterministic pseudo-random, so the brushing never "swims" between redraws.
private struct SeededRandom {
    var state: UInt64
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
    }
}

/// Horizontal brushed-metal streaks over a base colour.
struct BrushedMetal: View {
    var base: Color = HW.plate
    var strength: Double = 1

    var body: some View {
        Canvas(rendersAsynchronously: false) { ctx, size in
            ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(base))
            var rnd = SeededRandom(state: 1234)
            var streak = 0.0
            var y: CGFloat = 0
            while y < size.height {
                streak = streak * 0.55 + (rnd.next() - 0.5) * 0.9
                let v = streak * 0.05 * strength
                let line = Path(CGRect(x: 0, y: y, width: size.width, height: 1))
                ctx.fill(line, with: .color(v >= 0 ? Color.white.opacity(v) : Color.black.opacity(-v * 1.4)))
                y += 1
            }
            // a few longer, lighter scratches
            for _ in 0..<Int(size.height / 6) {
                let sy = rnd.next() * size.height
                let sx = rnd.next() * size.width
                let w = (0.2 + rnd.next() * 0.5) * size.width
                ctx.fill(Path(CGRect(x: sx - w / 2, y: sy, width: w, height: 0.6)),
                         with: .color(Color.white.opacity(0.025 * strength)))
            }
            // top light, bottom shade
            ctx.fill(Path(CGRect(origin: .zero, size: size)),
                     with: .linearGradient(Gradient(colors: [Color.white.opacity(0.13), Color.black.opacity(0.19)]),
                                           startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

// MARK: - Screw / LED

struct Screw: View {
    var size: CGFloat = 7.2
    var angle: Double = 0.6

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [Color(hex: 0xC9CED6), Color(hex: 0x3B4048)],
                                     center: UnitPoint(x: 0.3, y: 0.25), startRadius: 0, endRadius: size))
            Circle().strokeBorder(Color(hex: 0x15171A), lineWidth: 0.8)
            Rectangle()
                .fill(Color(hex: 0x22252A))
                .frame(width: size * 0.75, height: size * 0.13)
                .rotationEffect(.radians(angle))
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.55), radius: 0, x: 0, y: 1)
    }
}

struct HWLED: View {
    var on: Bool
    var color: Color = HW.green
    var size: CGFloat = 7

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: on ? [color.opacity(1).mix(.white, 0.5), color] : [color.opacity(0.25), Color(hex: 0x15181B)],
                                 center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: size))
            .overlay(Circle().strokeBorder(HW.edge, lineWidth: 1))
            .frame(width: size, height: size)
            .shadow(color: on ? color.opacity(0.8) : .clear, radius: size * 0.8)
    }
}

extension Color {
    /// Cheap mix for highlight tints (falls back to the colour itself on older systems).
    func mix(_ other: Color, _ amount: Double) -> Color {
        mix(with: other, by: amount)
    }
}

// MARK: - Recessed display

struct InsetDisplay: ViewModifier {
    var radius: CGFloat = 4
    var fill: Color = HW.display

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(fill)
                    .overlay(
                        RoundedRectangle(cornerRadius: radius, style: .continuous)
                            .fill(LinearGradient(colors: [Color.black.opacity(0.45), .clear],
                                                 startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.35)))
                    )
            )
            .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.black, lineWidth: 1))
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color.white.opacity(0.13), lineWidth: 1)
                    .offset(y: 1)
            )
    }
}

extension View {
    func insetDisplay(radius: CGFloat = 4, fill: Color = HW.display) -> some View {
        modifier(InsetDisplay(radius: radius, fill: fill))
    }

    /// Brushed slate plate with bevel and drop shadow (no title, no screws).
    func metalPlate(radius: CGFloat = 5, base: Color = HW.plate) -> some View {
        background(
            BrushedMetal(base: base)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(HW.edge, lineWidth: 1))
                .overlay(alignment: .top) {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(height: 1).padding(.horizontal, radius).padding(.top, 1)
                }
                .shadow(color: .black.opacity(0.5), radius: 2, x: 0, y: 2)
        )
    }
}

// MARK: - Rack module

/// Rack module: brushed slate plate, screws in the corners and a title with an optional LED.
struct RackModule<Content: View>: View {
    var title: String
    var led: Bool? = nil
    var ledColor: Color = HW.green
    var base: Color = HW.plate
    var screws = true
    var trailing: AnyView? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let led { HWLED(on: led, color: ledColor, size: 6.5) }
                Text(tr(title).uppercased())
                    .font(HW.label(11))
                    .tracking(0.6)
                    .foregroundStyle(HW.text)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let trailing { trailing }
            }
            .padding(.leading, screws ? 16 : 2)
            .padding(.trailing, screws ? 16 : 2)
            content()
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 8)
        .metalPlate(base: base)
        .overlay {
            if screws {
                GeometryReader { geo in
                    let s: CGFloat = 8.5
                    Screw(angle: 0.5).position(x: s, y: s)
                    Screw(angle: 1.9).position(x: geo.size.width - s, y: s)
                    if geo.size.height > 60 {
                        Screw(angle: 2.4).position(x: s, y: geo.size.height - s)
                        Screw(angle: 0.9).position(x: geo.size.width - s, y: geo.size.height - s)
                    }
                }
                .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Knob

/// Knurled black knob face with a metal cap, gold pointer and tick scale (drawing only). `value` is 0...1.
struct KnobFace: View {
    var value: Double
    var size: CGFloat = 34
    var accent: Color = HW.gold
    var bipolar = false

    var body: some View {
        Canvas { ctx, sz in Self.draw(ctx, sz, value: value, size: size, accent: accent, bipolar: bipolar) }
            .frame(width: size, height: size)
    }

    static func draw(_ ctx: GraphicsContext, _ sz: CGSize, value: Double, size: CGFloat, accent: Color, bipolar: Bool) {
        let a0 = -2.4, a1 = 2.4
        let cx = sz.width / 2, cy = sz.height / 2
        let R = min(sz.width, sz.height) / 2 - 1
        let small = size < 40
        let angle = a0 + value * (a1 - a0)
        let from = bipolar ? (a0 + a1) / 2 : a0
        let lo = min(from, angle), hi = max(from, angle)

        func pt(_ a: Double, _ r: CGFloat) -> CGPoint {
            CGPoint(x: cx + CGFloat(sin(a)) * r, y: cy - CGFloat(cos(a)) * r)
        }

        let nt = small ? 11 : 21
        let tIn = R - (small ? 3 : 4.5)
        for i in 0..<nt {
            let a = a0 + (a1 - a0) * Double(i) / Double(nt - 1)
            let lit = a >= lo - 0.001 && a <= hi + 0.001
            var p = Path()
            p.move(to: pt(a, tIn)); p.addLine(to: pt(a, R))
            ctx.stroke(p, with: .color(lit ? accent : HW.tick), lineWidth: lit ? 1.6 : 1.2)
        }

        let kr = R - (small ? 4.5 : 7)
        let shadow = Path(ellipseIn: CGRect(x: cx - kr * 1.15, y: cy - kr * 1.15 + 2.5, width: kr * 2.3, height: kr * 2.3))
        ctx.fill(shadow, with: .radialGradient(Gradient(colors: [Color.black.opacity(0.55), .clear]),
                                               center: CGPoint(x: cx, y: cy + 2.5), startRadius: kr * 0.6, endRadius: kr * 1.15))
        ctx.fill(Path(ellipseIn: CGRect(x: cx - kr, y: cy - kr, width: kr * 2, height: kr * 2)), with: .color(Color(hex: 0x0D0F11)))
        let nk = small ? 20 : 36
        for i in 0..<nk {
            let a = 2 * Double.pi * Double(i) / Double(nk) + angle
            var p = Path()
            p.move(to: pt(a, kr - 0.5)); p.addLine(to: pt(a, kr * 0.84))
            ctx.stroke(p, with: .color(i % 2 == 0 ? Color(hex: 0x2C3035) : Color(hex: 0x17191C)), lineWidth: small ? 1 : 1.6)
        }
        let cr = kr * 0.8
        ctx.fill(Path(ellipseIn: CGRect(x: cx - cr, y: cy - cr, width: cr * 2, height: cr * 2)),
                 with: .linearGradient(Gradient(colors: [Color(hex: 0x6C727A), Color(hex: 0x1B1E21)]),
                                       startPoint: CGPoint(x: cx - cr * 0.5, y: cy - cr), endPoint: CGPoint(x: cx + cr * 0.4, y: cy + cr)))
        ctx.fill(Path(ellipseIn: CGRect(x: cx - cr * 0.86, y: cy - cr * 0.86, width: cr * 1.72, height: cr * 1.72)),
                 with: .linearGradient(Gradient(colors: [Color(hex: 0x3A3F45), Color(hex: 0x202326)]),
                                       startPoint: CGPoint(x: cx, y: cy - cr * 0.7), endPoint: CGPoint(x: cx, y: cy + cr * 0.7)))
        ctx.fill(Path(ellipseIn: CGRect(x: cx - cr * 0.7, y: cy - cr * 0.92, width: cr * 1.4, height: cr * 0.9)),
                 with: .linearGradient(Gradient(colors: [Color.white.opacity(0.33), .clear]),
                                       startPoint: CGPoint(x: cx, y: cy - cr), endPoint: CGPoint(x: cx, y: cy - cr * 0.1)))
        ctx.stroke(Path(ellipseIn: CGRect(x: cx - kr, y: cy - kr, width: kr * 2, height: kr * 2)), with: .color(HW.edge), lineWidth: 1)

        var ptr = Path()
        ptr.move(to: pt(angle, kr - 1.5)); ptr.addLine(to: pt(angle, cr * 0.35))
        ctx.stroke(ptr, with: .color(accent.opacity(0.35)), style: StrokeStyle(lineWidth: small ? 3.5 : 4.5, lineCap: .round))
        ctx.stroke(ptr, with: .color(accent.mix(.white, 0.35)), style: StrokeStyle(lineWidth: small ? 1.6 : 2.2, lineCap: .round))
    }
}

/// Draggable hardware knob (vertical drag, double-click resets). `value` is 0...1.
struct HWKnob: View {
    @Binding var value: Double
    var label: String? = nil
    var size: CGFloat = 34
    var accent: Color = HW.gold
    var bipolar = false

    @State private var dragStart: Double?

    var body: some View {
        VStack(spacing: 2) {
            KnobFace(value: value, size: size, accent: accent, bipolar: bipolar)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { g in
                            if dragStart == nil { dragStart = value }
                            let delta = Double(-g.translation.height + g.translation.width * 0.3) / 180
                            value = min(1, max(0, (dragStart ?? value) + delta))
                        }
                        .onEnded { _ in dragStart = nil }
                )
                .onTapGesture(count: 2) { if bipolar { value = 0.5 } }
            if let label {
                Text(tr(label))
                    .font(HW.label(8.5, weight: .semibold))
                    .foregroundStyle(HW.dim)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}

// MARK: - Metal key (MUTE / SOLO / transport)

struct MetalKey: View {
    var label: String? = nil
    var systemImage: String? = nil
    var isOn = false
    var tint: Color = HW.gold
    var width: CGFloat? = nil
    var height: CGFloat = 20
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage).font(.system(size: height * 0.48, weight: .bold))
                }
                if let label {
                    Text(tr(label)).font(HW.label(height * 0.45)).tracking(0.4)
                }
            }
            .foregroundStyle(isOn ? Color.black.opacity(0.85) : HW.text.opacity(0.9))
            .frame(width: width, height: height)
            .frame(minWidth: height)
            .padding(.horizontal, width == nil ? 7 : 0)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(isOn
                          ? AnyShapeStyle(LinearGradient(colors: [tint.mix(.white, 0.25), tint.opacity(0.85)], startPoint: .top, endPoint: .bottom))
                          : AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x4A5058), Color(hex: 0x2A2E34)], startPoint: .top, endPoint: .bottom)))
            )
            .overlay(RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(HW.edge, lineWidth: 1))
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(isOn ? 0.35 : 0.16)).frame(height: 1).padding(.horizontal, 2).padding(.top, 1)
            }
            .shadow(color: isOn ? tint.opacity(0.55) : .black.opacity(0.5), radius: isOn ? 5 : 1, y: isOn ? 0 : 1)
        }
        .buttonStyle(.plain)
        .contentShape(Rectangle())
    }
}

// MARK: - Meters

/// Vertical LED segment meter (green / amber / red), level and hold 0...1.
struct SegmentMeter: View {
    var level: Double
    var hold: Double = 0
    var segmentHeight: CGFloat = 4

    var body: some View {
        Canvas { ctx, sz in
            let inner = CGRect(origin: .zero, size: sz).insetBy(dx: 2, dy: 3)
            let n = max(4, Int(inner.height / segmentHeight))
            let segH = inner.height / CGFloat(n)
            let lit = Int((min(1, max(0, level)) * Double(n)).rounded())
            let holdSeg = Int((min(1, max(0, hold)) * Double(n)).rounded())
            for i in 0..<n {
                let frac = Double(i) / Double(max(1, n - 1))
                let c = frac > 0.9 ? HW.red : (frac > 0.72 ? HW.amber : HW.green)
                let on = i < lit || (holdSeg > 0 && i == holdSeg - 1)
                let r = CGRect(x: inner.minX, y: inner.maxY - CGFloat(i + 1) * segH + 0.6, width: inner.width, height: segH - 1.2)
                ctx.fill(Path(r), with: .color(on ? c : c.opacity(0.13)))
            }
        }
        .insetDisplay(radius: 2, fill: Color(hex: 0x07090B))
    }
}

/// Horizontal segment bar (for LIMITER & LOUDNESS style read-outs), level 0...1.
struct SegmentBar: View {
    var level: Double
    var segmentWidth: CGFloat = 4

    var body: some View {
        Canvas { ctx, sz in
            let inner = CGRect(origin: .zero, size: sz).insetBy(dx: 3, dy: 2)
            let n = max(4, Int(inner.width / segmentWidth))
            let segW = inner.width / CGFloat(n)
            let lit = Int((min(1, max(0, level)) * Double(n)).rounded())
            for i in 0..<n {
                let frac = Double(i) / Double(max(1, n - 1))
                let c = frac > 0.9 ? HW.red : (frac > 0.72 ? HW.amber : HW.green)
                let r = CGRect(x: inner.minX + CGFloat(i) * segW + 0.6, y: inner.minY, width: segW - 1.2, height: inner.height)
                ctx.fill(Path(r), with: .color(i < lit ? c : c.opacity(0.13)))
            }
        }
        .insetDisplay(radius: 2, fill: Color(hex: 0x07090B))
    }
}

/// Analog VU meter with a cream face (value 0...1 across the scale).
struct VUMeter: View {
    var value: Double
    var caption = "VU"

    var body: some View {
        Canvas { ctx, sz in
            let face = CGRect(origin: .zero, size: sz).insetBy(dx: 3, dy: 3)
            ctx.fill(Path(roundedRect: face, cornerRadius: 2),
                     with: .linearGradient(Gradient(colors: [Color(hex: 0xF4E7C4), Color(hex: 0xCDB98A)]),
                                           startPoint: CGPoint(x: face.midX, y: face.minY), endPoint: CGPoint(x: face.midX, y: face.maxY)))
            let cx = face.midX, cy = face.maxY + face.height * 0.35
            let rad = face.height * 1.05
            let a0 = -0.8, a1 = 0.8
            func pt(_ a: Double, _ r: CGFloat) -> CGPoint { CGPoint(x: cx + CGFloat(sin(a)) * r, y: cy - CGFloat(cos(a)) * r) }
            for i in 0...10 {
                let a = a0 + (a1 - a0) * Double(i) / 10
                var p = Path()
                p.move(to: pt(a, rad)); p.addLine(to: pt(a, rad - (i % 2 == 0 ? 6 : 3.5)))
                ctx.stroke(p, with: .color(i >= 8 ? Color(hex: 0xC0392B) : Color(hex: 0x2B2722)), lineWidth: 1.1)
            }
            ctx.draw(Text(caption).font(.system(size: 7, weight: .bold)).foregroundColor(Color(hex: 0x2B2722)),
                     at: CGPoint(x: face.midX, y: face.minY + face.height * 0.62))
            let a = a0 + (a1 - a0) * min(1.08, max(0, value))
            var needle = Path()
            needle.move(to: CGPoint(x: cx, y: cy)); needle.addLine(to: pt(a, rad + 2))
            ctx.clip(to: Path(roundedRect: face, cornerRadius: 2))
            ctx.stroke(needle, with: .color(Color(hex: 0x1A1714)), lineWidth: 1.3)
            ctx.fill(Path(roundedRect: face, cornerRadius: 2),
                     with: .linearGradient(Gradient(colors: [Color.white.opacity(0.25), .clear]),
                                           startPoint: CGPoint(x: 0, y: face.minY), endPoint: CGPoint(x: 0, y: face.midY)))
        }
        .insetDisplay(radius: 4, fill: Color(hex: 0x0B0C0D))
    }
}

// MARK: - Fader

/// Vertical fader with a slot and a metal cap. `value` is 0...1.
struct HWFader: View {
    @Binding var value: Double
    var capWidth: CGFloat = 22
    var capHeight: CGFloat = 34
    var onEditingChanged: (Bool) -> Void = { _ in }

    @State private var dragStart: Double?

    var body: some View {
        GeometryReader { geo in
            let travel = max(1, geo.size.height - capHeight)
            let y = (1 - value) * travel
            ZStack(alignment: .top) {
                // slot
                Capsule()
                    .fill(Color.black)
                    .frame(width: 4)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
                    .padding(.vertical, capHeight / 2 - 2)
                    .frame(maxWidth: .infinity)
                // unity-ish tick marks
                VStack(spacing: 0) {
                    ForEach(0..<9) { i in
                        Rectangle().fill(HW.tick).frame(width: i % 4 == 0 ? 12 : 7, height: 1)
                        if i < 8 { Spacer(minLength: 0) }
                    }
                }
                .padding(.vertical, capHeight / 2)
                .frame(maxWidth: .infinity)
                .offset(x: -capWidth * 0.75)
                // cap
                FaderCap(width: capWidth, height: capHeight)
                    .offset(y: y)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { g in
                                if dragStart == nil { dragStart = value; onEditingChanged(true) }
                                value = min(1, max(0, (dragStart ?? value) - Double(g.translation.height / travel)))
                            }
                            .onEnded { _ in dragStart = nil; onEditingChanged(false) }
                    )
            }
        }
        .frame(minWidth: capWidth + 18)
    }
}

struct FaderCap: View {
    var width: CGFloat = 22
    var height: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(LinearGradient(stops: [
                    .init(color: Color(hex: 0xD9DDE2), location: 0),
                    .init(color: Color(hex: 0x8C939C), location: 0.45),
                    .init(color: Color(hex: 0x5A6068), location: 0.5),
                    .init(color: Color(hex: 0xA9AFB7), location: 1),
                ], startPoint: .top, endPoint: .bottom))
            VStack(spacing: 2.5) {
                ForEach(0..<3) { _ in
                    Rectangle().fill(Color.black.opacity(0.35)).frame(height: 1)
                }
            }
            .padding(.horizontal, 3)
            Rectangle().fill(Color.black.opacity(0.85)).frame(height: 1.4)
        }
        .frame(width: width, height: height)
        .overlay(RoundedRectangle(cornerRadius: 2.5, style: .continuous).strokeBorder(HW.edge, lineWidth: 1))
        .shadow(color: .black.opacity(0.7), radius: 2, y: 2)
    }
}

// MARK: - Small dark read-out (dB values, time)

struct Readout: View {
    var text: String
    var color: Color = HW.green
    var size: CGFloat = 10
    var minWidth: CGFloat = 0

    var body: some View {
        Text(text)
            .font(HW.readout(size))
            .foregroundStyle(color)
            .shadow(color: color.opacity(0.5), radius: 3)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .frame(minWidth: minWidth)
            .insetDisplay(radius: 3)
    }
}

// MARK: - Tab strip (SONGS / TEMPLATES / MEDIA, MIXER / CHANNELS)

struct HWTabStrip: View {
    let titles: [String]
    @Binding var selection: Int

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(titles.enumerated()), id: \.offset) { idx, t in
                Button { selection = idx } label: {
                    Text(tr(t).uppercased())
                        .font(HW.label(10.5, weight: idx == selection ? .bold : .semibold))
                        .tracking(0.5)
                        .foregroundStyle(idx == selection ? HW.text : HW.faint)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(idx == selection ? Color(hex: 0x262A30) : Color.clear)
                        .overlay(alignment: .bottom) {
                            Rectangle().fill(idx == selection ? HW.gold : Color.clear).frame(height: 1.5)
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .background(Color(hex: 0x17191D))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.black).frame(height: 1) }
    }
}

#if DEBUG
private struct HardwareSkinPreview: View {
    @State var k = 0.6
    @State var f = 0.7
    @State var tab = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HWTabStrip(titles: ["Songs", "Templates", "Media"], selection: $tab)
            RackModule(title: "Worship Vox Rack", led: true) {
                HStack(spacing: 14) {
                    HWKnob(value: $k, label: "DRIVE")
                    HWKnob(value: $k, label: "ROOM", size: 44)
                    VUMeter(value: k).frame(width: 64, height: 40)
                }
            }
            HStack(spacing: 10) {
                MetalKey(label: "MUTE") {}
                MetalKey(label: "SOLO", isOn: true) {}
                Readout(text: "-3.4dB")
                SegmentMeter(level: f, hold: 0.8).frame(width: 8, height: 120)
                HWFader(value: $f).frame(height: 140)
                SegmentBar(level: f).frame(width: 140, height: 9)
            }
        }
        .padding(20)
        .background(HW.bg)
    }
}

#Preview { HardwareSkinPreview() }
#endif
