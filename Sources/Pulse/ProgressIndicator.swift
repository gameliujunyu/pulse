import AppKit

/// 可配置进度组件：同一套调用支持圆环 / 进度条两种形态。
///
/// 兼容旧用法的两种方式：
///   - 直接设置 `value`（0–100）与颜色/尺寸，形态默认圆环；
///   - 或一次性传入 `ProgressStyle` 完整配置。
/// 所有绘制走同一份 `ProgressStyle.sanitized()`，保证进度计算与边界处理一致。
final class ProgressIndicator: NSView {
    var style: ProgressStyle = .default {
        didSet { applyStyle(animated: false) }
    }

    /// 旧调用兼容：读写 value 等价于修改 style.value。
    var value: Double {
        get { style.value }
        set {
            var next = style
            next.value = newValue
            setStyle(next, animated: animated)
        }
    }

    /// 进度变动是否使用动画，默认跟随 style.animation。
    var animated: Bool = true
    /// 绘制完成后回调，便于离屏导出等场景确认。
    var onDraw: (() -> Void)?

    private var displayValue: Double = 0
    private var animationTimer: Timer?

    /// 便捷构造：直接按样式尺寸创建组件。
    convenience init(style: ProgressStyle) {
        let clean = style.sanitized()
        let size = clean.shape == .ring
            ? NSSize(width: clean.size, height: clean.size)
            : NSSize(width: clean.size, height: clean.thickness)
        self.init(frame: NSRect(origin: .zero, size: size))
        self.style = clean
        applyStyle(animated: false)
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        applyStyle(animated: false)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        applyStyle(animated: false)
    }

    deinit { animationTimer?.invalidate() }

    /// 一次性应用完整样式；外部可指定是否动画过渡。
    func setStyle(_ style: ProgressStyle, animated: Bool) {
        let wasAnimated = self.animated
        self.animated = animated
        self.style = style
        self.animated = wasAnimated
    }

    /// 兼容旧用法的便捷入口：仅更新进度值。
    func setValue(_ newValue: Double, animated: Bool) {
        var next = style
        next.value = newValue
        setStyle(next, animated: animated)
    }

    private func applyStyle(animated: Bool) {
        let clean = style.sanitized()
        if clean != style { style = clean; return }
        let target = clean.value
        let duration = clean.animationDuration

        if animated, self.animated, clean.animation != .none, duration > 0,
           abs(displayValue - target) > 0.01 {
            animate(from: displayValue, to: target, style: clean)
        } else {
            animationTimer?.invalidate()
            animationTimer = nil
            displayValue = target
            needsDisplay = true
        }
    }

    private func animate(from start: Double, to end: Double, style: ProgressStyle) {
        animationTimer?.invalidate()
        let duration = max(0.01, style.animationDuration)
        let startDate = Date()
        let easing: (Double) -> Double = { t in
            switch style.animation {
            case .none: return 1
            case .linear: return t
            case .easeInOut:
                return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
            }
        }

        animationTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let elapsed = Date().timeIntervalSince(startDate)
            let progress = min(1, elapsed / duration)
            self.displayValue = start + (end - start) * easing(progress)
            self.needsDisplay = true
            if progress >= 1 {
                timer.invalidate()
                self.animationTimer = nil
                self.displayValue = end
                self.needsDisplay = true
            }
        }
    }

    override var intrinsicContentSize: NSSize {
        let clean = style.sanitized()
        switch clean.shape {
        case .ring:
            return NSSize(width: clean.size, height: clean.size)
        case .bar:
            // 进度条以 size 作为宽度，thickness 作为高度。
            return NSSize(width: clean.size, height: clean.thickness)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        ProgressRenderer.draw(style, value: displayValue, in: bounds)
        onDraw?()
    }
}

// MARK: - 静态渲染器

