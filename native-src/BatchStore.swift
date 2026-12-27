import Foundation
import AppKit
import UniformTypeIdentifiers

@MainActor
final class BatchStore: ObservableObject {
    static let shared = BatchStore()

    @Published var items: [CutoutItem] = []
    @Published var selectedID: UUID?
    @Published var isRunning = false
    @Published var progress: Double = 0
    @Published var progressText = "就绪"
    @Published var totalElapsed: TimeInterval?
    @Published var avoidBgOnRestore = true
    @Published var dirty = false

    @Published var engine: EngineKind = .auto
    @Published var autoDetectBG = true
    @Published var bgSampleRed: Double = 255
    @Published var bgSampleGreen: Double = 255
    @Published var bgSampleBlue: Double = 255
    @Published var tolerance: Double = 18
    @Published var feather: Double = 2
    @Published var despill: Double = 65

    @Published var bgKind: BackgroundKind = .transparent
    @Published var solidColor: NSColor = .white
    @Published var gradA: NSColor = NSColor(calibratedRed: 1, green: 0.957, blue: 0.902, alpha: 1)
    @Published var gradB: NSColor = NSColor(calibratedRed: 1, green: 0.878, blue: 0.761, alpha: 1)
    @Published var bgImage: CGImage?
    @Published var bgImageName: String = "未选择"

    @Published var sizePreset: SizePreset = .original
    @Published var customW: Int = 800
    @Published var customH: Int = 800
    @Published var fit: FitMode = .contain
    @Published var padding: Double = 8
    @Published var align: AlignMode = .center

    @Published var format: OutputFormat = .png
    @Published var quality: Double = 92
    @Published var naming: NamingRule = .cutout
    @Published var prefix: String = ""

