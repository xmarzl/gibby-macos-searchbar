import AVFoundation
import CoreGraphics
import Foundation

/// H.264-Video (MP4) aus Einzelbildern. Gleiche Bilder hintereinander teilen sich einen Pixelpuffer.
final class MP4Writer {
    let width: Int, height: Int, fps: Int32
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var frame: Int64 = 0
    private var time = 0.0

    init(url: URL, width: Int, height: Int, fps: Int32 = 30, quality: Double = 0.7) {
        self.width = width
        self.height = height
        self.fps = fps
        try? FileManager.default.removeItem(at: url)
        writer = try! AVAssetWriter(outputURL: url, fileType: .mp4)
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoQualityKey: quality,
                AVVideoMaxKeyFrameIntervalKey: Int(fps) * 10,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoAllowFrameReorderingKey: false,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.metadata = []
        writer.add(input)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
    }

    /// Bild für `seconds` (auf ganze Frames gerundet, Fehler läuft nicht auf).
    func add(_ image: CGImage, seconds: Double) {
        time += seconds
        let until = Int64((time * Double(fps)).rounded())
        guard until > frame else { return }
        let buffer = pixelBuffer(image)
        while frame < until {
            while !input.isReadyForMoreMediaData { usleep(2000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: frame, timescale: fps))
            frame += 1
        }
    }

    private func pixelBuffer(_ image: CGImage) -> CVPixelBuffer {
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &pb)
        let b = pb!
        CVPixelBufferLockBaseAddress(b, [])
        let ctx = CGContext(data: CVPixelBufferGetBaseAddress(b), width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: CVPixelBufferGetBytesPerRow(b), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        CVPixelBufferUnlockBaseAddress(b, [])
        return b
    }

    func finish() {
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed { fatalError("MP4: \(String(describing: writer.error))") }
    }
}

