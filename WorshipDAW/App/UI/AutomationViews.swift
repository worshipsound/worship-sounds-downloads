import SwiftUI
import WorshipDAWCore
#if os(macOS)
import AppKit
#endif

/// Línea de automatización de volumen dibujada sobre la pista (como una envolvente de REAPER en el carril).
///
/// Clic en la pista agrega un punto; arrastrar un punto lo mueve (tiempo y volumen); ⌥ + clic o clic derecho
/// lo borra. Entre puntos el volumen cambia en línea recta.
struct VolumeEnvelopeOverlay: View {
    let session: Session
    let track: Track
    let trackHeight: CGFloat
    let visibleStart: Double
    let visibleEnd: Double

    @State private var dragging: (id: UUID, time: Double, value: Double)?

    private static let inset: CGFloat = 7
    private var pps: Double { session.pixelsPerSecond }
    private var space: String { "envelope-\(track.id.uuidString)" }

    private var envelope: VolumeEnvelope { track.volumeEnvelope }

    /// Puntos a dibujar (con el que se está arrastrando en su lugar nuevo).
    private var points: [AutomationPoint] {
        guard let dragging else { return envelope.points }
        return envelope.points.map { $0.id == dragging.id ? AutomationPoint(id: $0.id, time: dragging.time, value: dragging.value) : $0 }
            .sorted { $0.time < $1.time }
    }

    private func y(for db: Double) -> CGFloat {
        let h = trackHeight - Self.inset * 2
        return Self.inset + CGFloat(1 - VolumeScale.position(for: db)) * h
    }

    private func db(at y: CGFloat) -> Double {
        let h = trackHeight - Self.inset * 2
        let position = 1 - Double((y - Self.inset) / max(1, h))
        return (VolumeScale.db(for: position) * 10).rounded() / 10
    }

