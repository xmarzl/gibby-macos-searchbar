// Erzeugt das gibby-Logo prozedural: Low-Poly-Lupe mit transparentem Hintergrund.
// Ausgabe: Resources/Logo.png (1024 px) und Resources/AppIcon.icns (über iconutil).
// Aufruf: swift scripts/make-icon.swift [iconset-ordner]
// Ohne Argument landet das .iconset in einem temporären Ordner und wird danach gelöscht.
// Deterministisch: fester Seed, gleiche Eingaben ergeben gleiche Bilder.
import CoreGraphics
import Foundation
import ImageIO

// MARK: - Zufall (SplitMix64, fester Seed)

struct RNG {
    var state: UInt64
    mutating func next() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(1 << 53)
    }
    mutating func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * next() }
    mutating func pick<T>(_ items: [T]) -> T { items[min(items.count - 1, Int(next() * Double(items.count)))] }
}

// MARK: - Geometrie

struct V3 {
    var x, y, z: Double
    static func - (a: V3, b: V3) -> V3 { V3(x: a.x - b.x, y: a.y - b.y, z: a.z - b.z) }
    func cross(_ b: V3) -> V3 { V3(x: y * b.z - z * b.y, y: z * b.x - x * b.z, z: x * b.y - y * b.x) }
    func dot(_ b: V3) -> Double { x * b.x + y * b.y + z * b.z }
    var unit: V3 { let l = max(1e-9, (x * x + y * y + z * z).squareRoot()); return V3(x: x / l, y: y / l, z: z / l) }
}

struct Tri { var a, b, c: V3; var color: (Double, Double, Double) }

func hex(_ s: String) -> (Double, Double, Double) {
    let v = UInt32(s, radix: 16)!
    return (Double((v >> 16) & 255) / 255, Double((v >> 8) & 255) / 255, Double(v & 255) / 255)
}

// Licht von oben links vorne (Bildkoordinaten: y nach unten, z zum Betrachter).
let light = V3(x: -0.55, y: -0.65, z: 0.55).unit

func brightness(_ a: V3, _ b: V3, _ c: V3) -> Double {
    var n = (b - a).cross(c - a).unit
    if n.z < 0 { n = V3(x: -n.x, y: -n.y, z: -n.z) }
    return 0.1 + 0.9 * max(0, n.dot(light))
}

// Palette nach Helligkeit gestaffelt: Schattenseite fast schwarzes Dunkelgrün, Lichtseite Pfirsich/Sand.
let tiers: [(Double, [String])] = [
    (0.20, ["1B2520", "222D26", "1F2A2A"]),
    (0.34, ["2E3B29", "3A4A2C", "23463F"]),
    (0.48, ["55652F", "4C6A3E", "2C7E70"]),
    (0.60, ["E5622A", "D8573F", "3E9C89", "77873C"]),
    (0.73, ["F47A2B", "EF7F5C", "E8A23A", "58B39A"]),
    (0.86, ["F59B63", "F1BF57", "F68B45", "F2A57E"]),
    (2.00, ["F8D2AF", "F5DD9F", "FAC497"]),
]

func ringColor(_ b: Double, _ rng: inout RNG) -> String {
    let v = b + rng.range(-0.05, 0.05)
    for (limit, list) in tiers where v < limit { return rng.pick(list) }
    return tiers.last!.1[0]
}

// Glas: helle warme Töne, nach Helligkeit sortiert, dazu Teal/Mint-Akzente.
let glassWarm = ["E2A43E", "EE9F72", "E9B65A", "F2B489", "F0C878", "F6C6A0", "F4D598", "F9DCC0"]
let glassTeal = ["8DC6AC", "64B6A0", "45A08E", "A3D1B9"]