/// Animiertes GIF (Endlosschleife) mit eigener Palette (Median Cut, 255 Farben) und Delta-Bildern:
/// unveränderte Pixel sind transparent, jedes Bild deckt nur das geänderte Rechteck. Kein Dithering,
/// damit ruhige Flächen ruhig bleiben und gut komprimieren.
final class GIFWriter {
    let width: Int, height: Int
    private var frames: [(rgba: [UInt8], seconds: Double)] = []
    private var histogram = [UInt32](repeating: 0, count: 1 << 18)
    private let transparent: UInt8 = 255

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// Bild (beliebige Größe) auf die GIF-Größe skaliert, mit abgerundeten Ecken (`radius` in GIF-Pixeln).
    func add(_ image: CGImage, seconds: Double, radius: CGFloat) {
        if let last = frames.last, image === lastImage {
            frames[frames.count - 1].seconds = last.seconds + seconds
            return
        }
        lastImage = image
        var buf = [UInt8](repeating: 0, count: width * height * 4)
        buf.withUnsafeMutableBytes { raw in
            let ctx = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .high
            ctx.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height), cornerWidth: radius, cornerHeight: radius,
                               transform: nil))
            ctx.clip()
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        if let prev = frames.last, prev.rgba == buf {
            frames[frames.count - 1].seconds += seconds
            return
        }
        var i = 0
        while i < buf.count {
            if buf[i + 3] >= 128 { histogram[key(buf[i], buf[i + 1], buf[i + 2])] += 1 }
            i += 4
        }
        frames.append((buf, seconds))
    }
    private var lastImage: CGImage?

    private func key(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Int { Int(r >> 2) << 12 | Int(g >> 2) << 6 | Int(b >> 2) }

    /// Median Cut über das 18-Bit-Histogramm. Teilt die Box mit dem größten Produkt aus Pixelzahl und Kantenlänge.
    private func palette() -> [(UInt8, UInt8, UInt8)] {
        struct Box { var keys: [Int]; var count: UInt64; var range: Int; var axis: Int }
        func make(_ keys: [Int]) -> Box {
            var lo = [63, 63, 63], hi = [0, 0, 0], n: UInt64 = 0
            for k in keys {
                let c = [(k >> 12) & 63, (k >> 6) & 63, k & 63]
                for a in 0..<3 { lo[a] = min(lo[a], c[a]); hi[a] = max(hi[a], c[a]) }
                n += UInt64(histogram[k])
            }
            let r = (0..<3).map { hi[$0] - lo[$0] }
            let axis = r.firstIndex(of: r.max()!)!
            return Box(keys: keys, count: n, range: r[axis], axis: axis)
        }
        let used = (0..<histogram.count).filter { histogram[$0] > 0 }
        var boxes = [make(used)]
        while boxes.count < 255 {
            guard let i = boxes.indices.filter({ boxes[$0].keys.count > 1 && boxes[$0].range > 0 })
                .max(by: { Double(boxes[$0].count).squareRoot() * Double(boxes[$0].range) < Double(boxes[$1].count).squareRoot() * Double(boxes[$1].range) })
            else { break }
            let b = boxes[i]
            let shift = [12, 6, 0][b.axis]
            let sorted = b.keys.sorted { ($0 >> shift) & 63 < ($1 >> shift) & 63 }
            var acc: UInt64 = 0, cut = 1
            for (j, k) in sorted.enumerated() {
                acc += UInt64(histogram[k])
                if acc * 2 >= b.count { cut = max(1, min(sorted.count - 1, j + 1)); break }
            }
            boxes[i] = make(Array(sorted[..<cut]))
            boxes.append(make(Array(sorted[cut...])))
        }
        return boxes.map { b in
            var r = 0.0, g = 0.0, bl = 0.0, n = 0.0
            for k in b.keys {
                let w = Double(histogram[k])
                r += Double((k >> 12) & 63) * w; g += Double((k >> 6) & 63) * w; bl += Double(k & 63) * w; n += w
            }
            func v(_ x: Double) -> UInt8 { UInt8(min(255, (x / max(n, 1) * 4 + 2).rounded())) }
            return (v(r), v(g), v(bl))
        }
    }

    func write(to url: URL) {
        let pal = palette()
        var lut = [Int16](repeating: -1, count: 1 << 18)
        func index(_ k: Int) -> UInt8 {
            if lut[k] >= 0 { return UInt8(lut[k]) }
            let r = ((k >> 12) & 63) * 4 + 2, g = ((k >> 6) & 63) * 4 + 2, b = (k & 63) * 4 + 2
            var best = 0, bestD = Int.max
            for (i, p) in pal.enumerated() {
                let dr = Int(p.0) - r, dg = Int(p.1) - g, db = Int(p.2) - b
                let d = 3 * dr * dr + 4 * dg * dg + 2 * db * db
                if d < bestD { bestD = d; best = i }
            }
            lut[k] = Int16(best)
            return UInt8(best)
        }
        var out = Data("GIF89a".utf8)
        func u16(_ v: Int) { out.append(UInt8(v & 255)); out.append(UInt8(v >> 8)) }
        u16(width); u16(height)
        out.append(contentsOf: [0xF7, 0, 0])
        for i in 0..<256 {
            let p = i < pal.count ? pal[i] : (0, 0, 0)
            out.append(contentsOf: [p.0, p.1, p.2])
        }
        out.append(contentsOf: [0x21, 0xFF, 0x0B])
        out.append(contentsOf: Array("NETSCAPE2.0".utf8))
        out.append(contentsOf: [0x03, 0x01, 0x00, 0x00, 0x00])
        var prev: [UInt8]? = nil
        var time = 0.0, shown = 0
        for f in frames {
            var idx = [UInt8](repeating: transparent, count: width * height)
            // Geordnetes Dithering (Bayer 4×4, ±4 Stufen): Verläufe ohne Ringe, ruhige Flächen bleiben Bild für Bild gleich
            let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
            var p = 0
            for y in 0..<height {
                for x in 0..<width {
                    if f.rgba[p + 3] >= 128 {
                        let d = bayer[(y & 3) << 2 | (x & 3)] / 2 - 4
                        func c(_ v: UInt8) -> UInt8 { UInt8(max(0, min(255, Int(v) + d))) }
                        idx[y * width + x] = index(key(c(f.rgba[p]), c(f.rgba[p + 1]), c(f.rgba[p + 2])))
                    }
                    p += 4
                }
            }
            time += f.seconds
            let cs = max(2, Int((time * 100).rounded()) - shown)
            shown += cs
            var x0 = 0, y0 = 0, x1 = width - 1, y1 = height - 1
            var data = idx
            if let prev {
                x0 = width; y0 = height; x1 = -1; y1 = -1
                for y in 0..<height {
                    for x in 0..<width where idx[y * width + x] != prev[y * width + x] {
                        x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                    }
                }
                if x1 < 0 { x0 = 0; y0 = 0; x1 = 0; y1 = 0 }
                data = []
                data.reserveCapacity((x1 - x0 + 1) * (y1 - y0 + 1))
                for y in y0...y1 {
                    for x in x0...x1 {
                        let v = idx[y * width + x]
                        data.append(v == prev[y * width + x] ? transparent : v)
                    }
                }
            }
            prev = idx
            out.append(contentsOf: [0x21, 0xF9, 0x04, 0x05])
            u16(cs)
            out.append(contentsOf: [transparent, 0x00, 0x2C])
            u16(x0); u16(y0); u16(x1 - x0 + 1); u16(y1 - y0 + 1)
            out.append(0)
            out.append(8)
            let lzw = Self.lzw(data)
            var o = 0
            while o < lzw.count {
                let n = min(255, lzw.count - o)
                out.append(UInt8(n))
                out.append(contentsOf: lzw[o..<(o + n)])
                o += n
            }
            out.append(0)
        }
        out.append(0x3B)
        try! out.write(to: url)
    }

    /// GIF-LZW (variable Codelänge 9–12 Bit, Clear bei vollem Wörterbuch).
    static func lzw(_ data: [UInt8]) -> [UInt8] {
        let clear = 256, eoi = 257
        var size = 9, next = eoi + 1, clearing = false
        var dict = [Int32](repeating: -1, count: 4096 * 256)
        var used: [Int] = []
        var out: [UInt8] = []
        var acc: UInt32 = 0, bits = 0
        func emit(_ code: Int) {
            acc |= UInt32(code) << UInt32(bits)
            bits += size
            while bits >= 8 { out.append(UInt8(acc & 255)); acc >>= 8; bits -= 8 }
            if clearing { size = 9; clearing = false }
            else if next > (size == 12 ? 4096 : (1 << size) - 1) { size += 1 }
        }
        emit(clear)
        guard var ent = data.first.map(Int.init) else { emit(eoi); if bits > 0 { out.append(UInt8(acc & 255)) }; return out }
        for i in 1..<max(1, data.count) where data.count > 1 {
            let k = Int(data[i]), key = ent << 8 | k
            let c = dict[key]
            if c >= 0 { ent = Int(c); continue }
            emit(ent)
            ent = k
            if next < 4096 {
                dict[key] = Int32(next); used.append(key); next += 1
            } else {
                for u in used { dict[u] = -1 }
                used.removeAll(keepingCapacity: true)
                next = eoi + 1
                clearing = true
                emit(clear)
            }
        }
        emit(ent)
        emit(eoi)
        if bits > 0 { out.append(UInt8(acc & 255)) }
        return out
    }
}