    private var lineColor: Color { envelope.isActive ? HW.goldHi : HW.dim }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Fondo: oscurece un poco los clips para que la línea se lea; clic agrega un punto.
            Color.black.opacity(0.28)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .local) { location in
                    let time = session.snap(Double(location.x) / pps)
                    let value = db(at: location.y)
                    session.updateEnvelope(track.id) { $0.addPoint(time: time, value: value) }
                }
                .contextMenu { EnvelopeMenuItems(session: session, track: track) }

            line
                .allowsHitTesting(false)

            ForEach(points.filter { $0.time >= visibleStart - 1 && $0.time <= visibleEnd + 1 }) { point in
                handle(point)
            }

            Text(envelope.isActive ? tr("Volumen") : tr("Volumen (desactivada)"))
                .font(.system(size: 9, weight: .heavy))
                .foregroundStyle(lineColor.opacity(0.9))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Capsule().fill(Color.black.opacity(0.55)))
                .offset(x: CGFloat(visibleStart * pps) + 6, y: trackHeight - 17)
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .coordinateSpace(.named(space))
    }

    /// La línea (y el área debajo) solo en el tramo visible.
    private var line: some View {
        let x0 = CGFloat(visibleStart * pps)
        let width = CGFloat(max(1, (visibleEnd - visibleStart) * pps))
        let pts = points
        return Canvas { ctx, size in
            var path = Path()
            if pts.isEmpty {
                // Sin puntos: la pista suena con su fader (línea en 0 dB, punteada).
                let yy = y(for: 0)
                path.move(to: CGPoint(x: 0, y: yy))
                path.addLine(to: CGPoint(x: size.width, y: yy))
                ctx.stroke(path, with: .color(lineColor.opacity(0.6)), style: StrokeStyle(lineWidth: 1.2, dash: [5, 4]))
                return
            }
            let local = pts.map { CGPoint(x: CGFloat($0.time * pps) - x0, y: y(for: $0.value)) }
            path.move(to: CGPoint(x: min(0, local[0].x), y: local[0].y))
            for p in local { path.addLine(to: p) }
            path.addLine(to: CGPoint(x: max(size.width, local[local.count - 1].x), y: local[local.count - 1].y))
            var fill = path
            fill.addLine(to: CGPoint(x: max(size.width, local[local.count - 1].x), y: size.height))
            fill.addLine(to: CGPoint(x: min(0, local[0].x), y: size.height))
            fill.closeSubpath()
            ctx.fill(fill, with: .color(lineColor.opacity(0.10)))
            ctx.stroke(path, with: .color(lineColor), lineWidth: 1.6)
        }
        .frame(width: width, height: trackHeight)
        .offset(x: x0)
    }

    private func handle(_ point: AutomationPoint) -> some View {
        let isDragging = dragging?.id == point.id
        return Circle()
            .fill(isDragging ? Color.white : lineColor)
            .overlay(Circle().strokeBorder(Color.black.opacity(0.7), lineWidth: 1))
            .frame(width: 10, height: 10)
            .padding(5)                                    // área de clic más grande que el punto
            .contentShape(Circle())
            .overlay(alignment: .top) {
                if isDragging {
                    Text(formatDB(point.value) + " dB")
                        .font(Theme.mono(9))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .background(RoundedRectangle(cornerRadius: 3).fill(Color.black.opacity(0.75)))
                        .fixedSize()
                        .offset(y: point.value > 0 ? 18 : -16)
                }
            }
            .position(x: CGFloat(point.time * pps), y: y(for: point.value))
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(space))
                    .onChanged { g in
                        guard abs(g.translation.width) > 1 || abs(g.translation.height) > 1 || dragging != nil else { return }
                        dragging = (point.id, session.snap(Double(g.location.x) / pps), db(at: g.location.y))
                    }
                    .onEnded { _ in
                        if let dragging {
                            session.updateEnvelope(track.id) { $0.movePoint(dragging.id, time: dragging.time, value: dragging.value) }
                        } else if optionHeld() {
                            session.updateEnvelope(track.id) { $0.removePoint(point.id) }
                        }
                        dragging = nil
                    }
            )
            .contextMenu {
                Button { session.updateEnvelope(track.id) { $0.movePoint(point.id, time: point.time, value: 0) } } label: {
                    Label("Poner en 0 dB", systemImage: "equal")
                }
                Button(role: .destructive) { session.updateEnvelope(track.id) { $0.removePoint(point.id) } } label: {
                    Label("Eliminar punto", systemImage: "trash")
                }
            }
            .help("\(formatDB(point.value)) dB · arrastra para mover · ⌥ + clic para borrar")
    }

    private func optionHeld() -> Bool {
        #if os(macOS)
        NSEvent.modifierFlags.contains(.option)
        #else
        false
        #endif
    }
}

/// Opciones de la automatización de volumen (botón "A" de la cabecera, clic derecho en la línea).
struct EnvelopeMenuItems: View {
    let session: Session
    let track: Track

    var body: some View {
        Button { session.toggleEnvelopeVisible(track.id) } label: {
            Label(track.volumeEnvelope.isVisible ? tr("Ocultar línea de volumen") : tr("Mostrar línea de volumen"),
                  systemImage: track.volumeEnvelope.isVisible ? "eye.slash" : "eye")
        }
        Button { session.updateEnvelope(track.id) { $0.isActive.toggle() } } label: {
            Label(track.volumeEnvelope.isActive ? tr("Desactivar automatización (sin borrar)") : tr("Activar automatización"),
                  systemImage: track.volumeEnvelope.isActive ? "pause.circle" : "play.circle")
        }
        .disabled(track.volumeEnvelope.points.isEmpty)
        Button(role: .destructive) { session.updateEnvelope(track.id) { $0.points.removeAll() } } label: {
            Label("Borrar todos los puntos", systemImage: "trash")
        }
        .disabled(track.volumeEnvelope.points.isEmpty)
    }
}
