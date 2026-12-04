import AppKit

/// Zeichnen auf den Verlaufshintergrund (wie die bisherigen README-Bilder). Oben-links-Koordinaten in Punkten,
/// Ausgabe in `scale`. Schatten selbst gezeichnet (Layer-Schatten fehlen offscreen).
@MainActor
enum Paint {
    static let scale: CGFloat = 2
    static let cornerRadius: CGFloat = 24

    static func rgb(_ hex: Int, _ a: CGFloat = 1) -> CGColor {
        CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: a)
    }

    /// Ruhiger diagonaler Verlauf mit zwei weichen Lichtern, pro Pixel gerechnet (kein Dithering).
    private static var gradients: [String: CGImage] = [:]
    static func gradient(_ size: CGSize, dark: Bool) -> CGImage {
        let id = "\(size.width)x\(size.height)\(dark)"
        if let g = gradients[id] { return g }
        let w = Int(size.width * scale), h = Int(size.height * scale)
        func comps(_ hex: Int) -> (Double, Double, Double) {
            (Double((hex >> 16) & 255), Double((hex >> 8) & 255), Double(hex & 255))
        }
        let c0 = comps(dark ? 0x161B2E : 0xE4ECFB), c1 = comps(dark ? 0x241A35 : 0xF5E8F1)
        let glows: [(Double, Double, Double, (Double, Double, Double), Double)] = dark
            ? [(0.12, 0.05, 0.75, comps(0x3A6BE0), 0.38), (0.92, 0.98, 0.70, comps(0x9A45B8), 0.32)]
            : [(0.10, 0.02, 0.75, comps(0x8DB4FF), 0.45), (0.94, 1.00, 0.70, comps(0xFFB8D6), 0.50)]
        let W = Double(w), H = Double(h), M = max(W, H), diag = W * W + H * H
        var buf = [UInt8](repeating: 255, count: w * h * 4)
        for y in 0..<h {
            let yd = Double(y)
            for x in 0..<w {
                let xd = Double(x)
                let t = (xd * W + yd * H) / diag
                var r = c0.0 + (c1.0 - c0.0) * t, g = c0.1 + (c1.1 - c0.1) * t, b = c0.2 + (c1.2 - c0.2) * t
                for (gx, gy, k, c, alpha) in glows {
                    let dx = xd - gx * W, dy = yd - gy * H
                    let d = (dx * dx + dy * dy).squareRoot() / (M * k)
                    guard d < 1 else { continue }
                    let a = alpha * (1 - d)
                    r += (c.0 - r) * a; g += (c.1 - g) * a; b += (c.2 - b) * a
                }
                let i = (y * w + x) * 4
                buf[i] = UInt8(r.rounded()); buf[i + 1] = UInt8(g.rounded()); buf[i + 2] = UInt8(b.rounded())
            }
        }
        let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                          provider: CGDataProvider(data: Data(buf) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        gradients[id] = img
        return img
    }

    /// Leinwand mit Verlauf; `body` zeichnet in Punkten, Ursprung oben links.
    static func canvas(_ size: CGSize, dark: Bool, _ body: (CGContext) -> Void) -> CGImage {
        let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                            bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(gradient(size, dark: dark), in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        body(ctx)
        return ctx.makeImage()!
    }

    /// Bild in Oben-links-Koordinaten zeichnen.
    static func draw(_ ctx: CGContext, _ img: CGImage, _ rect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// Weicher Schatten nur außerhalb der abgerundeten Form.
    static func shadow(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, color: CGColor, blur: CGFloat, offset: CGFloat) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.saveGState()
        ctx.addRect(rect.insetBy(dx: -600, dy: -600))
        ctx.addPath(path)
        ctx.clip(using: .evenOdd)
        // Schattenversatz wirkt im Gerätebereich: y nach unten = negativ (Kontext ist geflippt, Gerät nicht)
        ctx.setShadow(offset: CGSize(width: 0, height: -offset * scale), blur: blur * scale, color: color)
        ctx.addPath(path)
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fillPath()
        ctx.restoreGState()
    }

    static func border(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat, color: CGColor, width: CGFloat = 1) {
        ctx.addPath(CGPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), cornerWidth: radius - width / 2,
                           cornerHeight: radius - width / 2, transform: nil))
        ctx.setStrokeColor(color)
        ctx.setLineWidth(width)
        ctx.strokePath()
    }

    /// View offscreen in `scale` aufnehmen.
    static func snapshot(_ v: NSView) -> CGImage {
        v.layoutSubtreeIfNeeded()
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(v.bounds.width * scale), pixelsHigh: Int(v.bounds.height * scale),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .calibratedRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = v.bounds.size
        v.cacheDisplay(in: v.bounds, to: rep)
        return rep.cgImage!
    }

    /// Fensterampel (Schließen, Minimieren, Zoomen).
    static func trafficLights(_ ctx: CGContext, origin: CGPoint, active: [Bool], dark: Bool) {
        let fills: [(Int, Int)] = [(0xFF5F57, 0xE2463F), (0xFEBC2E, 0xE1A116), (0x28C840, 0x17A92B)]
        let d: CGFloat = 12
        for i in 0..<3 {
            let r = CGRect(x: origin.x + CGFloat(i) * 20, y: origin.y - d / 2, width: d, height: d)
            if active[i] {
                ctx.setFillColor(rgb(fills[i].0))
                ctx.setStrokeColor(rgb(fills[i].1, 0.6))
            } else {
                ctx.setFillColor(dark ? rgb(0x4A4A4C) : rgb(0xD9D9D9))
                ctx.setStrokeColor(dark ? rgb(0x5A5A5C, 0.8) : rgb(0xC4C4C4, 0.8))
            }
            ctx.fillEllipse(in: r)
            ctx.setLineWidth(0.5)
            ctx.strokeEllipse(in: r.insetBy(dx: 0.25, dy: 0.25))
        }
    }

    /// Fenster (Inhalt, Schatten, Ampel, Rand) bei `rect`.
    static func window(_ ctx: CGContext, _ img: CGImage, _ rect: CGRect, dark: Bool, buttons: [Bool], alpha: CGFloat = 1) {
        let radius: CGFloat = 16
        ctx.saveGState()
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        shadow(ctx, rect, radius: radius, color: CGColor(gray: 0, alpha: dark ? 0.55 : 0.28), blur: 40, offset: 14)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        draw(ctx, img, rect)
        ctx.restoreGState()
        trafficLights(ctx, origin: CGPoint(x: rect.minX + 20, y: rect.minY + 20), active: buttons, dark: dark)
        border(ctx, rect, radius: radius, color: dark ? CGColor(gray: 1, alpha: 0.14) : CGColor(gray: 0, alpha: 0.12))
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Mauszeiger des Systems (Pfeil) an `point` (Spitze).
    static func pointer(_ ctx: CGContext, _ point: CGPoint, pressed: Bool = false) {
        let cursor = NSCursor.arrow
        let img = cursor.image
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: [.ctm: AffineTransform(scale: scale)]) else { return }
        let k: CGFloat = pressed ? 0.9 : 1
        let size = CGSize(width: img.size.width * k, height: img.size.height * k)
        let hot = CGPoint(x: cursor.hotSpot.x * k, y: cursor.hotSpot.y * k)
        draw(ctx, cg, CGRect(x: point.x - hot.x, y: point.y - hot.y, width: size.width, height: size.height))
    }
}
