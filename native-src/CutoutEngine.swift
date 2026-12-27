import Foundation
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct CutoutParams {
    var engine: EngineKind = .auto
    var bgSample: [UInt8] = [255, 255, 255]
    var tolerance: Double = 18
    var feather: Double = 2
    var despill: Double = 0.65
    var autoDetectBG: Bool = true
    var bgKind: BackgroundKind = .transparent
    var solidColor: NSColor = .white
    var gradA: NSColor = NSColor(calibratedRed: 1.0, green: 0.957, blue: 0.902, alpha: 1)
    var gradB: NSColor = NSColor(calibratedRed: 1.0, green: 0.878, blue: 0.761, alpha: 1)
    var bgImage: CGImage?
    var sizePreset: SizePreset = .original
    var customW: Int = 800
    var customH: Int = 800
    var fit: FitMode = .contain
    var padding: Double = 0.08
    var align: AlignMode = .center
    var format: OutputFormat = .png
    var quality: Double = 0.92
    var naming: NamingRule = .cutout
    var prefix: String = ""
}

struct PixelBuffer {
    let width: Int
    let height: Int
    let bytesPerRow: Int
    let context: CGContext
    let data: UnsafeMutablePointer<UInt8>

    func image() -> CGImage? {
        let len = bytesPerRow * height
        let copy = UnsafeMutablePointer<UInt8>.allocate(capacity: len)
        copy.update(from: data, count: len)
        let release: CGDataProviderReleaseDataCallback = { _, ptr, _ in
            UnsafeMutableRawPointer(mutating: ptr).deallocate()
        }
        guard let provider = CGDataProvider(dataInfo: nil, data: copy, size: len, releaseData: release) else {
            copy.deallocate()
            return nil
        }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: bytesPerRow, space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
    func pixelOffset(_ x: Int, _ y: Int) -> Int { y * bytesPerRow + x * 4 }
}

func makePixelBuffer(_ image: CGImage) -> PixelBuffer? {
    let w = image.width, h = image.height, bpr = w * 4
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: bpr, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let ptr = ctx.data?.bindMemory(to: UInt8.self, capacity: bpr * h) else { return nil }
    return PixelBuffer(width: w, height: h, bytesPerRow: bpr, context: ctx, data: ptr)
}

func loadCGImage(_ url: URL) -> CGImage? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(src, 0, nil)
}

func downscale(_ image: CGImage, maxSide: CGFloat = 2200) -> CGImage {
    let longest = CGFloat(max(image.width, image.height))
    if longest <= maxSide { return image }
    let s = maxSide / longest
    let w = max(1, Int(round(CGFloat(image.width) * s)))
    let h = max(1, Int(round(CGFloat(image.height) * s)))
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return image }
    ctx.interpolationQuality = .high
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    return ctx.makeImage() ?? image
}

func detectBackground(_ buf: PixelBuffer) -> [UInt8] {
    let w = buf.width, h = buf.height
    let sx = max(2, Int(Double(w) * 0.03))
    let sy = max(2, Int(Double(h) * 0.03))
    let stepX = max(1, w / 120), stepY = max(1, h / 120)
    var rs: [UInt8] = [], gs: [UInt8] = [], bs: [UInt8] = []
    func add(_ x: Int, _ y: Int) {
        let p = buf.pixelOffset(x, y)
        rs.append(buf.data[p]); gs.append(buf.data[p + 1]); bs.append(buf.data[p + 2])
    }
    var x = 0
    while x < w {
        var y = 0
        while y < sy { add(x, y); y += 1 }
        y = h - sy
        while y < h { add(x, y); y += 1 }
        x += stepX
    }
    var y = 0
    while y < h {
        x = 0
        while x < sx { add(x, y); x += 1 }
        x = w - sx
        while x < w { add(x, y); x += 1 }
        y += stepY
    }
    func median(_ arr: [UInt8]) -> UInt8 {
        let sorted = arr.sorted()
        return sorted.isEmpty ? 255 : sorted[sorted.count / 2]
    }
    return [median(rs), median(gs), median(bs)]
}

