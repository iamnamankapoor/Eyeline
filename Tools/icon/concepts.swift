import AppKit

let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
func c(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: a) }
func hex(_ v: UInt32, _ a: CGFloat = 1) -> CGColor { c(CGFloat((v >> 16) & 255) / 255, CGFloat((v >> 8) & 255) / 255, CGFloat(v & 255) / 255, a) }
func rr(_ r: CGRect, _ radius: CGFloat) -> CGPath { CGPath(roundedRect: r, cornerWidth: min(radius, r.width / 2, r.height / 2), cornerHeight: min(radius, r.width / 2, r.height / 2), transform: nil) }
func linear(_ ctx: CGContext, _ colors: [CGColor], from: CGPoint, to: CGPoint) {
    let g = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!
    ctx.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}
func radial(_ ctx: CGContext, _ colors: [CGColor], center: CGPoint, radius: CGFloat) {
    let g = CGGradient(colorsSpace: sRGB, colors: colors as CFArray, locations: nil)!
    ctx.drawRadialGradient(g, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [.drawsAfterEndLocation])
}
func fill(_ ctx: CGContext, _ path: CGPath, _ color: CGColor) { ctx.addPath(path); ctx.setFillColor(color); ctx.fillPath() }
func shadowed(_ ctx: CGContext, blur: CGFloat, dy: CGFloat, alpha: CGFloat, _ body: () -> Void) {
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: dy), blur: blur, color: c(0, 0, 0, alpha)); ctx.beginTransparencyLayer(auxiliaryInfo: nil); body(); ctx.endTransparencyLayer(); ctx.restoreGState()
}

// All concepts draw in a 1024 space, origin top-left, inside the plate (100...924).
let plate = CGRect(x: 100, y: 100, width: 824, height: 824)
let mid = CGPoint(x: 512, y: 512)

/// A camera lens: dark glass with rings and one highlight.
func lens(_ ctx: CGContext, at p: CGPoint, r: CGFloat) {
    shadowed(ctx, blur: r * 0.35, dy: -r * 0.12, alpha: 0.45) {
        ctx.setFillColor(hex(0x0B0B0D)); ctx.fillEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2))
    }
    ctx.saveGState(); ctx.addEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)); ctx.clip()
    linear(ctx, [hex(0x2A2A2E), hex(0x050506)], from: CGPoint(x: p.x, y: p.y - r), to: CGPoint(x: p.x, y: p.y + r))
    ctx.restoreGState()
    let r2 = r * 0.72
    ctx.saveGState(); ctx.addEllipse(in: CGRect(x: p.x - r2, y: p.y - r2, width: r2 * 2, height: r2 * 2)); ctx.clip()
    linear(ctx, [hex(0x020203), hex(0x1B1C22)], from: CGPoint(x: p.x, y: p.y - r2), to: CGPoint(x: p.x, y: p.y + r2))
    radial(ctx, [hex(0x3D4E8C, 0.85), hex(0x1A2040, 0.0)], center: CGPoint(x: p.x + r2 * 0.18, y: p.y + r2 * 0.22), radius: r2 * 0.9)
    ctx.restoreGState()
    let r3 = r * 0.30
    ctx.setFillColor(hex(0x000000)); ctx.fillEllipse(in: CGRect(x: p.x - r3, y: p.y - r3, width: r3 * 2, height: r3 * 2))
    let h = r * 0.15
    ctx.setFillColor(c(1, 1, 1, 0.85)); ctx.fillEllipse(in: CGRect(x: p.x - r * 0.36 - h / 2, y: p.y - r * 0.38 - h / 2, width: h, height: h))
}

