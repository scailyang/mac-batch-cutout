import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct Checkerboard: View {
    let size: CGFloat = 18
    var body: some View {
        Canvas { ctx, s in
            let w = s.width, h = s.height
            var x: CGFloat = 0
            while x < w {
                var y: CGFloat = 0
                while y < h {
                    let odd = (Int(x / size) + Int(y / size)) % 2 == 0
                    let cell = CGRect(x: x, y: y, width: min(size, w - x), height: min(size, h - y))
                    ctx.fill(Path(cell), with: .color(odd ? Color(NSColor(calibratedWhite: 0.90, alpha: 1)) : Color(NSColor(calibratedWhite: 0.97, alpha: 1))))
                    y += size
                }
                x += size
            }
        }
    }
}

struct DownloadIconButton: View {
    let action: () -> Void
    let showTip: (String, CGPoint?) -> Void
    @State private var hovering = false

    var body: some View {
        GeometryReader { geo in
            Button(action: action) {
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 14))
                    .foregroundColor(.accentColor)
                    .frame(width: 24, height: 24)
                    .background(hovering ? Color.accentColor.opacity(0.14) : Color.clear)
                    .cornerRadius(6)
            }
            .buttonStyle(.plain)
            .help("下载单张图")
            .onHover { h in
                hovering = h
                if h {
                    let f = geo.frame(in: .global)
                    showTip("下载单张图", CGPoint(x: f.midX, y: f.maxY + 20))
                    NSCursor.pointingHand.push()
                } else {
                    showTip("", nil)
                    NSCursor.pointingHand.pop()
                }
            }
        }
        .frame(width: 24, height: 24)
    }
}

struct BrushCanvas: NSViewRepresentable {
    let strokes: [BrushStroke]
    let mode: BrushTool
    let radius: CGFloat
    let onCommit: (BrushStroke) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> BrushNSView {
        let v = BrushNSView()
        v.coordinator = context.coordinator
        return v
    }
    func updateNSView(_ nsView: BrushNSView, context: Context) {
        context.coordinator.parent = self
        nsView.strokes = strokes
        nsView.mode = mode
        nsView.radius = radius
        nsView.needsDisplay = true
    }
    final class Coordinator {
        var parent: BrushCanvas
        init(_ p: BrushCanvas) { parent = p }
    }
}

final class BrushNSView: NSView {
    var coordinator: BrushCanvas.Coordinator?
    var strokes: [BrushStroke] = []
    var mode: BrushTool = .erase
    var radius: CGFloat = 0.03
    private var active: BrushStroke?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    private func normalize(_ p: NSPoint) -> CGPoint {
        CGPoint(x: min(1, max(0, p.x / max(1, bounds.width))),
                y: min(1, max(0, p.y / max(1, bounds.height))))
    }
    override func mouseDown(with event: NSEvent) {
        let pt = normalize(convert(event.locationInWindow, from: nil))
        active = BrushStroke(mode: mode, radius: radius, points: [pt])
        needsDisplay = true
    }
    override func mouseDragged(with event: NSEvent) {
        guard var s = active else { return }
        let pt = normalize(convert(event.locationInWindow, from: nil))
        if s.points.last.map({ hypot($0.x - pt.x, $0.y - pt.y) }) ?? 1 > 0.003 {
            s.points.append(pt)
            active = s
            needsDisplay = true
        }
    }
    override func mouseUp(with event: NSEvent) {
        if let s = active { coordinator?.parent.onCommit(s) }
        active = nil
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        guard let s = active else { return }
        let col: NSColor = s.mode == .erase
            ? NSColor(red: 1, green: 0.27, blue: 0.22, alpha: 0.85)
            : NSColor(red: 0.18, green: 0.78, blue: 0.36, alpha: 0.85)
        col.setStroke()
        let r = s.radius * bounds.width
        for pt in s.points {
            let cx = pt.x * bounds.width, cy = pt.y * bounds.height
            let path = NSBezierPath(ovalIn: NSRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            path.lineWidth = 1.5
            path.stroke()
        }
    }
}

struct ContentView: View {
    @StateObject private var store = BatchStore.shared
    @State private var previewMode: PreviewMode = .result
    @State private var previewImage: NSImage?
    @State private var originalImage: NSImage?
    @State private var isDropTargeted = false
    @State private var previewTask: Task<Void, Never>?
    @State private var hoverTipText: String = ""
    @State private var hoverTipPoint: CGPoint?
    @State private var brushTool: BrushTool = .off
    @State private var brushRadius: CGFloat = 0.03