// Dreieckstreifen zwischen zwei geschlossenen Ringen (Punkte mit Winkel, aufsteigend).
// Winkel werden relativ zu a[0] normiert; der letzte Schritt schließt den Kreis.
func stitch(_ a: [(Double, V3)], _ b: [(Double, V3)]) -> [(V3, V3, V3)] {
    let twoPi = 2 * Double.pi
    let base = a[0].0
    func norm(_ x: Double) -> Double { var v = (x - base).truncatingRemainder(dividingBy: twoPi); if v < 0 { v += twoPi }; return v }
    let aa = a.map { (norm($0.0), $0.1) }
    let bs = b.map { (norm($0.0), $0.1) }.sorted { $0.0 < $1.0 }
    let pa = aa + [(twoPi, aa[0].1)]
    let pb = bs + [(bs[0].0 + twoPi, bs[0].1)]
    var out: [(V3, V3, V3)] = []
    var i = 0, j = 0
    while i < aa.count || j < bs.count {
        if j >= bs.count || (i < aa.count && pa[i + 1].0 <= pb[j + 1].0) {
            out.append((pa[i].1, pa[i + 1].1, pb[j].1)); i += 1
        } else {
            out.append((pa[i].1, pb[j + 1].1, pb[j].1)); j += 1
        }
    }
    return out
}

