import AppKit

/// 参与视图层级时的品牌图标（设置页等需要自动布局的场合）。
/// `BrandIcon.draw` 必须发生在绘制阶段，直接调用不会出现在窗口里。
final class BrandIconView: NSView {
    private let brandID: String
    private let onDark: Bool

    init(id: String, onDark: Bool = false) {
        self.brandID = id
        self.onDark = onDark
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) 未实现") }

    override func draw(_ dirtyRect: NSRect) {
        BrandIcon.draw(id: brandID, in: bounds,
                       tint: BrandIcon.defaultTint(for: brandID, onDark: onDark))
    }
}

/// 官方品牌图标资源：Codex / Gemini / Antigravity / WorkBuddy。
/// 图形来自各产品官方标识，仅做等比缩放，不重绘、不改形。
enum BrandIcon {
    private static let lock = NSLock()
    private static var cache: [String: NSImage] = [:]

    static func image(for id: String) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[id] { return cached }
        guard let file = file(for: id),
              let url = Bundle.module.url(forResource: file.name, withExtension: file.ext),
              let image = NSImage(contentsOf: url) else { return nil }
        // SVG 的固有尺寸可能是 1em，统一到 24pt 便于等比绘制。
        if file.ext == "svg" { image.size = NSSize(width: 24, height: 24) }
        cache[id] = image
        return image
    }

    /// 深色底上的默认着色：Codex 是单色标识，其余品牌自带颜色不需要改。
    static func defaultTint(for id: String, onDark: Bool = true) -> NSColor? {
        guard id == "codex" else { return nil }
        return onDark ? NSColor.white.withAlphaComponent(0.95) : NSColor.labelColor
    }

    static func draw(id: String, in rect: NSRect, tint: NSColor? = nil) {
        guard let image = image(for: id) else {
            drawFallback(id: id, in: rect, color: tint ?? .white)
            return
        }
        let target = aspectFit(image.size, in: rect)
        let source = tint.map { tinted(image, color: $0, size: target.size) } ?? image
        source.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                    respectFlipped: true,
                    hints: [.interpolation: NSImageInterpolation.high])
    }

    /// 深色底上的单色标识（Codex）需要按前景色重新着色。
    private static func tinted(_ image: NSImage, color: NSColor, size: NSSize) -> NSImage {
        NSImage(size: size, flipped: false) { rect in
            image.draw(in: rect)
            color.setFill()
            rect.fill(using: .sourceIn)
            return true
        }
    }

    private static func aspectFit(_ size: NSSize, in rect: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return NSRect(x: rect.midX - width / 2, y: rect.midY - height / 2,
                      width: width, height: height)
    }

    private static func file(for id: String) -> (name: String, ext: String)? {
        switch id {
        case "codex": return ("codex", "svg")
        case "gemini": return ("gemini", "png")
        case "antigravity": return ("antigravity", "png")
        case "workbuddy": return ("workbuddy", "png")
        default: return nil
        }
    }

    /// 资源缺失时的兜底：显示名称首字母，避免空白。
    private static func drawFallback(id: String, in rect: NSRect, color: NSColor) {
        let letter = String(AIProviderRegistry.displayName(for: id).prefix(1)).uppercased()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: rect.height * 0.72, weight: .bold),
            .foregroundColor: color
        ]
        let size = (letter as NSString).size(withAttributes: attrs)
        (letter as NSString).draw(at: NSPoint(x: rect.midX - size.width / 2,
                                              y: rect.midY - size.height / 2),
                                  withAttributes: attrs)
    }
}