    private var renderSignature: String {
        let parts: [String] = [
            store.cutoutKey, store.bgKind.rawValue,
            String(describing: store.solidColor), String(describing: store.gradA), String(describing: store.gradB),
            String(store.bgImage?.hashValue ?? 0),
            store.sizePreset.rawValue, String(store.customW), String(store.customH),
            store.fit.rawValue, String(store.padding), store.align.rawValue,
            store.selectedItem?.id.uuidString ?? ""
        ]
        return parts.joined(separator: "|")
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if store.isRunning || store.progress > 0 {
                HStack(spacing: 10) {
                    ProgressView(value: store.progress).frame(maxWidth: .infinity)
                    Text(store.progressText).font(.caption).foregroundColor(.secondary).frame(width: 280, alignment: .trailing)
                }
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Color(NSColor(calibratedRed: 0.91, green: 0.95, blue: 1.0, alpha: 1)))
                Divider()
            }
            HStack(spacing: 0) {
                queuePanel
                    .frame(width: 246)
                Divider()
                centerPanel
                Divider()
                settingsPanel
                    .frame(width: 292)
            }
        }
        .onDrop(of: [UTType.fileURL.identifier], isTargeted: $isDropTargeted) { providers in
            for p in providers {
                _ = p.loadObject(ofClass: URL.self) { url, _ in
                    if let url = url {
                        Task { @MainActor in store.addURLs([url]) }
                    }
                }
            }
            return true
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    Color.accentColor.opacity(0.12)
                    VStack(spacing: 8) {
                        Text("松开即可批量导入图片或文件夹")
                            .font(.title3.weight(.semibold))
                            .padding(20)
                            .background(Color.white)
                            .cornerRadius(12)
                    }
                }
                .allowsHitTesting(false)
            }
        }
        .overlay {
            GeometryReader { g in
                if let pt = hoverTipPoint, !hoverTipText.isEmpty {
                    Text(hoverTipText)
                        .font(.caption2)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(Color(NSColor.windowBackgroundColor))
                        .foregroundColor(.primary)
                        .cornerRadius(5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(Color.secondary.opacity(0.4), lineWidth: 0.5)
                        )
                        .shadow(color: Color.black.opacity(0.16), radius: 4, y: 2)
                        .position(x: min(g.size.width - 48, max(48, pt.x)), y: pt.y)
                        .allowsHitTesting(false)
                        .zIndex(200)
                }
            }
            .allowsHitTesting(false)
        }
        .onChange(of: renderSignature) { _ in refreshPreview() }
        .onChange(of: previewMode) { mode in
            if mode == .compare && brushTool != .off { brushTool = .off }
            refreshPreview()
        }
        .onChange(of: brushTool) { _ in refreshPreview() }
        .onAppear { refreshPreview() }
    }

    private func showTip(_ text: String, _ point: CGPoint?) {
        hoverTipText = text
        hoverTipPoint = point
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.on.square")
                .font(.title3)
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 0) {
                Text("电商批量抠图").font(.headline)
                Text("原生桌面版 · 本地离线处理").font(.caption2).foregroundColor(.secondary)
            }
            Spacer()
            Text("\(store.items.count) 张 · 已完成 \(store.doneCount) 张")
                .font(.caption).foregroundColor(.secondary)
            Button("添加图片") { openPanel(filesOnly: true) }
            Button("打开文件夹") { openPanel(filesOnly: false) }
            Button("载入示例") { Task { await store.loadDemo() } }
            Button("重新批量抠图") { Task { await store.runBatch() } }
                .buttonStyle(.borderedProminent)
                .disabled(store.items.isEmpty || store.isRunning)
                .help("导入图片后会自动抠图；修改参数后点此重跑全部")
            Button("导出 ZIP") { Task { await store.exportZIP() } }
                .buttonStyle(.bordered)
                .disabled(store.doneCount == 0 || store.dirty || store.isRunning)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var queuePanel: some View {
        VStack(spacing: 0) {
            HStack {
                Text("导入队列").font(.subheadline.weight(.semibold))
                Spacer()
                Text("支持整文件夹").font(.caption2).foregroundColor(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(store.items) { item in
                        queueRow(item)
                    }
                }
                .padding(8)
            }
            Divider()
            HStack {
                Button("清空队列") { store.clear(); refreshPreview() }
                    .buttonStyle(.plain).font(.caption).foregroundColor(.secondary)
                Spacer()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
    }

    private func queueRow(_ item: CutoutItem) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Group {
                    if let thumb = item.thumb {
                        Image(nsImage: thumb).resizable().aspectRatio(contentMode: .fit)
                    } else {
                        Rectangle().fill(Color.secondary.opacity(0.15))
                    }
                }
                .frame(width: 40, height: 40)
                .background(Color.white)
                .cornerRadius(5)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.caption).lineLimit(1)
                    HStack(spacing: 4) {
                        Text(item.status == .failed ? item.errorMessage : (item.resultName.isEmpty ? item.status.rawValue : item.resultName))
                            .font(.caption2).foregroundColor(item.status == .failed ? .red : .secondary).lineLimit(1)
                        if let elapsed = item.elapsed {
                            Text(formatElapsed(elapsed))
                                .font(.caption2.monospacedDigit())
                                .foregroundColor(.accentColor)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text(item.status.rawValue)
                    .font(.caption2)
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(statusColor(item.status).opacity(0.14))
                    .foregroundColor(statusColor(item.status))
                    .cornerRadius(4)
            }
            .contentShape(Rectangle())
            .onTapGesture { store.selectedID = item.id }

            if item.status == .done && item.resultURL != nil {
                DownloadIconButton(action: { store.downloadItem(item) }, showTip: showTip)
            }
        }
        .padding(6)
        .background(store.selectedID == item.id ? Color.accentColor.opacity(0.12) : Color.clear)
        .cornerRadius(7)
        .contextMenu {
            if item.status == .done && item.resultURL != nil {
                Button("下载这张") { store.downloadItem(item) }
            }
            Button("移除这张") { store.removeItem(item.id) }
        }
    }

    private func statusColor(_ s: CutoutItem.Status) -> Color {
        switch s {
        case .done: return .green
        case .failed: return .red
        case .processing: return .orange
        case .waiting: return .secondary
        }
    }

    private var centerPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Picker("", selection: $previewMode) {
                    ForEach(PreviewMode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 380)
                Spacer()
                if let item = store.selectedItem {
                    HStack(spacing: 6) {
                        Text(item.name).font(.caption).foregroundColor(.secondary).lineLimit(1)
                        if let elapsed = item.elapsed {
                            Text("耗时 \(formatElapsed(elapsed))")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.accentColor)
                        }
                    }
                } else {
                    Text("选择一张图片查看效果")
                        .font(.caption).foregroundColor(.secondary)
                }
                if let item = store.selectedItem, item.resultURL != nil {
                    Button("下载这张") { store.downloadItem(item) }
                        .disabled(store.dirty)
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(Color(NSColor.windowBackgroundColor))
            Divider()
            if previewMode == .compare && brushTool == .off {
                compareView
            } else {
                GeometryReader { g in
                    ZStack {
                        if brushTool != .off || previewMode == .cutout || store.bgKind == .transparent {
                            Checkerboard()
                        } else {
                            Color(NSColor(calibratedWhite: 0.92, alpha: 1))
                        }
                        if let img = previewImage {
                            let r = imageRect(img, in: g.size)
                            Image(nsImage: img)
                                .resizable()
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                            if brushTool != .off, let item = store.selectedItem {
                                BrushCanvas(strokes: item.strokes, mode: brushTool, radius: brushRadius) { stroke in
                                    store.addStroke(stroke)
                                    refreshPreview()
                                }
                                .frame(width: r.width, height: r.height)
                                .position(x: r.midX, y: r.midY)
                            }
                        } else {
                            VStack(spacing: 6) {
                                Text("先导入一批商品图").font(.headline)
                                Text("拖到窗口任意位置，或点上方「添加图片」/「打开文件夹」")
                                    .font(.caption).foregroundColor(.secondary)
                                Text("也可点「载入示例」立即体验")
                                    .font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }
            Divider()
            HStack(spacing: 10) {
                Text("涂抹修补").font(.caption).foregroundColor(.secondary)
                Picker("", selection: $brushTool) {
                    ForEach(BrushTool.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
                HStack(spacing: 5) {
                    Text("笔刷").font(.caption).foregroundColor(.secondary)
                    Slider(value: $brushRadius, in: 0.01...0.12, step: 0.005)
                        .frame(width: 90)
                    Text("\(Int(brushRadius * 100))%").font(.caption).frame(width: 30, alignment: .trailing)
                }
                Button("撤销一笔") { store.undoStroke(); refreshPreview() }
                    .disabled(store.selectedItem?.strokes.isEmpty ?? true)
                    .font(.caption)
                Button("清空涂抹") { store.clearStrokes(); refreshPreview() }
                    .disabled(store.selectedItem?.strokes.isEmpty ?? true)
                    .font(.caption)
                Toggle("恢复避开背景色", isOn: $store.avoidBgOnRestore)
                    .font(.caption)
                    .onChange(of: store.avoidBgOnRestore) { _ in refreshPreview() }
                Spacer()
                Text(brushTool == .off ? "开启后可在透明图上涂抹修补" : "红圈擦除 / 绿圈恢复 · 仅作用于当前图片")
                    .font(.caption2).foregroundColor(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Color(NSColor.windowBackgroundColor))
            Divider()
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("抠图引擎").font(.subheadline.weight(.semibold))
                    Spacer()
                    Picker("", selection: $store.engine) {
                        ForEach(EngineKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 210)
                }
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("背景取样色").font(.caption).foregroundColor(.secondary)
                        HStack(spacing: 6) {
                            ColorPicker("", selection: Binding(
                                get: { Color(red: store.bgSampleRed / 255, green: store.bgSampleGreen / 255, blue: store.bgSampleBlue / 255) },
                                set: { c in
                                    let rgb = NSColor(c).usingColorSpace(.deviceRGB) ?? .white
                                    store.bgSampleRed = Double(rgb.redComponent) * 255
                                    store.bgSampleGreen = Double(rgb.greenComponent) * 255
                                    store.bgSampleBlue = Double(rgb.blueComponent) * 255
                                    store.autoDetectBG = false
                                    store.markDirty()
                                }
                            )).labelsHidden().frame(width: 32)
                            Button("自动检测") { store.autoDetectBG = true; store.markDirty() }
                                .font(.caption)
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("边缘容差 \(Int(store.tolerance))").font(.caption).foregroundColor(.secondary)
                        Slider(value: $store.tolerance, in: 2...60, step: 1) { _ in store.markDirty() }
                            .frame(width: 120)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("边缘羽化 \(Int(store.feather)) px").font(.caption).foregroundColor(.secondary)
                        Slider(value: $store.feather, in: 0...8, step: 0.5) { _ in store.markDirty() }
                            .frame(width: 120)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("去白边 \(Int(store.despill))%").font(.caption).foregroundColor(.secondary)
                        Slider(value: $store.despill, in: 0...100, step: 1) { _ in store.markDirty() }
                            .frame(width: 120)
                    }
                }
                Text("AI 智能分割由 macOS Vision 本地模型完成，适合复杂背景；纯色底快速适合白底/灰底商品图，容差等参数对快速引擎生效。")
                    .font(.caption2).foregroundColor(.secondary)
            }
            .padding(12)
            .background(Color(NSColor.windowBackgroundColor))
        }
    }

    private var settingsPanel: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("输出背景") {
                    Picker("", selection: $store.bgKind) {
                        ForEach(BackgroundKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: store.bgKind) { _ in store.markDirty() }
                    if store.bgKind == .solid {
                        ColorPicker("背景颜色", selection: colorBinding(\.solidColor))
                    } else if store.bgKind == .gradient {
                        HStack {
                            ColorPicker("起色", selection: colorBinding(\.gradA)).labelsHidden()
                            ColorPicker("终色", selection: colorBinding(\.gradB)).labelsHidden()
                            Text("上下渐变").font(.caption).foregroundColor(.secondary)
                        }
                    } else if store.bgKind == .image {
                        Button("选择背景图") { chooseBackgroundImage() }
                        Text(store.bgImageName).font(.caption2).foregroundColor(.secondary)
                    }
                }
                section("输出尺寸") {
                    Picker("规格预设", selection: $store.sizePreset) {
                        ForEach(SizePreset.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: store.sizePreset) { _ in store.markDirty() }
                    if store.sizePreset == .custom {
                        HStack {
                            Text("宽").font(.caption)
                            TextField("800", value: $store.customW, formatter: NumberFormatter())
                                .textFieldStyle(.roundedBorder).frame(width: 70)
                            Text("高").font(.caption)
                            TextField("800", value: $store.customH, formatter: NumberFormatter())
                                .textFieldStyle(.roundedBorder).frame(width: 70)
                        }
                        .onChange(of: store.customW) { _ in store.markDirty() }
                        .onChange(of: store.customH) { _ in store.markDirty() }
                    }
                    Picker("缩放方式", selection: $store.fit) {
                        ForEach(FitMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: store.fit) { _ in store.markDirty() }
                    HStack {
                        Text("四周留白").font(.caption)
                        Slider(value: $store.padding, in: 0...30, step: 1) { _ in store.markDirty() }
                        Text("\(Int(store.padding))%").font(.caption).frame(width: 34, alignment: .trailing)
                    }
                    Picker("对齐方式", selection: $store.align) {
                        ForEach(AlignMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: store.align) { _ in store.markDirty() }
                }
                section("导出设置") {
                    Picker("格式", selection: $store.format) {
                        ForEach(OutputFormat.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: store.format) { _ in store.markDirty() }
                    if store.format == .jpeg {
                        HStack {
                            Text("质量").font(.caption)
                            Slider(value: $store.quality, in: 50...100, step: 1) { _ in store.markDirty() }
                            Text("\(Int(store.quality))%").font(.caption).frame(width: 38, alignment: .trailing)
                        }
                    }
                    Picker("文件名", selection: $store.naming) {
                        ForEach(NamingRule.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: store.naming) { _ in store.markDirty() }
                    HStack {
                        Text("前缀").font(.caption)
                        TextField("可留空", text: $store.prefix)
                            .textFieldStyle(.roundedBorder)
                    }
                    .onChange(of: store.prefix) { _ in store.markDirty() }
                }
                Text("所有处理均在本机完成，图片不会上传。\n参数修改后点「开始批量抠图」重新生成，再导出 ZIP。")
                    .font(.caption2).foregroundColor(.secondary)
                    .padding(.bottom, 8)
            }
            .padding(14)
        }
    }

    private func colorBinding(_ key: ReferenceWritableKeyPath<BatchStore, NSColor>) -> Binding<Color> {
        Binding(
            get: { Color(nsColor: store[keyPath: key]) },
            set: { store[keyPath: key] = NSColor($0); store.markDirty() }
        )
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.subheadline.weight(.semibold))
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor))
        .cornerRadius(10)
    }

    private func openPanel(filesOnly: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = !filesOnly
        panel.message = filesOnly ? "选择多张商品图片" : "选择图片或整个文件夹"
        if panel.runModal() == .OK {
            store.addURLs(panel.urls)
        }
    }

    private func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let url = panel.url {
            store.bgImage = loadCGImage(url)
            store.bgImageName = url.lastPathComponent
            store.markDirty()
        }
    }

    private var compareView: some View {
        HStack(spacing: 0) {
            comparePane(title: "原图", image: originalImage, checkered: false)
            Divider()
            comparePane(title: "成品", image: previewImage, checkered: store.bgKind == .transparent)
        }
    }

    private func comparePane(title: String, image: NSImage?, checkered: Bool) -> some View {
        GeometryReader { g in
            ZStack(alignment: .topLeading) {
                if checkered { Checkerboard() } else { Color(NSColor(calibratedWhite: 0.92, alpha: 1)) }
                if let img = image {
                    let r = imageRect(img, in: g.size)
                    Image(nsImage: img)
                        .resizable()
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX, y: r.midY)
                }
                Text(title)
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color(NSColor.windowBackgroundColor).opacity(0.92))
                    .foregroundColor(.primary)
                    .cornerRadius(5)
                    .padding(10)
            }
        }
    }

    private func imageRect(_ img: NSImage?, in size: CGSize) -> CGRect {
        guard let img = img, img.size.width > 0, img.size.height > 0 else { return .zero }
        let pad: CGFloat = 20
        let avail = CGSize(width: max(1, size.width - pad * 2), height: max(1, size.height - pad * 2))
        let s = min(avail.width / img.size.width, avail.height / img.size.height)
        let w = img.size.width * s, h = img.size.height * s
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func refreshPreview() {
        previewTask?.cancel()
        previewTask = Task {
            guard let item = store.selectedItem else {
                await MainActor.run { previewImage = nil }
                return
            }
            let img: NSImage?
            var orig: NSImage? = nil
            if brushTool != .off {
                img = await store.cutoutPreview(for: item)
            } else {
                switch previewMode {
                case .original: img = await store.originalPreview(for: item)
                case .cutout: img = await store.cutoutPreview(for: item)
                case .result: img = await store.preview(for: item)
                case .compare:
                    orig = await store.originalPreview(for: item)
                    img = await store.preview(for: item)
                }
            }
            if !Task.isCancelled {
                await MainActor.run { originalImage = orig; previewImage = img }
            }
        }
    }
}