func solidBackgroundCutout(_ image: CGImage, bg: [UInt8], tolerance: Double, feather: Double, despill: Double) -> CGImage? {
    guard let buf = makePixelBuffer(image) else { return nil }
    let w = buf.width, h = buf.height, n = w * h
    let d = buf.data
    let thresh = (tolerance / 18.0) * 46.0
    let t2 = thresh * thresh
    var cand = [UInt8](repeating: 0, count: n)
    for i in 0..<n {
        let p = i * 4
        let dr = Double(d[p]) - Double(bg[0])
        let dg = Double(d[p + 1]) - Double(bg[1])
        let db = Double(d[p + 2]) - Double(bg[2])
        if dr * dr + dg * dg + db * db <= t2 { cand[i] = 1 }
    }
    var bgMask = [UInt8](repeating: 0, count: n)
    var queue = [Int32](repeating: 0, count: n)
    var head = 0, tail = 0
    func push(_ idx: Int) {
        if bgMask[idx] == 0 && cand[idx] == 1 {
            bgMask[idx] = 1
            queue[tail] = Int32(idx)
            tail += 1
        }
    }
    for x in 0..<w { push(x); push((h - 1) * w + x) }
    for y in 0..<h { push(y * w); push(y * w + w - 1) }
    while head < tail {
        let idx = Int(queue[head]); head += 1
        let x = idx % w, y = idx / w
        if x > 0 { push(idx - 1) }
        if x < w - 1 { push(idx + 1) }
        if y > 0 { push(idx - w) }
        if y < h - 1 { push(idx + w) }
    }
    let INF = 60000
    var dist = [UInt16](repeating: UInt16(INF), count: n)
    for i in 0..<n where bgMask[i] == 1 { dist[i] = 0 }
    for y in 0..<h {
        for x in 0..<w {
            let i = y * w + x
            var v = Int(dist[i])
            if x > 0 { v = min(v, Int(dist[i - 1]) + 1) }
            if y > 0 { v = min(v, Int(dist[i - w]) + 1) }
            if x > 0 && y > 0 { v = min(v, Int(dist[i - w - 1]) + 1) }
            if x < w - 1 && y > 0 { v = min(v, Int(dist[i - w + 1]) + 1) }
            dist[i] = UInt16(min(v, INF))
        }
    }
    for y in stride(from: h - 1, through: 0, by: -1) {
        for x in stride(from: w - 1, through: 0, by: -1) {
            let i = y * w + x
            var v = Int(dist[i])
            if x < w - 1 { v = min(v, Int(dist[i + 1]) + 1) }
            if y < h - 1 { v = min(v, Int(dist[i + w]) + 1) }
            if x < w - 1 && y < h - 1 { v = min(v, Int(dist[i + w + 1]) + 1) }
            if x > 0 && y < h - 1 { v = min(v, Int(dist[i + w - 1]) + 1) }
            dist[i] = UInt16(min(v, INF))
        }
    }
    let band = max(0.4, feather)
    for i in 0..<n {
        let p = i * 4
        if bgMask[i] == 1 { d[p + 3] = 0; continue }
        let dd = Double(dist[i])
        var a = 1.0
        if dd < band {
            let t = dd / band
            a = t * t * (3.0 - 2.0 * t)
        }
        if a < 1.0 && despill > 0 {
            let inv = 1.0 / max(a, 0.06)
            for c in 0..<2 {
                let fg = min(255.0, max(0.0, (Double(d[p + c]) - (1 - a) * Double(bg[c])) * inv))
                d[p + c] = UInt8(min(255.0, max(0.0, Double(d[p + c]) * (1 - despill) + fg * despill)))
            }
        }
        let alphaByte = UInt8(round(a * 255))
        if a < 1.0 {
            d[p] = UInt8(round(Double(d[p]) * a))
            d[p + 1] = UInt8(round(Double(d[p + 1]) * a))
            d[p + 2] = UInt8(round(Double(d[p + 2]) * a))
        }
        d[p + 3] = alphaByte
    }
    return buf.image()
}