/// 无状态的进度绘制核心，供独立组件与菜单栏面板共用，保证两者进度计算与边界处理一致。
enum ProgressRenderer {
    /// 在指定区域内按配置绘制进度；颜色可覆盖（面板用状态色覆盖主色）。
    static func draw(_ rawStyle: ProgressStyle, value: Double, in rect: NSRect,
                     colorOverride: NSColor? = nil, textColor: NSColor? = nil) {
        let style = rawStyle.sanitized()
        // 与组件一致：统一夹紧到 0–100，NaN / inf 归零。
        let safeValue = value.isFinite
            ? min(ProgressStyle.maxValue, max(ProgressStyle.minValue, value)) : 0
        var drawStyle = style
        // 文本的百分比跟随实际传入的进度值；自定义文本保持不变。
        if style.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            drawStyle.value = safeValue
        }
        switch style.shape {
        case .ring:
            drawRing(drawStyle, value: safeValue, in: rect,
                     colorOverride: colorOverride, textColor: textColor)
        case .bar:
            drawBar(drawStyle, value: safeValue, in: rect,
                    colorOverride: colorOverride, textColor: textColor)
        }
    }

    private static func foreground(_ style: ProgressStyle, override: NSColor?) -> NSColor {
        override ?? style.primaryColor.parseHexColor() ?? .controlAccentColor
    }

    private static func background(_ style: ProgressStyle) -> NSColor {
        style.backgroundColor.parseHexColor() ?? .controlBackgroundColor
    }

    private static func drawRing(_ style: ProgressStyle, value: Double, in rect: NSRect,
                                 colorOverride: NSColor?, textColor: NSColor?) {
        let side = min(rect.width, rect.height)
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius = max(1, side / 2 - style.thickness / 2 - 1)
        let ratio = value / ProgressStyle.maxValue

        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius,
                        startAngle: 0, endAngle: 360, clockwise: true)
        track.lineWidth = style.thickness
        track.lineCapStyle = .round
        background(style).setStroke()
        track.stroke()

        if ratio > 0.0001 {
            let arc = NSBezierPath()
            arc.appendArc(withCenter: center, radius: radius,
                          startAngle: 90, endAngle: 90 - 360 * CGFloat(ratio), clockwise: true)
            arc.lineWidth = style.thickness
            arc.lineCapStyle = .round
            foreground(style, override: colorOverride).setStroke()
            arc.stroke()
        }

        if style.showsText {
            drawCenteredText(style.displayText, in: rect,
                             fontSize: max(11, side * 0.2),
                             color: textColor ?? style.textColor.parseHexColor() ?? .white)
        }
    }

    private static func drawBar(_ style: ProgressStyle, value: Double, in rect: NSRect,
                                colorOverride: NSColor?, textColor: NSColor?) {
        let ratio = value / ProgressStyle.maxValue
        let trackRect = NSRect(x: rect.minX + 1, y: rect.minY + 1,
                               width: max(0, rect.width - 2),
                               height: max(1, rect.height - 2))
        let radius = min(style.cornerRadius, trackRect.height / 2)

        let track = NSBezierPath(roundedRect: trackRect, xRadius: radius, yRadius: radius)
        background(style).setFill()
        track.fill()

        if ratio > 0.0001 {
            let fillWidth = max(radius * 2, trackRect.width * CGFloat(ratio))
            let fillRect = NSRect(x: trackRect.minX, y: trackRect.minY,
                                  width: min(fillWidth, trackRect.width),
                                  height: trackRect.height)
            let fill = NSBezierPath(roundedRect: fillRect, xRadius: radius, yRadius: radius)
            foreground(style, override: colorOverride).setFill()
            fill.fill()
        }

        if style.showsText {
            drawCenteredText(style.displayText, in: rect,
                             fontSize: max(9, min(13, rect.height * 0.55)),
                             color: textColor ?? style.textColor.parseHexColor() ?? .white)
        }
    }

    private static func drawCenteredText(_ text: String, in rect: NSRect,
                                         fontSize: CGFloat, color: NSColor) {
        guard !text.isEmpty else { return }
        let font = NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .semibold)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        let textRect = NSRect(x: rect.midX - size.width / 2,
                              y: rect.midY - size.height / 2,
                              width: size.width, height: size.height)
        (text as NSString).draw(in: textRect, withAttributes: attributes)
    }
}
