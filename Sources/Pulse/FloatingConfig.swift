import Foundation
import AppKit

/// 悬浮窗磁吸位置。
enum DockEdge: String, Codable, CaseIterable {
    case none
    case top
    case left
    case right

    var title: String {
        switch self {
        case .none: return "不吸附"
        case .top: return "顶部"
        case .left: return "左侧"
        case .right: return "右侧"
        }
    }

    /// 未知值回退到默认，避免单个无效字段导致整份配置解码失败。
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? "none"
        self = DockEdge(rawValue: raw) ?? .none
    }
}

/// 悬浮窗层级：普通 / 悬浮 / 置顶。
enum FloatingLevel: Int, Codable, CaseIterable {
    case normal = 0
    case floating = 1
    case statusBar = 2

    var title: String {
        switch self {
        case .normal: return "普通"
        case .floating: return "悬浮"
        case .statusBar: return "置顶"
        }
    }

    var nsLevel: NSWindow.Level {
        switch self {
        case .normal: return .normal
        case .floating: return .floating
        case .statusBar: return .statusBar
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(Int.self)) ?? 1
        self = FloatingLevel(rawValue: raw) ?? .floating
    }
}

/// 悬浮窗全部可配置项。默认值保证首次启用即可用。
struct FloatingWindowConfig: Codable {
    var enabled: Bool = false
    var visible: Bool = true
    /// 简洁模式：悬浮时只显示图标 + 余量，竖向排列，占用空间最小。
    var compact: Bool = true
    var dock: DockEdge = .none
    /// 完整模式的尺寸下限；简洁模式按内容自动收缩，不受此值影响。
    var width: CGFloat = 180
    var height: CGFloat = 140
    /// nil 表示由控制器按磁吸位置或屏幕居中计算。
    var originX: CGFloat? = nil
    var originY: CGFloat? = nil
    /// 悬浮窗所在屏幕的 display ID，用于重启后回到同一块屏幕；nil 表示主屏。
    var screenID: UInt32? = nil
    var opacity: Double = 0.96
    var cornerRadius: CGFloat = 16
    var borderWidth: CGFloat = 1
    /// ARGB 十六进制，如 #33FFFFFF。
    var borderColor: String = "#33FFFFFF"
    /// 悬浮窗余量文字颜色，默认白色；可改为深色以适应浅色背景。
    var textColor: String = "#FFFFFF"
    var shadow: Bool = true
    var level: FloatingLevel = .floating

    init() {}

    /// 容错解码：缺字段或类型不符时逐项回退默认值，避免整份配置失效。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = FloatingWindowConfig()
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? def.enabled
        visible = (try? c.decodeIfPresent(Bool.self, forKey: .visible)) ?? def.visible
        compact = (try? c.decodeIfPresent(Bool.self, forKey: .compact)) ?? def.compact
        dock = (try? c.decodeIfPresent(DockEdge.self, forKey: .dock)) ?? def.dock
        width = (try? c.decodeIfPresent(CGFloat.self, forKey: .width)) ?? def.width
        height = (try? c.decodeIfPresent(CGFloat.self, forKey: .height)) ?? def.height
        originX = try? c.decodeIfPresent(CGFloat.self, forKey: .originX)
        originY = try? c.decodeIfPresent(CGFloat.self, forKey: .originY)
        screenID = try? c.decodeIfPresent(UInt32.self, forKey: .screenID)
        opacity = (try? c.decodeIfPresent(Double.self, forKey: .opacity)) ?? def.opacity
        cornerRadius = (try? c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius)) ?? def.cornerRadius
        borderWidth = (try? c.decodeIfPresent(CGFloat.self, forKey: .borderWidth)) ?? def.borderWidth
        borderColor = (try? c.decodeIfPresent(String.self, forKey: .borderColor)) ?? def.borderColor
        textColor = (try? c.decodeIfPresent(String.self, forKey: .textColor)) ?? def.textColor
        shadow = (try? c.decodeIfPresent(Bool.self, forKey: .shadow)) ?? def.shadow
        level = (try? c.decodeIfPresent(FloatingLevel.self, forKey: .level)) ?? def.level
    }

    /// 安全化：夹紧到合理范围，避免配置文件被手改后越界或崩溃。
    func sanitized(screen: NSScreen? = NSScreen.main) -> FloatingWindowConfig {
        var result = self
        // 多屏环境下用所有屏幕中最大的可见区域作为上限，避免副屏配置被主屏夹紧。
        let widest = NSScreen.screens
            .map(\.visibleFrame)
            .max(by: { $0.width * $0.height < $1.width * $1.height })
        let visible = widest ?? screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let minSide: CGFloat = 120
        let maxW = max(minSide, visible.width - 24)
        let maxH = max(minSide, visible.height - 24)
        result.width = min(max(width, minSide), maxW)
        result.height = min(max(height, minSide), maxH)
        result.opacity = min(max(opacity, 0.2), 1.0)
        result.cornerRadius = min(max(cornerRadius, 0), min(result.width, result.height) / 2)
        result.borderWidth = min(max(borderWidth, 0), 8)
        if FloatingWindowConfig.color(from: result.borderColor) == nil {
            result.borderColor = "#33FFFFFF"
        }
        if FloatingWindowConfig.color(from: result.textColor) == nil {
            result.textColor = "#FFFFFF"
        }
        return result
    }

    static func color(from hex: String) -> NSColor? {
        var text = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6 || text.count == 8 else { return nil }
        var value: UInt64 = 0
        guard Scanner(string: text).scanHexInt64(&value) else { return nil }
        let a, r, g, b: CGFloat
        if text.count == 8 {
            a = CGFloat((value >> 24) & 0xFF) / 255
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
        } else {
            a = 1
            r = CGFloat((value >> 16) & 0xFF) / 255
            g = CGFloat((value >> 8) & 0xFF) / 255
            b = CGFloat(value & 0xFF) / 255
        }
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }
}

/// 悬浮窗配置持久化：~/.config/pulse/floating.json
final class FloatingConfigStore {
    static let shared = FloatingConfigStore()

    let fileURL: URL
    private(set) var config: FloatingWindowConfig
    private let lock = NSLock()

    init() {
        let directory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pulse", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("floating.json")
        config = Self.read(from: fileURL) ?? FloatingWindowConfig()
    }

    func save(_ config: FloatingWindowConfig) {
        lock.lock()
        defer { lock.unlock() }
        self.config = config
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func read(from url: URL) -> FloatingWindowConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FloatingWindowConfig.self, from: data)
    }
}
