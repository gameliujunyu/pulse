import AppKit

/// 悬浮窗简洁模式：官方图标 + 余量，竖向排列，宽度压到最小。
/// 鼠标悬停某一行时通过 `onHoverRow` 通知宿主展示额度明细。
final class FloatingCompactView: NSView {
    var snapshot: Snapshot? {
        didSet {
            invalidateIntrinsicContentSize()
            needsDisplay = true
            clearHover()
        }
    }

    /// (行号, 该行在视图内的矩形)；行号为 nil 表示移出。
    var onHoverRow: ((Int?, NSRect) -> Void)?

    /// 余量文字颜色，由悬浮窗配置驱动；默认白色，可改成深色适配浅色背景。
    var textColor: NSColor = .white {
        didSet { needsDisplay = true }
    }

    /// 每行高度（含行间距）。
    private let rowHeight: CGFloat = 24
    private let padX: CGFloat = 8
    private let padY: CGFloat = 8
    private let iconSide: CGFloat = 16
    private let iconGap: CGFloat = 5
    private let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
    /// 容纳「100%」的最小宽度；有绝对余额（积分）时按最长的一行自动加宽。
    private var valueWidth: CGFloat {
        let widest = rows.map { ($0.displayText as NSString).size(withAttributes: [.font: valueFont]).width }
            .max() ?? 0
        return max(32, ceil(widest) + 1)
    }

    private var hoveredRow: Int?
    /// 最近一次通知宿主的行（行号 + 行矩形），用于去重。
    private var lastEmit: (index: Int, rect: NSRect)?

    /// 从上往下排列，绘制坐标更直观。
    override var isFlipped: Bool { true }

    override var intrinsicContentSize: NSSize {
        NSSize(width: padX * 2 + iconSide + iconGap + valueWidth,
               height: padY * 2 + CGFloat(max(1, rows.count)) * rowHeight)
    }

    private struct Row {
        let id: String
        let percent: Double
        /// WorkBuddy 等按积分计量的服务直接用余额文字，不显示百分比。
        let balance: String?

        var displayText: String {
            if let balance { return balance }
            guard percent.isFinite, percent >= 0 else { return "—" }
            return "\(Int(min(100, percent).rounded()))%"
        }
    }

    private var rows: [Row] {
        guard let snapshot else { return [] }
        return snapshot.aiProviders.map { state in
            Row(id: state.provider.id,
                percent: state.remainingPercent,
                balance: state.segments.compactMap(\.balanceText).first)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil
        ))
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        updateHover(rowIndex(at: point))
    }

    override func mouseExited(with event: NSEvent) {
        updateHover(nil)
    }

    /// 宿主轮询鼠标位置时调用（追踪区在非激活浮窗上不总是收到 mouseMoved）。
    func updateHover(at point: NSPoint) {
        updateHover(rowIndex(at: point))
    }

    private func rowIndex(at point: NSPoint) -> Int? {
        let list = rows
        guard !list.isEmpty, point.x >= 0, point.x <= bounds.width else { return nil }
        let index = Int((point.y - padY) / rowHeight)
        guard index >= 0, index < list.count else { return nil }
        return index
    }

    private func updateHover(_ index: Int?) {
        guard let index, rows.indices.contains(index) else {
            if hoveredRow != nil {
                hoveredRow = nil
                needsDisplay = true
            }
            if lastEmit != nil {
                lastEmit = nil
                onHoverRow?(nil, .zero)
            }
            return
        }
        if hoveredRow != index {
            hoveredRow = index
            needsDisplay = true
        }
        let rect = NSRect(x: 0, y: padY + CGFloat(index) * rowHeight,
                          width: bounds.width, height: rowHeight)
        // 行号或行的位置变化（窗口缩放、换屏）时重新通知，避免明细错位。
        if lastEmit?.index != index || lastEmit?.rect != rect {
            lastEmit = (index, rect)
            onHoverRow?(index, rect)
        }
    }

    private func clearHover() {
        guard hoveredRow != nil || lastEmit != nil else { return }
        hoveredRow = nil
        lastEmit = nil
        onHoverRow?(nil, .zero)
    }

    override func draw(_ dirtyRect: NSRect) {
        let list = rows
        guard !list.isEmpty else {
            drawText("—", rect: NSRect(x: 0, y: padY, width: bounds.width, height: 16),
                     font: .systemFont(ofSize: 11), color: textColor, alignment: .center)
            return
        }

        let width = intrinsicContentSize.width
        for (index, row) in list.enumerated() {
            let top = padY + CGFloat(index) * rowHeight
            let midY = top + rowHeight / 2
            let rowRect = NSRect(x: 2, y: top, width: width - 4, height: rowHeight)

            if index == hoveredRow {
                NSColor.white.withAlphaComponent(0.07).setFill()
                NSBezierPath(roundedRect: rowRect, xRadius: 6, yRadius: 6).fill()
            }

            // 官方品牌图标：WorkBuddy 自带圆角容器，其余为深色底上的标识。
            let iconRect = NSRect(x: padX, y: midY - iconSide / 2,
                                  width: iconSide, height: iconSide)
            drawBrandIcon(id: row.id, in: iconRect)

            // 余量：颜色由用户设置，默认白色；有余额（积分）时直接显示数字。
            drawText(row.displayText,
                     rect: NSRect(x: width - padX - valueWidth, y: midY - 8,
                                  width: valueWidth, height: 16),
                     font: valueFont,
                     color: textColor, alignment: .right)
        }
    }

    private func drawBrandIcon(id: String, in rect: NSRect) {
        if id == "workbuddy" {
            // 官方符号本身即青绿色圆角容器，直接铺满格子。
            BrandIcon.draw(id: id, in: rect)
            return
        }
        NSColor.white.withAlphaComponent(0.08).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        let inset: CGFloat = id == "codex" ? 3.4 : 2.4
        BrandIcon.draw(id: id, in: rect.insetBy(dx: inset, dy: inset),
                       tint: id == "codex" ? NSColor.white.withAlphaComponent(0.92) : nil)
    }

    private func drawText(_ text: String, rect: NSRect, font: NSFont,
                          color: NSColor, alignment: NSTextAlignment) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ]
        (text as NSString).draw(in: rect, withAttributes: attributes)
    }
}
