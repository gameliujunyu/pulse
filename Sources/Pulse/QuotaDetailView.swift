import AppKit

/// 悬浮余量旁弹出的额度明细：逐项列出该 AI 的所有额度窗口。
final class QuotaDetailView: NSView {
    private(set) var providerID: String = ""
    private(set) var providerName: String = ""
    private var segments: [QuotaSegment] = []
    private var overall: Double = 0
    /// 采集失败的说明文案；有明细时不展示。
    private var note: String = ""

    private let padX: CGFloat = 12
    private let padY: CGFloat = 11
    private let panelWidth: CGFloat = 184
    private let headerHeight: CGFloat = 24
    private let valueWidth: CGFloat = 62

    override var isFlipped: Bool { true }

    func update(providerID: String, name: String, segments: [QuotaSegment],
                overall: Double, note: String = "") {
        self.providerID = providerID
        self.providerName = name
        self.segments = segments
        self.overall = overall
        self.note = segments.isEmpty ? note : ""
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    override var intrinsicContentSize: NSSize {
        let rows = max(1, segments.count)
        let rowHeight = self.rowHeight
        let height = padY * 2 + headerHeight + 6 + CGFloat(rows) * rowHeight
        return NSSize(width: panelWidth, height: height)
    }

    private var rowHeight: CGFloat {
        segments.contains { $0.resetAt != nil || ($0.balanceText != nil && $0.note != nil) } ? 31 : 24
    }

    /// 标题右侧：有绝对余额（WorkBuddy 积分）时显示余额，否则显示 5 小时余量百分比。
    private var headerValueText: String {
        if let balance = segments.compactMap(\.balanceText).first { return balance }
        return valueText(overall)
    }

    override func draw(_ dirtyRect: NSRect) {
        let card = bounds.insetBy(dx: 0.5, dy: 0.5)
        NSColor(calibratedRed: 0.10, green: 0.10, blue: 0.12, alpha: 0.985).setFill()
        let path = NSBezierPath(roundedRect: card, xRadius: 11, yRadius: 11)
        path.fill()
        NSColor.white.withAlphaComponent(0.09).setStroke()
        path.lineWidth = 1
        path.stroke()

        let width = bounds.width
        // 标题：官方图标 + 名称 + 外部口径余量（5 小时窗口）
        BrandIcon.draw(id: providerID, in: NSRect(x: padX, y: padY, width: 16, height: 16),
                       tint: BrandIcon.defaultTint(for: providerID))
        drawText(providerName,
                 rect: NSRect(x: padX + 22, y: padY + 1, width: width - padX * 2 - 22 - 42, height: 15),
                 font: .systemFont(ofSize: 11.5, weight: .semibold), color: ink)
        drawText(headerValueText,
                 rect: NSRect(x: width - padX - 62, y: padY + 1, width: 62, height: 15),
                 font: .monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                 color: Self.signal(overall), alignment: .right)

        NSColor.white.withAlphaComponent(0.08).setFill()
        NSBezierPath(rect: NSRect(x: padX, y: padY + headerHeight + 2,
                                  width: width - padX * 2, height: 1)).fill()

        var y = padY + headerHeight + 9
        if segments.isEmpty {
            drawText(note.isEmpty ? "暂无额度数据" : note,
                     rect: NSRect(x: padX, y: y, width: width - padX * 2, height: 16),
                     font: .systemFont(ofSize: 10), color: inkFaint, alignment: .center)
            return
        }

        for segment in segments {
            let rowHeight = self.rowHeight
            drawText(Self.shortName(segment.name),
                     rect: NSRect(x: padX, y: y + 1, width: width - padX * 2 - valueWidth, height: 15),
                     font: .systemFont(ofSize: 10.5, weight: .medium), color: ink.opacity(0.86))
            drawText(segment.balanceText ?? valueText(segment.remainingPercent),
                     rect: NSRect(x: width - padX - valueWidth, y: y,
                                  width: valueWidth, height: 15),
                     font: .monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold),
                     color: Self.signal(segment.remainingPercent), alignment: .right)
            if let reset = segment.resetAt {
                drawText(Self.resetText(reset),
                         rect: NSRect(x: padX, y: y + 15, width: width - padX * 2 - valueWidth, height: 13),
                         font: .systemFont(ofSize: 8.5), color: inkFaint)
            } else if segment.balanceText != nil, let note = segment.note {
                // 精确到小数的余额放在第二行，面板里只显示取整后的数字。
                drawText(note,
                         rect: NSRect(x: padX, y: y + 15, width: width - padX * 2 - valueWidth, height: 13),
                         font: .systemFont(ofSize: 8.5), color: inkFaint)
            }
            y += rowHeight
        }
    }

    private func valueText(_ percent: Double) -> String {
        guard percent.isFinite, percent >= 0 else { return "—" }
        return "\(Int(min(100, percent).rounded()))%"
    }

    /// 与菜单栏面板保持一致：5 小时显示 5h，周显示 w。
    private static func shortName(_ name: String) -> String {
        if name.contains("5") || name.contains("小时") || name.lowercased().contains("hour") {
            return "5h"
        }
        if name.contains("周") || name.lowercased().contains("week") {
            return "w"
        }
        if name.localizedCaseInsensitiveContains("pro") { return "Pro" }
        if name.localizedCaseInsensitiveContains("flash") { return "Flash" }
        return name
    }

    private func drawText(_ text: String, rect: NSRect, font: NSFont,
                          color: NSColor, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        (text as NSString).draw(in: rect, withAttributes: [
            .font: font, .foregroundColor: color, .paragraphStyle: style
        ])
    }

    private static func resetText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        if Calendar.current.isDateInToday(date) {
            formatter.dateFormat = "HH:mm 重置"
        } else {
            formatter.dateFormat = "M月d日 HH:mm 重置"
        }
        return formatter.string(from: date)
    }

    private static func signal(_ percent: Double) -> NSColor {
        guard percent.isFinite, percent >= 0 else { return .secondaryLabelColor }
        if percent < 20 { return .systemRed }
        if percent < 50 { return .systemOrange }
        return .systemGreen
    }

    private let ink = NSColor.white.withAlphaComponent(0.94)
    private let inkFaint = NSColor.white.withAlphaComponent(0.40)
}

private extension NSColor {
    func opacity(_ value: CGFloat) -> NSColor {
        withAlphaComponent(value)
    }
}