/// Baut alle Dreiecke im 1024er-Raum (y nach unten). `simple` = reduzierte Facetten für ≤ 32 px.
func buildMesh(simple: Bool) -> (handle: [Tri], body: [Tri]) {
    var rng = RNG(state: 0x61B_B7)
    let cx = 612.0, cy = 404.0
    let R = simple ? 330.0 : 318.0
    let w = simple ? 104.0 : 72.0           // Ringbreite
    let Ri = R - w
    let h = w * 0.6
    let n = simple ? 11 : 22                // Segmente des Rings

    // Färbt Dreiecke so, dass Nachbarn mit gemeinsamer Kante nicht dieselbe Farbe bekommen.
    var edgeColors: [String: [String]] = [:]
    func key(_ p: V3, _ q: V3) -> String {
        let a = "\(Int(p.x.rounded())),\(Int(p.y.rounded()))", b = "\(Int(q.x.rounded())),\(Int(q.y.rounded()))"
        return a < b ? a + "|" + b : b + "|" + a
    }
    func paint(_ t: (V3, V3, V3), _ pick: () -> String) -> Tri {
        let keys = [key(t.0, t.1), key(t.1, t.2), key(t.2, t.0)]
        let taken = Set(keys.flatMap { edgeColors[$0] ?? [] })
        var c = pick()
        for _ in 0..<6 where taken.contains(c) { c = pick() }
        for k in keys { edgeColors[k, default: []].append(c) }
        return Tri(a: t.0, b: t.1, c: t.2, color: hex(c))
    }

    func ringRow(radius: Double, z: Double, offset: Double, jitter: Double) -> [(Double, V3)] {
        (0..<n).map { i in
            let ang = (Double(i) + offset + rng.range(-0.18, 0.18)) / Double(n) * 2 * .pi
            let r = radius + rng.range(-jitter, jitter)
            return (ang, V3(x: cx + r * cos(ang), y: cy + r * sin(ang), z: z))
        }
    }
    // Ringprofil von außen nach innen: Außenkante, Fase, Krone, Innenkante am Glas.
    let rows = [
        ringRow(radius: R, z: 0, offset: 0, jitter: 6),
        ringRow(radius: R - 0.34 * w, z: h, offset: 0.5, jitter: 4),
        ringRow(radius: R - 0.68 * w, z: h * 0.88, offset: 0, jitter: 4),
        ringRow(radius: Ri, z: h * 0.05, offset: 0.5, jitter: 3),
    ]
    var body: [Tri] = []
    for k in 0..<(rows.count - 1) {
        for t in stitch(rows[k], rows[k + 1]) {
            // Klein: Ring dunkler, damit er sich vom hellen Glas abhebt.
            body.append(paint(t) { ringColor(brightness(t.0, t.1, t.2) - (simple ? 0.15 : 0), &rng) })
        }
    }

    // Glas: gewölbte Triangulation, Außenrand teilt sich die Punkte mit der Ring-Innenkante.
    let hg = Ri * 0.55
    func dome(_ ang: Double, _ r: Double) -> (Double, V3) {
        let q = r / Ri
        return (ang, V3(x: cx + r * cos(ang), y: cy + r * sin(ang), z: hg * (1 - q * q) + rng.range(-10, 10)))
    }
    var glassRows: [[(Double, V3)]] = [rows.last!.map { ($0.0, V3(x: $0.1.x, y: $0.1.y, z: 0)) }]
    let inner: [(Double, Int)] = simple ? [(0.5, 5)] : [(0.62, 11)]
    for (idx, (f, count)) in inner.enumerated() {
        glassRows.append((0..<count).map { i in
            dome((Double(i) + (idx % 2 == 0 ? 0.3 : 0.8) + rng.range(-0.2, 0.2)) / Double(count) * 2 * .pi,
                 Ri * f + rng.range(-12, 12))
        })
    }
    var glass: [(V3, V3, V3)] = []
    for k in 0..<(glassRows.count - 1) { glass += stitch(glassRows[k], glassRows[k + 1]) }
    let center = V3(x: cx - 18, y: cy - 22, z: hg)
    let last = glassRows.last!
    for i in 0..<last.count { glass.append((last[i].1, last[(i + 1) % last.count].1, center)) }

    var glassTris: [Tri] = []
    for (a, b, c) in glass {
        let mx = (a.x + b.x + c.x) / 3 - cx, my = (a.y + b.y + c.y) / 3 - cy
        let rr = (mx * mx + my * my).squareRoot() / Ri
        let tealChance = simple ? 0 : (rr > 0.6 ? 0.2 : 0.04)
        let t = min(1, max(0, (brightness(a, b, c) - 0.3) / 0.6))
        glassTris.append(paint((a, b, c)) {
            if rng.next() < tealChance { return rng.pick(glassTeal) }
            let idx = simple ? 4 + Int(rng.range(0, 3.99)) : Int(t * Double(glassWarm.count)) + Int(rng.range(-2.5, 2.5))
            return glassWarm[min(glassWarm.count - 1, max(0, idx))]
        })
    }
    body = glassTris + body

    // Griff: facettiertes Prisma schräg nach links unten, mit Kragen und Hals.
    let d = (x: -0.7071, y: 0.7071)         // Achse
    let nv = (x: 0.7071, y: 0.7071)         // Querrichtung (nach rechts unten = Schattenseite)
    let hs = simple ? 1.45 : 1.0
    let stations: [(Double, Double)] = [
        (R - 40, 34), (R + 12, 34), (R + 26, 48), (R + 68, 48), (R + 84, 34),
        (R + 104, 34), (R + 126, 56), (R + 260, 58), (R + 384, 62), (R + 400, 50),
    ].map { ($0.0, $0.1 * hs) }
    let sides = simple ? 4 : 6
    var grid: [[V3]] = []
    for (dist, r) in stations {
        var row: [V3] = []
        for k in 0...sides {
            var phi = Double(k) / Double(sides) * .pi
            if k > 0 && k < sides { phi += rng.range(-0.08, 0.08) }
            let off = r * cos(phi), along = dist + ((k > 0 && k < sides) ? rng.range(-3, 3) : 0)
            row.append(V3(x: cx + d.x * along + nv.x * off, y: cy + d.y * along + nv.y * off, z: r * sin(phi)))
        }
        grid.append(row)
    }
    var handle: [Tri] = []
    for j in 0..<(grid.count - 1) {
        for k in 0..<sides {
            let p00 = grid[j][k], p01 = grid[j][k + 1], p10 = grid[j + 1][k], p11 = grid[j + 1][k + 1]
            let pairs = (j + k) % 2 == 0 ? [(p00, p01, p11), (p00, p11, p10)] : [(p00, p01, p10), (p01, p11, p10)]
            for t in pairs {
                handle.append(paint(t) { ringColor(brightness(t.0, t.1, t.2) - 0.08, &rng) })
            }
        }
    }
    return (handle, body)
}