func computeCutout(_ image: CGImage, params: CutoutParams) -> CGImage? {
    let work = downscale(image)
    let bg: [UInt8]
    if params.autoDetectBG, let buf = makePixelBuffer(work) {
        bg = detectBackground(buf)
    } else {
        bg = params.bgSample
    }
    func fallback() -> CGImage? {
        solidBackgroundCutout(work, bg: bg, tolerance: params.tolerance,
                              feather: params.feather, despill: params.despill)
    }
    switch params.engine {
    case .solid:
        return fallback()
    case .ai, .auto:
        if let ai = try? VisionBridge.foregroundCutout(for: nsImage(work)),
           let cg = ai.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return cg
        }
        return params.engine == .auto ? fallback() : nil
    }
}

func alphaCropRect(_ image: CGImage) -> CGRect? {
    guard let buf = makePixelBuffer(image) else { return nil }
    let w = buf.width, h = buf.height, d = buf.data, bpr = buf.bytesPerRow
    var minX = w, minY = h, maxX = -1, maxY = -1
    for y in 0..<h {
        let row = y * bpr
        for x in 0..<w {
            if d[row + x * 4 + 3] > 4 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
    }
    if maxX < 0 { return nil }
    return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
}

func composeResult(cutout: CGImage, params: CutoutParams) -> CGImage? {
    let W: Int, H: Int
    if let preset = params.sizePreset.size {
        W = preset.0; H = preset.1
    } else if params.sizePreset == .custom {
        W = max(32, min(6000, params.customW))
        H = max(32, min(6000, params.customH))
    } else {
        W = cutout.width; H = cutout.height
    }
    let cs = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8,
                              bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    ctx.interpolationQuality = .high
    let rect = CGRect(x: 0, y: 0, width: W, height: H)

    switch params.bgKind {
    case .transparent:
        break
    case .solid:
        ctx.setFillColor(deviceCGColor(params.solidColor))
        ctx.fill(rect)
    case .gradient:
        let a = deviceCGColor(params.gradA), b = deviceCGColor(params.gradB)
        let colors = [a, b] as CFArray
        if let grad = CGGradient(colorsSpace: cs, colors: colors, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: 0, y: 0), options: [])
        }
    case .image:
        if let bg = params.bgImage {
            let s = max(CGFloat(W) / CGFloat(bg.width), CGFloat(H) / CGFloat(bg.height))
            let dw = CGFloat(bg.width) * s, dh = CGFloat(bg.height) * s
            ctx.draw(bg, in: CGRect(x: (CGFloat(W) - dw) / 2, y: (CGFloat(H) - dh) / 2, width: dw, height: dh))
        }
    }

    if let crop = alphaCropRect(cutout), let cropped = cutout.cropping(to: crop) {
        let bw = CGFloat(cropped.width), bh = CGFloat(cropped.height)
        let pad = params.fit == .cover ? 0 : Double(min(W, H)) * params.padding
        let availW = max(1.0, CGFloat(W) - CGFloat(pad) * 2)
        let availH = max(1.0, CGFloat(H) - CGFloat(pad) * 2)
        let dw: CGFloat, dh: CGFloat
        if params.fit == .stretch {
            dw = availW; dh = availH
        } else if params.fit == .cover {
            let s = max(CGFloat(W) / bw, CGFloat(H) / bh)
            dw = bw * s; dh = bh * s
        } else {
            let s = min(availW / bw, availH / bh)
            dw = bw * s; dh = bh * s
        }
        let dx = (CGFloat(W) - dw) / 2
        let dy: CGFloat
        if params.align == .top { dy = CGFloat(H) - CGFloat(pad) - dh }
        else if params.align == .bottom { dy = CGFloat(pad) }
        else { dy = (CGFloat(H) - dh) / 2 }
        ctx.draw(cropped, in: CGRect(x: dx, y: dy, width: dw, height: dh))
    } else if params.sizePreset == .original {
        ctx.draw(cutout, in: rect)
    }
    return ctx.makeImage()
}