    private var cache: [UUID: (key: String, image: CGImage)] = [:]
    private var autoRunRequested = false
    private var pendingFullRun = false
    private var reprocessTask: Task<Void, Never>?
    private let tempDir: URL = {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("BatchCutoutPro", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    var params: CutoutParams {
        CutoutParams(
            engine: engine,
            bgSample: [UInt8(bgSampleRed), UInt8(bgSampleGreen), UInt8(bgSampleBlue)],
            tolerance: tolerance, feather: feather, despill: despill / 100,
            autoDetectBG: autoDetectBG,
            bgKind: bgKind, solidColor: solidColor, gradA: gradA, gradB: gradB, bgImage: bgImage,
            sizePreset: sizePreset, customW: customW, customH: customH,
            fit: fit, padding: padding / 100, align: align,
            format: format, quality: quality / 100, naming: naming, prefix: prefix
        )
    }

    var cutoutKey: String {
        "\(engine.rawValue)|\(autoDetectBG)|\(bgSampleRed),\(bgSampleGreen),\(bgSampleBlue)|\(tolerance)|\(feather)|\(despill)"
    }

    var selectedItem: CutoutItem? {
        items.first { $0.id == selectedID }
    }

    var doneCount: Int { items.filter { $0.status == .done }.count }

    func markDirty() {
        dirty = true
        guard !items.isEmpty else { return }
        reprocessTask?.cancel()
        reprocessTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, !items.isEmpty else { return }
            await runBatch()
        }
    }

    func addURLs(_ urls: [URL]) {
        let exts: Set<String> = ["jpg", "jpeg", "png", "webp", "bmp", "gif", "tif", "tiff", "heic"]
        var files: [URL] = []
        for url in urls {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                if let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isDirectoryKey]) {
                    for case let sub as URL in enumerator {
                        if exts.contains(sub.pathExtension.lowercased()) { files.append(sub) }
                    }
                }
            } else if exts.contains(url.pathExtension.lowercased()) {
                files.append(url)
            }
        }
        for url in files {
            let item = CutoutItem(url: url)
            item.thumb = makeThumb(url)
            items.append(item)
            if selectedID == nil { selectedID = item.id }
        }
        if !files.isEmpty {
            dirty = items.contains { $0.status == .waiting || $0.status == .processing }
            scheduleAutoProcess()
        }
    }

    private func scheduleAutoProcess() {
        if isRunning {
            autoRunRequested = true
            return
        }
        Task { @MainActor in await runBatch(onlyPending: true) }
    }

    private func makeThumb(_ url: URL) -> NSImage? {
        guard let cg = loadCGImage(url) else { return nil }
        let s = min(1.0, 96.0 / CGFloat(max(cg.width, cg.height)))
        let w = max(1, Int(round(CGFloat(cg.width) * s)))
        let h = max(1, Int(round(CGFloat(cg.height) * s)))
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage().map(nsImage)
    }

    func addStroke(_ stroke: BrushStroke) {
        guard let id = selectedID, let item = items.first(where: { $0.id == id }) else { return }
        item.strokes.append(stroke)
    }

    func undoStroke() {
        guard let id = selectedID, let item = items.first(where: { $0.id == id }), !item.strokes.isEmpty else { return }
        item.strokes.removeLast()
    }

    func clearStrokes() {
        guard let id = selectedID, let item = items.first(where: { $0.id == id }) else { return }
        item.strokes.removeAll()
    }

    func currentBgColor() -> [UInt8] {
        if !autoDetectBG { return params.bgSample }
        guard let item = selectedItem ?? items.first, let src = loadCGImage(item.url),
              let buf = makePixelBuffer(downscale(src)) else { return [255, 255, 255] }
        return detectBackground(buf)
    }

    private func editedCutout(_ cut: CGImage, for item: CutoutItem) -> CGImage {
        guard !item.strokes.isEmpty, let src = loadCGImage(item.url) else { return cut }
        return applyBrushStrokes(to: cut, source: downscale(src), strokes: item.strokes,
                                 bgColor: currentBgColor(), avoidBackground: avoidBgOnRestore) ?? cut
    }

    func removeItem(_ id: UUID) {
        items.removeAll { $0.id == id }
        if selectedID == id { selectedID = items.first?.id }
        cache.removeValue(forKey: id)
    }

    func clear() {
        reprocessTask?.cancel()
        autoRunRequested = false
        pendingFullRun = false
        items = []
        selectedID = nil
        cache = [:]
        dirty = false
        progress = 0
        totalElapsed = nil
        progressText = "就绪"
    }

    func preview(for item: CutoutItem) async -> NSImage? {
        let p = params
        let key = cutoutKey
        var base: CGImage?
        if let hit = cache[item.id], hit.key == key {
            base = hit.image
        } else {
            base = await Task.detached(priority: .userInitiated) {
                guard let src = loadCGImage(item.url) else { return nil as CGImage? }
                return computeCutout(src, params: p)
            }.value
            if let base = base { cache[item.id] = (key, base) }
        }
        guard let base = base else { return nil }
        let edited = editedCutout(base, for: item)
        return await Task.detached(priority: .userInitiated) {
            composeResult(cutout: edited, params: p).map(nsImage)
        }.value
    }

    func cutoutPreview(for item: CutoutItem) async -> NSImage? {
        let key = cutoutKey
        if let hit = cache[item.id], hit.key == key { return nsImage(editedCutout(hit.image, for: item)) }
        let p = params
        let cut = await Task.detached(priority: .userInitiated) {
            loadCGImage(item.url).flatMap { computeCutout($0, params: p) }
        }.value
        if let cut = cut {
            cache[item.id] = (key, cut)
            return nsImage(editedCutout(cut, for: item))
        }
        return nil
    }

    func originalPreview(for item: CutoutItem) async -> NSImage? {
        await Task.detached(priority: .utility) {
            loadCGImage(item.url).map(nsImage)
        }.value
    }

    func runBatch(onlyPending: Bool = false) async {
        if isRunning {
            if onlyPending { autoRunRequested = true } else { pendingFullRun = true }
            return
        }
        let targets = onlyPending ? items.filter { $0.status != .done } : items
        guard !targets.isEmpty else {
            dirty = items.contains { $0.status == .waiting || $0.status == .processing }
            return
        }
        isRunning = true
        let p = params
        let key = cutoutKey
        let bgColor = currentBgColor()
        let avoidBg = avoidBgOnRestore
        let total = targets.count
        var done = 0
        let batchStart = Date()
        for item in targets {
            item.status = .processing
            item.elapsed = nil
            progressText = "正在处理 \(done + 1)/\(total)：\(item.name)"
            let itemStart = Date()
            let cached = cache[item.id]?.key == key ? cache[item.id]?.image : nil
            let result = await Task.detached(priority: .userInitiated) { () -> Result<(CGImage, String, CGImage), NSError> in
                guard let src = loadCGImage(item.url) else { return .failure(cutError("无法读取图片")) }
                guard let rawCut = cached ?? computeCutout(src, params: p) else { return .failure(cutError("抠图失败")) }
                let cut = item.strokes.isEmpty ? rawCut : (applyBrushStrokes(to: rawCut, source: downscale(src), strokes: item.strokes,
                                                                             bgColor: bgColor, avoidBackground: avoidBg) ?? rawCut)
                guard let composed = composeResult(cutout: cut, params: p) else { return .failure(cutError("套版合成失败")) }
                let outName = makeOutputNameStatic(item.name, params: p, sourceSize: CGSize(width: src.width, height: src.height))
                return .success((composed, outName, rawCut))
            }.value
            switch result {
            case .success((let cg, let outName, let rawCut)):
                cache[item.id] = (key, rawCut)
                let outURL = tempDir.appendingPathComponent("\(item.id.uuidString).\(p.format.ext)")
                do {
                    try await Task.detached(priority: .utility) {
                        try writeCGImage(cg, to: outURL, format: p.format, quality: p.quality)
                    }.value
                    item.resultURL = outURL
                    item.resultName = outName
                    item.status = .done
                    item.errorMessage = ""
                } catch {
                    item.status = .failed
                    item.errorMessage = error.localizedDescription
                }
            case .failure(let msg):
                item.status = .failed
                item.errorMessage = msg.localizedDescription
            }
            let elapsed = Date().timeIntervalSince(itemStart)
            item.elapsed = elapsed
            done += 1
            progress = Double(done) / Double(total)
            progressText = "完成 \(done)/\(total) · 本张 \(formatElapsed(elapsed))"
        }
        totalElapsed = Date().timeIntervalSince(batchStart)
        isRunning = false
        dirty = items.contains { $0.status == .waiting || $0.status == .processing }
        if let totalElapsed = totalElapsed, done > 0 {
            progressText = "完成 \(done)/\(total) · 总耗时 \(formatElapsed(totalElapsed)) · 平均 \(formatElapsed(totalElapsed / Double(done)))/张"
        } else {
            progressText = "完成 \(done)/\(total)"
        }
        if autoRunRequested || pendingFullRun {
            let full = pendingFullRun
            autoRunRequested = false
            pendingFullRun = false
            Task { @MainActor in await runBatch(onlyPending: !full) }
        }
    }

    func downloadItem(_ item: CutoutItem) {
        guard let url = item.resultURL, item.status == .done else { return }
        let panel = NSSavePanel()
        panel.title = "下载成品"
        panel.nameFieldStringValue = item.resultName
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            if FileManager.default.fileExists(atPath: dest.path) {
                try FileManager.default.removeItem(at: dest)
            }
            try FileManager.default.copyItem(at: url, to: dest)
            progressText = "已下载 \(item.resultName)"
        } catch {
            progressText = "下载失败：\(error.localizedDescription)"
        }
    }

    func exportZIP() async {
        let ready = items.filter { $0.status == .done && $0.resultURL != nil }
        guard !ready.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = "导出批量成品"
        panel.nameFieldStringValue = "电商批量抠图_\(formattedDate()).zip"
        panel.allowedContentTypes = [.zip]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let dest = panel.url else { return }

        progressText = "正在打包 \(ready.count) 张成品..."
        do {
            let paths = ready.compactMap { $0.resultURL?.path }
            let target = dest.path
            try await Task.detached(priority: .utility) {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
                proc.arguments = ["-q", "-j", "-o", target] + paths
                try proc.run()
                proc.waitUntilExit()
                if proc.terminationStatus != 0 {
                    throw NSError(domain: "BatchCutout", code: Int(proc.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "ZIP 打包失败"])
                }
            }.value
            NSWorkspace.shared.activateFileViewerSelecting([dest])
            progressText = "已导出 \(ready.count) 张成品"
        } catch {
            progressText = "导出失败：\(error.localizedDescription)"
        }
    }

    private func formattedDate() -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: Date())
    }

    func loadDemo() async {
        let names = ["示例_精华瓶.png", "示例_咖啡杯.png", "示例_耳机盒.png"]
        var urls: [URL] = []
        for i in 0..<3 {
            guard let cg = makeDemoCG(i) else { continue }
            let url = tempDir.appendingPathComponent(names[i])
            do { try writeCGImage(cg, to: url, format: .png, quality: 1) } catch { continue }
            urls.append(url)
        }
        addURLs(urls)
    }

    private func makeDemoCG(_ kind: Int) -> CGImage? {
        let S = 800
        let cs = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(data: nil, width: S, height: S, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: S, height: S))
        // soft shadow
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 22, color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.18))
        if kind == 0 {
            ctx.setFillColor(CGColor(red: 0.88, green: 0.32, blue: 0.27, alpha: 1))
            let r = CGRect(x: 300, y: 220, width: 200, height: 400)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: 32, cornerHeight: 32, transform: nil))
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(CGColor(red: 0.91, green: 0.91, blue: 0.93, alpha: 1))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 350, y: 640, width: 100, height: 60), cornerWidth: 12, cornerHeight: 12, transform: nil))
            ctx.fillPath()
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 328, y: 380, width: 144, height: 100), cornerWidth: 8, cornerHeight: 8, transform: nil))
            ctx.fillPath()
        } else if kind == 1 {
            ctx.setFillColor(CGColor(red: 0.55, green: 0.35, blue: 0.18, alpha: 1))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 240, y: 220, width: 320, height: 330), cornerWidth: 28, cornerHeight: 28, transform: nil))
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(CGColor(red: 0.97, green: 0.95, blue: 0.92, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 250, y: 525, width: 300, height: 55))
            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: 335, y: 350, width: 130, height: 130))
        } else {
            ctx.setFillColor(CGColor(red: 0.17, green: 0.17, blue: 0.19, alpha: 1))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 240, y: 200, width: 320, height: 380), cornerWidth: 52, cornerHeight: 52, transform: nil))
            ctx.fillPath()
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            ctx.setFillColor(CGColor(red: 0.95, green: 0.95, blue: 0.97, alpha: 1))
            ctx.addPath(CGPath(roundedRect: CGRect(x: 290, y: 340, width: 220, height: 70), cornerWidth: 14, cornerHeight: 14, transform: nil))
            ctx.fillPath()
        }
        return ctx.makeImage()
    }
}