// MARK: - Rendern

func makeContext(_ px: Int) -> CGContext {
    CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0,
              space: CGColorSpace(name: CGColorSpace.sRGB)!,
              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
}

/// Zeichnet ohne Antialiasing in vierfacher Größe (Kanten überlappen per Kontur in Füllfarbe),
/// danach schrittweise Halbierung mit hoher Interpolation: keine Haarlinien zwischen Dreiecken.
func render(size: Int) -> CGImage {
    let simple = size <= 32
    let mesh = buildMesh(simple: simple)
    let big = size * (size >= 512 ? 4 : 8)
    let ctx = makeContext(big)
    ctx.setShouldAntialias(false)
    ctx.translateBy(x: 0, y: CGFloat(big))
    let s = CGFloat(big) / 1024
    ctx.scaleBy(x: s, y: -s)
    ctx.setLineJoin(.round)

    func path(_ t: Tri) -> CGPath {
        let p = CGMutablePath()
        p.move(to: CGPoint(x: t.a.x, y: t.a.y))
        p.addLine(to: CGPoint(x: t.b.x, y: t.b.y))
        p.addLine(to: CGPoint(x: t.c.x, y: t.c.y))
        p.closeSubpath()
        return p
    }
    let all = mesh.handle + mesh.body
    if simple {
        // Kräftige dunkle Kontur um die ganze Lupe, damit sie bei 16/32 px erkennbar bleibt.
        let outline = 1024.0 / Double(size) * 1.6
        ctx.setFillColor(CGColor(srgbRed: 0.09, green: 0.13, blue: 0.11, alpha: 1))
        ctx.setStrokeColor(CGColor(srgbRed: 0.09, green: 0.13, blue: 0.11, alpha: 1))
        ctx.setLineWidth(outline)
        for t in all { ctx.addPath(path(t)); ctx.drawPath(using: .fillStroke) }
    }
    for t in all {
        let c = CGColor(srgbRed: t.color.0, green: t.color.1, blue: t.color.2, alpha: 1)
        ctx.setFillColor(c)
        ctx.setStrokeColor(c)
        ctx.setLineWidth(1024.0 / CGFloat(big) * 1.5)
        ctx.addPath(path(t))
        ctx.drawPath(using: .fillStroke)
    }
    var img = ctx.makeImage()!
    var cur = big
    while cur > size {
        cur /= 2
        let c = makeContext(cur)
        c.interpolationQuality = .high
        c.draw(img, in: CGRect(x: 0, y: 0, width: cur, height: cur))
        img = c.makeImage()!
    }
    return img
}

func writePNG(_ img: CGImage, _ url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, img, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("PNG schreiben fehlgeschlagen: \(url.path)") }
}

// MARK: - Ausgabe

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let resources = root.appendingPathComponent("Resources")
let fm = FileManager.default
let keep = CommandLine.arguments.count > 1
let iconset = keep
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : fm.temporaryDirectory.appendingPathComponent("gibby-\(ProcessInfo.processInfo.processIdentifier).iconset")
try? fm.removeItem(at: iconset)
try fm.createDirectory(at: iconset, withIntermediateDirectories: true)

var cache: [Int: CGImage] = [:]
func image(_ px: Int) -> CGImage {
    if let i = cache[px] { return i }
    let i = render(size: px); cache[px] = i; return i
}
for base in [16, 32, 128, 256, 512] {
    writePNG(image(base), iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    writePNG(image(base * 2), iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
writePNG(image(1024), resources.appendingPathComponent("Logo.png"))

let p = Process()
p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
p.arguments = ["-c", "icns", iconset.path, "-o", resources.appendingPathComponent("AppIcon.icns").path]
try p.run()
p.waitUntilExit()
guard p.terminationStatus == 0 else { fatalError("iconutil fehlgeschlagen") }
if !keep { try? fm.removeItem(at: iconset) }
print("Resources/Logo.png, Resources/AppIcon.icns" + (keep ? ", \(iconset.path)" : ""))