func writeCGImage(_ image: CGImage, to url: URL, format: OutputFormat, quality: Double) throws {
    let type = (format == .png ? UTType.png : UTType.jpeg).identifier as CFString
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type, 1, nil) else {
        throw NSError(domain: "BatchCutout", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法创建图片输出"])
    }
    let props: [CFString: Any] = format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        throw NSError(domain: "BatchCutout", code: 2, userInfo: [NSLocalizedDescriptionKey: "图片写入失败"])
    }
}

func nsImage(_ cg: CGImage) -> NSImage {
    NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
}

func deviceCGColor(_ color: NSColor) -> CGColor {
    color.usingColorSpace(.deviceRGB)?.cgColor ?? color.cgColor
}

func applyBrushStrokes(to cutout: CGImage, source: CGImage, strokes: [BrushStroke],
                       bgColor: [UInt8], avoidBackground: Bool) -> CGImage? {
    guard !strokes.isEmpty, let buf = makePixelBuffer(cutout), let src = makePixelBuffer(source) else { return nil }
    let w = buf.width, h = buf.height
    let bgT2 = 70.0 * 70.0
    for stroke in strokes {
        let r = max(2, stroke.radius * CGFloat(w))
        let soft = max(1.0, r * 0.28)
        for pt in stroke.points {
            let cx = pt.x * CGFloat(w)
            let cy = pt.y * CGFloat(h)
            let minX = max(0, Int(cx - r - soft)), maxX = min(w - 1, Int(cx + r + soft))
            let minY = max(0, Int(cy - r - soft)), maxY = min(h - 1, Int(cy + r + soft))
            for y in minY...maxY {
                let dy = CGFloat(y) - cy
                for x in minX...maxX {
                    let dx = CGFloat(x) - cx
                    let dist = sqrt(dx * dx + dy * dy)
                    if dist > r + soft { continue }
                    let weight: CGFloat = dist <= r ? 1.0 : 1.0 - (dist - r) / soft
                    let p = buf.pixelOffset(x, y)
                    if stroke.mode == .erase {
                        let keep = 1.0 - weight
                        buf.data[p] = UInt8(CGFloat(buf.data[p]) * keep)
                        buf.data[p + 1] = UInt8(CGFloat(buf.data[p + 1]) * keep)
                        buf.data[p + 2] = UInt8(CGFloat(buf.data[p + 2]) * keep)
                        buf.data[p + 3] = UInt8(CGFloat(buf.data[p + 3]) * keep)
                    } else {
                        let sp = src.pixelOffset(x, y)
                        if avoidBackground {
                            let dr = Double(src.data[sp]) - Double(bgColor[0])
                            let dg = Double(src.data[sp + 1]) - Double(bgColor[1])
                            let db = Double(src.data[sp + 2]) - Double(bgColor[2])
                            if dr * dr + dg * dg + db * db <= bgT2 { continue }
                        }
                        buf.data[p] = UInt8(round(CGFloat(buf.data[p]) * (1 - weight) + CGFloat(src.data[sp]) * weight))
                        buf.data[p + 1] = UInt8(round(CGFloat(buf.data[p + 1]) * (1 - weight) + CGFloat(src.data[sp + 1]) * weight))
                        buf.data[p + 2] = UInt8(round(CGFloat(buf.data[p + 2]) * (1 - weight) + CGFloat(src.data[sp + 2]) * weight))
                        buf.data[p + 3] = UInt8(round(CGFloat(buf.data[p + 3]) * (1 - weight) + 255 * weight))
                    }
                }
            }
        }
    }
    return buf.image()
}
