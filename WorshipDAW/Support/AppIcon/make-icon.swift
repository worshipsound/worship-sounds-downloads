import AppKit
import CoreGraphics

// Dibuja el ícono de Worship DAW (metal oscuro y dorado, como los plugins Worship Sounds).
//
//   swift make-icon.swift <carpeta de salida>
//
// Genera A-sol, B-faders y C-perilla (el elegido: perilla con la W) para Mac (placa con la grilla de Apple:
// 824 de 1024, esquinas de 185, sombra) y C-perilla-ios (cuadrado completo, iOS redondea las esquinas solo).
let size: CGFloat = 1024
var plate = CGRect(x: 100, y: 100, width: 824, height: 824)
var radius: CGFloat = 185
var fullBleed = false

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
let gold = rgb(0xD9B468), goldHi = rgb(0xF3D99F), goldLo = rgb(0x8D6A2C)

func render(_ name: String, _ draw: (CGContext) -> Void) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    if fullBleed {
        plate = CGRect(x: 0, y: 0, width: size, height: size)
        radius = 0
    }
    // Sombra de la placa
    ctx.saveGState()
    if fullBleed { ctx.setShadow(offset: .zero, blur: 0, color: nil) }
    ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 34, color: rgb(0x000000, 0.45))
    ctx.addPath(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setFillColor(rgb(0x1E2227)); ctx.fillPath()
    ctx.restoreGState()
    // Placa de metal oscuro (degradé vertical) recortada a la forma
    ctx.saveGState()
    ctx.addPath(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil)); ctx.clip()
    let metal = CGGradient(colorsSpace: cs, colors: [rgb(0x3A4048), rgb(0x23272D), rgb(0x15181C)] as CFArray, locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(metal, start: CGPoint(x: 0, y: plate.maxY), end: CGPoint(x: 0, y: plate.minY), options: [])
    // Cepillado sutil
    for i in stride(from: plate.minY, to: plate.maxY, by: 3) {
        ctx.setFillColor(rgb(0xFFFFFF, CGFloat((Int(i) * 7919) % 11) / 1100)); ctx.fill(CGRect(x: plate.minX, y: i, width: plate.width, height: 1))
    }
    if fullBleed {
        // El dibujo se pensó para la placa de 824: agrandarlo para el cuadrado completo de iOS.
        ctx.translateBy(x: size / 2, y: size / 2)
        ctx.scaleBy(x: size / 824, y: size / 824)
        ctx.translateBy(x: -size / 2, y: -size / 2)
    }
    draw(ctx)
    ctx.restoreGState()
    if fullBleed {
        let img = ctx.makeImage()!
        try! NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])!
            .write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/\(name).png"))
        return
    }
    // Bisel: brillo arriba, borde oscuro
    ctx.addPath(CGPath(roundedRect: plate.insetBy(dx: 3, dy: 3), cornerWidth: radius - 3, cornerHeight: radius - 3, transform: nil))
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.10)); ctx.setLineWidth(6); ctx.strokePath()
    ctx.addPath(CGPath(roundedRect: plate, cornerWidth: radius, cornerHeight: radius, transform: nil))
    ctx.setStrokeColor(rgb(0x000000, 0.6)); ctx.setLineWidth(3); ctx.strokePath()
    let img = ctx.makeImage()!
    let rep = NSBitmapImageRep(cgImage: img)
    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1] + "/\(name).png"))
}

func goldGradient(_ ctx: CGContext, in rect: CGRect) {
    let g = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [goldHi, gold, goldLo] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(g, start: CGPoint(x: rect.midX, y: rect.maxY), end: CGPoint(x: rect.midX, y: rect.minY), options: [])
}

// A) Sol naciente sobre una onda (como el logo del Worship Vocal Rack)
func drawSun(_ ctx: CGContext) {
    let c = CGPoint(x: 512, y: 470)
    // rayos
    for k in 0..<9 {
        let a = CGFloat.pi * (0.12 + 0.76 * CGFloat(k) / 8)
        let p0 = CGPoint(x: c.x + cos(a) * 205, y: c.y + sin(a) * 205), p1 = CGPoint(x: c.x + cos(a) * 300, y: c.y + sin(a) * 300)
        ctx.move(to: p0); ctx.addLine(to: p1)
    }
    ctx.setLineWidth(30); ctx.setLineCap(.round); ctx.setStrokeColor(gold); ctx.strokePath()
    // medio sol
    ctx.saveGState()
    ctx.addArc(center: c, radius: 168, startAngle: 0, endAngle: .pi, clockwise: false); ctx.closePath(); ctx.clip()
    goldGradient(ctx, in: CGRect(x: c.x - 168, y: c.y, width: 336, height: 168))
    ctx.restoreGState()
    // onda de audio como horizonte
    let path = CGMutablePath()
    path.move(to: CGPoint(x: 210, y: 420))
    for x in stride(from: 210.0, through: 814.0, by: 4) {
        let t = (x - 210) / 604
        let env = sin(t * .pi)
        let y = 420 + 70 * env * sin(t * .pi * 9)
        path.addLine(to: CGPoint(x: x, y: y))
    }
    ctx.addPath(path); ctx.setStrokeColor(goldHi); ctx.setLineWidth(18); ctx.setLineJoin(.round); ctx.strokePath()
    // placa de "rack": dos tornillos
    for x in [190.0, 834.0] {
        ctx.setFillColor(rgb(0x0C0E10)); ctx.fillEllipse(in: CGRect(x: x - 16, y: 214, width: 32, height: 32))
        ctx.setFillColor(rgb(0x656C76)); ctx.fillEllipse(in: CGRect(x: x - 11, y: 219, width: 22, height: 22))
    }
}