func makeOutputNameStatic(_ name: String, params: CutoutParams, sourceSize: CGSize) -> String {
    let base = (name as NSString).deletingPathExtension
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: ":", with: "_")
    var out = base
    if params.naming == .cutout { out += "_cutout" }
    else if params.naming == .size {
        let wh: String
        if let s = params.sizePreset.size { wh = "\(s.0)x\(s.1)" }
        else if params.sizePreset == .custom { wh = "\(params.customW)x\(params.customH)" }
        else { wh = "\(Int(sourceSize.width))x\(Int(sourceSize.height))" }
        out += "_\(wh)"
    }
    if !params.prefix.trimmingCharacters(in: .whitespaces).isEmpty {
        out = params.prefix.trimmingCharacters(in: .whitespaces) + "_" + out
    }
    return out + "." + params.format.ext
}

func cutError(_ msg: String) -> NSError {
    NSError(domain: "BatchCutout", code: 1, userInfo: [NSLocalizedDescriptionKey: msg])
}

func formatElapsed(_ t: TimeInterval?) -> String {
    guard let t = t, t.isFinite else { return "--" }
    if t < 60 { return String(format: "%.2fs", t) }
    return String(format: "%dm %.1fs", Int(t) / 60, t.truncatingRemainder(dividingBy: 60))
}
