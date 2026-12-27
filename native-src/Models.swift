import Foundation
import AppKit

enum EngineKind: String, CaseIterable, Identifiable {
    case auto = "AI 智能（自动回退）"
    case ai = "AI 智能分割"
    case solid = "纯色底快速"
    var id: String { rawValue }
}

enum BackgroundKind: String, CaseIterable, Identifiable {
    case transparent = "透明"
    case solid = "纯色"
    case gradient = "渐变"
    case image = "自定义背景图"
    var id: String { rawValue }
}

enum SizePreset: String, CaseIterable, Identifiable {
    case original = "保持原尺寸（仅换背景）"
    case p800 = "淘宝主图 800×800"
    case p750 = "拼多多主图 750×750"
    case p750x1000 = "详情页 750×1000"
    case p1080 = "抖音商城 1080×1080"
    case p1080x1440 = "小红书 1080×1440"
    case p2000 = "亚马逊 2000×2000"
    case custom = "自定义尺寸"
    var id: String { rawValue }
    var size: (Int, Int)? {
        switch self {
        case .p800: return (800, 800)
        case .p750: return (750, 750)
        case .p750x1000: return (750, 1000)
        case .p1080: return (1080, 1080)
        case .p1080x1440: return (1080, 1440)
        case .p2000: return (2000, 2000)
        default: return nil
        }
    }
}

enum FitMode: String, CaseIterable, Identifiable {
    case contain = "适应留白"
    case cover = "裁切铺满"
    case stretch = "拉伸填满"
    var id: String { rawValue }
}

enum AlignMode: String, CaseIterable, Identifiable {
    case center = "居中"
    case top = "顶部对齐"
    case bottom = "底部对齐"
    var id: String { rawValue }
}

enum OutputFormat: String, CaseIterable, Identifiable {
    case png = "PNG（无损/透明）"
    case jpeg = "JPG（体积小）"
    var id: String { rawValue }
    var ext: String { self == .png ? "png" : "jpg" }
}

enum NamingRule: String, CaseIterable, Identifiable {
    case cutout = "原名 + _cutout"
    case size = "原名 + _宽x高"
    case plain = "仅原名"
    var id: String { rawValue }
}

enum PreviewMode: String, CaseIterable, Identifiable {
    case result = "成品预览"
    case cutout = "透明抠图"
    case original = "原图"
    case compare = "对比"
    var id: String { rawValue }
}

enum BrushTool: String, CaseIterable, Identifiable {
    case off = "关闭涂抹"
    case erase = "擦除多余"
    case restore = "恢复主体"
    var id: String { rawValue }
}

struct BrushStroke: Equatable {
    let mode: BrushTool
    let radius: CGFloat
    var points: [CGPoint]
}

final class CutoutItem: Identifiable, ObservableObject {
    enum Status: String {
        case waiting = "待处理"
        case processing = "处理中"
        case done = "已完成"
        case failed = "失败"
    }
    let id = UUID()
    let url: URL
    let name: String
    var thumb: NSImage?
    @Published var status: Status = .waiting
    @Published var errorMessage: String = ""
    @Published var resultURL: URL?
    @Published var resultName: String = ""
    @Published var elapsed: TimeInterval?
    @Published var strokes: [BrushStroke] = []

    init(url: URL) {
        self.url = url
        self.name = url.lastPathComponent
    }
}