let concepts: [(String, (CGContext) -> Void)] = [
    ("A  Notch", { ctx in
        linear(ctx, [hex(0xFFC043), hex(0xF36A12)], from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
        radial(ctx, [c(1, 1, 1, 0.28), c(1, 1, 1, 0)], center: CGPoint(x: 512, y: plate.minY + 120), radius: 520)
        // The notch: a black tab hanging from the top edge.
        let w: CGFloat = 330, h: CGFloat = 96, r: CGFloat = 40, e: CGFloat = 26
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 512 - w / 2 - e, y: plate.minY))
        p.addQuadCurve(to: CGPoint(x: 512 - w / 2, y: plate.minY + e), control: CGPoint(x: 512 - w / 2, y: plate.minY))
        p.addLine(to: CGPoint(x: 512 - w / 2, y: plate.minY + h - r))
        p.addQuadCurve(to: CGPoint(x: 512 - w / 2 + r, y: plate.minY + h), control: CGPoint(x: 512 - w / 2, y: plate.minY + h))
        p.addLine(to: CGPoint(x: 512 + w / 2 - r, y: plate.minY + h))
        p.addQuadCurve(to: CGPoint(x: 512 + w / 2, y: plate.minY + h - r), control: CGPoint(x: 512 + w / 2, y: plate.minY + h))
        p.addLine(to: CGPoint(x: 512 + w / 2, y: plate.minY + e))
        p.addQuadCurve(to: CGPoint(x: 512 + w / 2 + e, y: plate.minY), control: CGPoint(x: 512 + w / 2, y: plate.minY))
        p.closeSubpath()
        fill(ctx, p, hex(0x0A0908))
        // Three lines of script: the one being read is solid, the rest recede.
        let bars: [(CGFloat, CGFloat, CGFloat)] = [(330, 480, 1.0), (474, 560, 0.62), (618, 400, 0.34)]
        for (y, width, alpha) in bars {
            shadowed(ctx, blur: 22, dy: -10, alpha: 0.16 * alpha) {
                fill(ctx, rr(CGRect(x: 512 - width / 2, y: y, width: width, height: 92), 46), c(1, 0.985, 0.955, alpha))
            }
        }
    }),
    ("B  Lens and script", { ctx in
        linear(ctx, [hex(0x2B2622), hex(0x0E0C0B)], from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
        // The script: a warm sheet, lit from above.
        let sheet = CGRect(x: 250, y: 400, width: 524, height: 372)
        shadowed(ctx, blur: 50, dy: -24, alpha: 0.5) {
            ctx.saveGState(); ctx.addPath(rr(sheet, 84)); ctx.clip()
            linear(ctx, [hex(0xFFC850), hex(0xF2700F)], from: CGPoint(x: 0, y: sheet.minY), to: CGPoint(x: 0, y: sheet.maxY))
            ctx.restoreGState()
        }
        fill(ctx, rr(CGRect(x: 326, y: 560, width: 372, height: 44), 22), c(0.10, 0.06, 0.02, 0.9))
        fill(ctx, rr(CGRect(x: 326, y: 644, width: 250, height: 44), 22), c(0.10, 0.06, 0.02, 0.38))
        lens(ctx, at: CGPoint(x: 512, y: 372), r: 142)
    }),
    ("C  Eye, line", { ctx in
        linear(ctx, [hex(0xFFC043), hex(0xF36A12)], from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
        radial(ctx, [c(1, 1, 1, 0.25), c(1, 1, 1, 0)], center: CGPoint(x: 512, y: plate.minY + 140), radius: 540)
        // The eye: a white disc with a dark pupil, looking straight out.
        shadowed(ctx, blur: 36, dy: -16, alpha: 0.22) {
            ctx.setFillColor(c(1, 0.99, 0.965)); ctx.fillEllipse(in: CGRect(x: 512 - 168, y: 232, width: 336, height: 336))
        }
        ctx.setFillColor(hex(0x14100C)); ctx.fillEllipse(in: CGRect(x: 512 - 82, y: 318, width: 164, height: 164))
        ctx.setFillColor(c(1, 1, 1, 0.9)); ctx.fillEllipse(in: CGRect(x: 512 - 52, y: 344, width: 44, height: 44))
        // The line.
        shadowed(ctx, blur: 30, dy: -14, alpha: 0.2) {
            fill(ctx, rr(CGRect(x: 512 - 290, y: 660, width: 580, height: 96), 48), c(1, 0.99, 0.965))
        }
    }),
    ("D  Eclipse", { ctx in
        linear(ctx, [hex(0x241A14), hex(0x070606)], from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
        // Light behind a lens: a crisp ring, brightest at the bottom, where the words are.
        let p = CGPoint(x: 512, y: 500), r: CGFloat = 236
        radial(ctx, [hex(0xFF7A14, 0.55), hex(0xFF7A14, 0)], center: CGPoint(x: p.x, y: p.y + 70), radius: 430)
        ctx.saveGState(); ctx.addEllipse(in: CGRect(x: p.x - r - 30, y: p.y - r - 14, width: (r + 30) * 2, height: (r + 30) * 2)); ctx.clip()
        linear(ctx, [hex(0xFF9A2E, 0.15), hex(0xFFB03A), hex(0xFFE9B8)], from: CGPoint(x: 0, y: p.y - r), to: CGPoint(x: 0, y: p.y + r + 40))
        ctx.restoreGState()
        lens(ctx, at: p, r: r)
    }),
    ("E  Reading line", { ctx in
        linear(ctx, [hex(0x2B2622), hex(0x0E0C0B)], from: CGPoint(x: 0, y: plate.minY), to: CGPoint(x: 0, y: plate.maxY))
        // Three lines; the middle one is the one being read, and it carries all the colour.
        fill(ctx, rr(CGRect(x: 250, y: 300, width: 400, height: 92), 46), c(1, 0.98, 0.94, 0.22))
        shadowed(ctx, blur: 70, dy: 0, alpha: 0) { }
        radial(ctx, [hex(0xFF8A1E, 0.5), hex(0xFF8A1E, 0)], center: CGPoint(x: 512, y: 512), radius: 380)
        ctx.saveGState(); ctx.addPath(rr(CGRect(x: 250, y: 466, width: 524, height: 92), 46)); ctx.clip()
        linear(ctx, [hex(0xFFD36A), hex(0xF77C14)], from: CGPoint(x: 250, y: 0), to: CGPoint(x: 774, y: 0))
        ctx.restoreGState()
        fill(ctx, rr(CGRect(x: 250, y: 632, width: 320, height: 92), 46), c(1, 0.98, 0.94, 0.5))
    }),
]

func render(_ draw: (CGContext) -> Void, size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let s = CGFloat(size) / 1024
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: s, y: -s)
    let path = rr(plate, 186)
    ctx.saveGState(); ctx.setShadow(offset: CGSize(width: 0, height: -10 * s), blur: 24 * s, color: c(0, 0, 0, 0.3)); fill(ctx, path, c(0.1, 0.1, 0.1)); ctx.restoreGState()
    ctx.saveGState(); ctx.addPath(path); ctx.clip(); draw(ctx); ctx.restoreGState()
    ctx.addPath(rr(plate.insetBy(dx: 1.5, dy: 1.5), 184.5)); ctx.setStrokeColor(c(1, 1, 1, 0.14)); ctx.setLineWidth(3); ctx.strokePath()
    return ctx.makeImage()!
}

// Contact sheet: each concept large, then at Dock and list sizes, on a light and a dark strip.
let big = 360, cols = concepts.count
let W = cols * (big + 30) + 30, H = 620
let sheet = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
sheet.setFillColor(hex(0xE9E6E1)); sheet.fill(CGRect(x: 0, y: 150, width: W, height: H - 150))
sheet.setFillColor(hex(0x1D1C1F)); sheet.fill(CGRect(x: 0, y: 0, width: W, height: 150))
for (i, concept) in concepts.enumerated() {
    let x = 30 + i * (big + 30)
    sheet.draw(render(concept.1, size: big * 2), in: CGRect(x: x, y: H - big - 60, width: big, height: big))
    sheet.draw(render(concept.1, size: 128), in: CGRect(x: x + 40, y: 170, width: 64, height: 64))
    sheet.draw(render(concept.1, size: 64), in: CGRect(x: x + 130, y: 186, width: 32, height: 32))
    sheet.draw(render(concept.1, size: 32), in: CGRect(x: x + 190, y: 194, width: 16, height: 16))
    sheet.draw(render(concept.1, size: 128), in: CGRect(x: x + 40, y: 44, width: 64, height: 64))
    sheet.draw(render(concept.1, size: 64), in: CGRect(x: x + 130, y: 60, width: 32, height: 32))
    let text = NSAttributedString(string: concept.0, attributes: [.font: NSFont.systemFont(ofSize: 17, weight: .semibold), .foregroundColor: NSColor(white: 0.15, alpha: 1)])
    let line = CTLineCreateWithAttributedString(text)
    sheet.textPosition = CGPoint(x: CGFloat(x + 8), y: CGFloat(H - 40)); CTLineDraw(line, sheet)
    try NSBitmapImageRep(cgImage: render(concept.1, size: 1024)).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "concept-\(["A","B","C","D","E"][i]).png"))
}
try NSBitmapImageRep(cgImage: sheet.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "sheet.png"))
print("ok")