render("A-sol", drawSun)

// B) Tres faders dorados en subida (un rack de mezcla)
render("B-faders") { ctx in
    let xs: [CGFloat] = [362, 512, 662], ys: [CGFloat] = [400, 520, 640]
    for (x, y) in zip(xs, ys) {
        // riel
        ctx.addPath(CGPath(roundedRect: CGRect(x: x - 12, y: 250, width: 24, height: 520), cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.setFillColor(rgb(0x0A0D11)); ctx.fillPath()
        // medidor verde bajo el fader
        ctx.setFillColor(rgb(0x6FE08A, 0.85)); ctx.fill(CGRect(x: x - 5, y: 262, width: 10, height: y - 300))
        // perilla dorada
        let cap = CGRect(x: x - 62, y: y - 34, width: 124, height: 68)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 14, color: rgb(0x000000, 0.6))
        ctx.addPath(CGPath(roundedRect: cap, cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.setFillColor(gold); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState(); ctx.addPath(CGPath(roundedRect: cap, cornerWidth: 14, cornerHeight: 14, transform: nil)); ctx.clip()
        goldGradient(ctx, in: cap); ctx.restoreGState()
        ctx.setFillColor(rgb(0x2A2F36)); ctx.fill(CGRect(x: cap.minX + 10, y: y - 3, width: cap.width - 20, height: 6))
    }
}

// C) Perilla con arco dorado y una W hecha de onda (el ícono de la app)
func drawKnob(_ ctx: CGContext) {
    let c = CGPoint(x: 512, y: 512)
    // arco de la perilla (de 7 a 5 en punto)
    ctx.addArc(center: c, radius: 300, startAngle: .pi * 1.25, endAngle: -.pi * 0.25, clockwise: true)
    ctx.setStrokeColor(rgb(0x0A0D11)); ctx.setLineWidth(46); ctx.setLineCap(.round); ctx.strokePath()
    ctx.addArc(center: c, radius: 300, startAngle: .pi * 1.25, endAngle: .pi * 0.15, clockwise: true)
    ctx.setStrokeColor(gold); ctx.setLineWidth(34); ctx.strokePath()
    // cuerpo de la perilla
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 30, color: rgb(0x000000, 0.65))
    ctx.setFillColor(rgb(0x2A2F36)); ctx.fillEllipse(in: CGRect(x: c.x - 230, y: c.y - 230, width: 460, height: 460))
    ctx.restoreGState()
    let knob = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: [rgb(0x4A515B), rgb(0x1E2227)] as CFArray, locations: [0, 1])!
    ctx.saveGState(); ctx.addEllipse(in: CGRect(x: c.x - 230, y: c.y - 230, width: 460, height: 460)); ctx.clip()
    ctx.drawLinearGradient(knob, start: CGPoint(x: c.x, y: c.y + 230), end: CGPoint(x: c.x, y: c.y - 230), options: []); ctx.restoreGState()
    // W de onda
    let w = CGMutablePath()
    let pts: [CGPoint] = [CGPoint(x: 372, y: 600), CGPoint(x: 432, y: 410), CGPoint(x: 512, y: 560), CGPoint(x: 592, y: 410), CGPoint(x: 652, y: 600)]
    w.addLines(between: pts)
    ctx.addPath(w); ctx.setStrokeColor(goldHi); ctx.setLineWidth(40); ctx.setLineJoin(.round); ctx.setLineCap(.round); ctx.strokePath()
    // LED
    ctx.setFillColor(rgb(0x6FE08A)); ctx.fillEllipse(in: CGRect(x: 498, y: 262, width: 28, height: 28))
}

render("C-perilla", drawKnob)
fullBleed = true
render("C-perilla-ios", drawKnob)
