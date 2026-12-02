import AppKit

final class MetricPanelView: NSView {
    var snapshot: Snapshot? {
        didSet {
            syncFrame()
            needsDisplay = true
            // 菜单开着时数据回来，Tracking 模式下不会自动跑绘制循环，主动刷一次。
            if window != nil { displayIfNeeded() }
        }
    }
    var refreshInterval: TimeInterval = 3 {
        didSet { needsDisplay = true }
    }
    /// 右上角刷新图标：立刻重新采集一次。
    var onRefresh: (() -> Void)?
    /// 右上角齿轮：打开设置。
    var onSettings: (() -> Void)?
    /// 右上角电源：退出应用。
    var onQuit: (() -> Void)?
    /// 悬浮窗模式下由宿主卡片负责背景，面板自身不重复绘制。
    var drawsBackground: Bool = true {
        didSet { updateLayerStyle(); needsDisplay = true }
    }
    /// 悬浮窗圆角由配置驱动；菜单栏面板保持默认 16。
    var cornerRadius: CGFloat = 16 {
        didSet { updateLayerStyle(); needsDisplay = true }
    }
    /// 进度展示样式（圆环 / 进度条及其外观）；缺省使用持久化配置，保持旧调用兼容。
    var progressStyle: ProgressStyle = ProgressStyleStore.shared.style {
        didSet {
            syncFrame()
            needsDisplay = true
        }
    }

    private let pad: CGFloat = 16
    private let headerHeight: CGFloat = 38
    /// 底部只保留 12pt 内边距，不再显示分隔线和说明文字。
    private let footerHeight: CGFloat = 12
    private let ringSize: CGFloat = 96
    private let ringWidth: CGFloat = 6
    private let cellWidth: CGFloat = 142
    /// 格子内可用宽度：右侧留出 8pt 作为列间呼吸区，避免相邻卡片挤在一起。
    private var contentWidth: CGFloat { cellWidth - 12 }
    private let baseCellHeight: CGFloat = 150
    private let gapY: CGFloat = 4
    private let maxColumns = 3
    private var columns: Int { max(1, min(maxColumns, items.count)) }
    private var panelWidth: CGFloat { CGFloat(columns) * cellWidth + pad * 2 }
    /// 菜单打开期间暂存的目标尺寸，等菜单关闭后再应用。
    private var pendingFrameSize: NSSize?

    /// 面板尺寸变化回调：popover 需要同步自身的 contentSize。
    var onSizeChange: ((NSSize) -> Void)?

    /// 面板右上角的三个无边框图标按钮：刷新、设置、退出。
    private lazy var refreshButton = makeHeaderButton(symbol: "arrow.clockwise",
                                                      tip: "立即刷新",
                                                      action: #selector(refreshTapped))
    private lazy var settingsButton = makeHeaderButton(symbol: "gearshape",
                                                       tip: "设置",
                                                       action: #selector(settingsTapped))
    private lazy var quitButton = makeHeaderButton(symbol: "power",
                                                   tip: "退出 \(AppBrand.displayName)",
                                                   action: #selector(quitTapped))

    private func makeHeaderButton(symbol: String, tip: String, action: Selector) -> NSButton {
        let button = NSButton()
        button.isBordered = false
        button.imagePosition = .imageOnly
        let config = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tip)?
            .withSymbolConfiguration(config)
        button.contentTintColor = NSColor.white.withAlphaComponent(0.62)
        button.toolTip = tip
        button.target = self
        button.action = action
        button.refusesFirstResponder = true
        return button
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // 菜单里的自定义视图走 layer 更容易保住内容，避免打开瞬间是一片空白。
        wantsLayer = true
        updateLayerStyle()
        addSubview(refreshButton)
        addSubview(settingsButton)
        addSubview(quitButton)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidEndTracking(_:)),
                                               name: NSMenu.didEndTrackingNotification, object: nil)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        updateLayerStyle()
        addSubview(refreshButton)
        addSubview(settingsButton)
        addSubview(quitButton)
        NotificationCenter.default.addObserver(self, selector: #selector(menuDidEndTracking(_:)),
                                               name: NSMenu.didEndTrackingNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    /// 给 layer 也铺一层同色底：万一菜单没跑到 draw，也不至于是刺眼的白块。
    private func updateLayerStyle() {
        guard let layer else { return }
        layer.backgroundColor = drawsBackground ? Token.canvas.cgColor : NSColor.clear.cgColor
        layer.cornerRadius = drawsBackground ? cornerRadius : 0
        layer.masksToBounds = drawsBackground
    }

    @objc private func refreshTapped() {
        onRefresh?()
    }

    @objc private func settingsTapped() {
        onSettings?()
    }

    @objc private func quitTapped() {
        onQuit?()
    }

    /// 兜底命中：菜单里的按钮若没吃到事件，面板自己也能响应图标区域。
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if refreshButton.frame.contains(point) {
            refreshTapped()
            return
        }
        if settingsButton.frame.contains(point) {
            settingsTapped()
            return
        }
        if quitButton.frame.contains(point) {
            quitTapped()
            return
        }
        super.mouseDown(with: event)
    }

    // MARK: - Design tokens

    /// 颜色只回答一个问题：健康与否。高饱和绿 → 琥珀 → 红，与深色胶囊对比。
    private enum Level: Int, Comparable {
        case healthy = 0
        case caution = 1
        case alert = 2

        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private enum Token {
        static func signal(_ level: Level) -> NSColor {
            switch level {
            case .healthy: return .systemGreen
            case .caution: return .systemOrange
            case .alert: return .systemRed
            }
        }

        /// 深色材质：参考 rail 的近黑胶囊，固定不随系统浅色模式变化
        static let canvas = NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
        static let ink = NSColor.white
        static let inkMuted = NSColor.white.withAlphaComponent(0.62)
        static let inkFaint = NSColor.white.withAlphaComponent(0.42)
        static let track = NSColor.white.withAlphaComponent(0.14)
        static let rule = NSColor.white.withAlphaComponent(0.12)
    }

    private static func remainingLevel(_ percent: Double) -> Level {
        if percent < 20 { return .alert }
        if percent < 50 { return .caution }
        return .healthy
    }

    private struct RingItem {
        let id: String
        let name: String
        let percent: Double
        /// 自动采集到的各项额度窗口（5 小时 / 周 / …）。
        let segments: [QuotaSegment]
        /// 数据是否来自过期快照：过期时数字变暗，并加「旧」标记。
        let isStale: Bool

        /// 采集失败时用 -1 表示「未知」，界面显示「—」而不是假数据。
        var hasValue: Bool { percent.isFinite && percent >= 0 }
        var level: Level {
            hasValue ? MetricPanelView.remainingLevel(percent) : .healthy
        }
        /// 有绝对余额（WorkBuddy 积分）时优先显示余额，不显示百分比。
        var balanceText: String? {
            segments.compactMap(\.balanceText).first
        }
        var valueText: String {
            guard hasValue else { return "—" }
            if let balance = balanceText { return balance }
            return "\(Int(min(100, percent).rounded()))%"
        }
        var color: NSColor {
            guard hasValue else { return Token.inkFaint }
            return isStale ? Token.inkMuted : Token.signal(level)
        }
    }

    private var items: [RingItem] {
        guard let s = snapshot else { return [] }
        // 当前激活的 AI 固定在首位，切换后立即可见；其余保持配置顺序。
        let ordered = s.aiProviders.sorted { lhs, rhs in
            if lhs.provider.id == s.activeProviderID { return true }
            if rhs.provider.id == s.activeProviderID { return false }
            return false
        }
        return ordered.map { state in
            RingItem(id: state.provider.id,
                     name: state.provider.name,
                     percent: state.remainingPercent,
                     segments: state.segments,
                     isStale: Self.isStale(state))
        }
    }

    /// 数据超过 30 分钟未更新就视为过期：界面加「旧」标记，提醒用户去刷新。
    private static func isStale(_ state: AIProviderState) -> Bool {
        guard let date = state.dataDate else { return false }
        return Date().timeIntervalSince(date) > 30 * 60
    }

    /// 进度条模式更扁平，格子高度随之收紧（名称行 + 横条 + 最多两行额度明细）。
    private var cellHeight: CGFloat {
        progressStyle.sanitized().shape == .bar ? 68 : baseCellHeight
    }

    /// 同一行内按最高的格子对齐，避免相邻 AI 配置数量不同时错位。
    private var rowHeights: [CGFloat] {
        guard !items.isEmpty else { return [] }
        let rowCount = Int(ceil(Double(items.count) / Double(columns)))
        return Array(repeating: cellHeight, count: rowCount)
    }

    private var panelHeight: CGFloat {
        // 顶部网格有 8pt 留白，计入总高度，避免内容压到底部分隔线。
        headerHeight + 8
            + rowHeights.reduce(0, +)
            + CGFloat(max(0, rowHeights.count - 1)) * gapY
            + footerHeight
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: panelWidth, height: panelHeight)
    }

    private func syncFrame() {
        let size = NSSize(width: panelWidth, height: panelHeight)
        if frame.size != size {
            // popover 会把视图尺寸拉回 contentSize，这里同步通知宿主，避免被裁切。
            setFrameSize(size)
            onSizeChange?(size)
        }
        // 右上角三个图标，垂直居中于标题栏。
        let side: CGFloat = 22
        let gap: CGFloat = 2
        let buttonY = panelHeight - 30
        quitButton.frame = NSRect(x: panelWidth - pad - side, y: buttonY, width: side, height: side)
        settingsButton.frame = NSRect(x: panelWidth - pad - side * 2 - gap, y: buttonY,
                                      width: side, height: side)
        refreshButton.frame = NSRect(x: panelWidth - pad - side * 3 - gap * 2, y: buttonY,
                                     width: side, height: side)
        invalidateIntrinsicContentSize()
    }

    /// 菜单关闭后把攒下的尺寸补上，下次打开就是完整布局。
    @objc private func menuDidEndTracking(_ note: Notification) {
        guard let size = pendingFrameSize else { return }
        pendingFrameSize = nil
        setFrameSize(size)
        needsDisplay = true
    }

    /// 菜单弹出前强制完成布局和绘制。
    /// NSMenu 的自定义 view 在 tracking 模式下不会自动跑绘制循环，首次打开常常是空白。
    func prepareForMenuPresentation() {
        if ProcessInfo.processInfo.environment["PULSE_PANEL_DEBUG"] == "1" {
            print("PANEL prepareForMenu frame=\(frame) pending=\(String(describing: pendingFrameSize))")
        }
        if let size = pendingFrameSize {
            pendingFrameSize = nil
            setFrameSize(size)
        }
        layoutSubtreeIfNeeded()
        updateLayerStyle()
        display()
        // layer 托管时再刷一次内容，菜单复用的空图层也能立刻有画面。
        layer?.display()
    }

    override func draw(_ dirtyRect: NSRect) {
        if ProcessInfo.processInfo.environment["PULSE_PANEL_DEBUG"] == "1" {
            print("PANEL draw bounds=\(bounds) items=\(items.count) "
                  + "hidden=\(isHidden) alpha=\(alphaValue)")
        }
        if drawsBackground {
            Token.canvas.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
        }

        let h = bounds.height

        // 全局健康灯：所有有数据的 AI 里最紧张的那一个
        let worst = items.filter(\.hasValue).map(\.level).max() ?? .healthy
        Token.signal(worst).setFill()
        NSBezierPath(ovalIn: NSRect(x: pad, y: h - 25, width: 7, height: 7)).fill()

        let brandText = AppBrand.displayName
        drawText(brandText,
                 rect: NSRect(x: pad + 14, y: h - 28, width: 66, height: 18),
                 font: .boldSystemFont(ofSize: 11), color: Token.ink, kern: 0.4)

        // 更新时间跟在标题后面，右侧整块留给刷新 / 设置 / 退出三个图标。
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let timeText = snapshot.map { "更新于 " + formatter.string(from: $0.date) } ?? "等待数据"
        drawText(timeText,
                 rect: NSRect(x: pad + 84, y: h - 26, width: 160, height: 16),
                 font: .systemFont(ofSize: 9.5), color: Token.inkFaint, alignment: .left)
        drawSeparator(at: h - headerHeight)

        let gridTop = h - headerHeight - 8
        var rowTops: [CGFloat] = []
        var nextTop = gridTop
        for height in rowHeights {
            rowTops.append(nextTop)
            nextTop -= height + gapY
        }
        let isBar = progressStyle.sanitized().shape == .bar
        for (index, item) in items.enumerated() {
            let column = index % columns
            let row = index / columns
            let cellX = pad + CGFloat(column) * cellWidth
            let cellTop = rowTops[row]
            if isBar {
                drawBarCell(item, cellX: cellX, cellTop: cellTop)
            } else {
                drawRingCell(item, cellX: cellX, cellTop: cellTop)
            }
        }
    }

    // MARK: - 单元格（圆环 / 横条两种形态）

    /// 圆环形态：环内嵌百分比，环下方是「图标 + 名称」，再往下是额度明细。
    private func drawRingCell(_ item: RingItem, cellX: CGFloat, cellTop: CGFloat) {
        let style = progressStyle.sanitized()
        let side = min(ringSize, style.size)
        let ringRect = NSRect(x: cellX + (cellWidth - side) / 2,
                              y: cellTop - side, width: side, height: side)
        var ringStyle = style
        // 有数据时用渲染器按实际进度生成文本：默认百分比，有绝对余额时显示余额。
        ringStyle.text = item.hasValue ? (item.balanceText ?? "") : "—"
        ringStyle.showsText = true
        ProgressRenderer.draw(ringStyle, value: item.percent, in: ringRect,
                              colorOverride: item.color, textColor: Token.ink)

        let nameY = ringRect.minY - 20
        // 官方图标 + 名称整体居中，图标承担身份识别，不再用圆点。
        let nameFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let nameWidth = (item.name as NSString).size(withAttributes: [.font: nameFont]).width
        let groupWidth = 14 + 4 + nameWidth
        let groupX = cellX + (cellWidth - groupWidth) / 2
        BrandIcon.draw(id: item.id, in: NSRect(x: groupX, y: nameY + 1, width: 14, height: 14),
                       tint: BrandIcon.defaultTint(for: item.id))
        drawText(item.name,
                 rect: NSRect(x: groupX + 18, y: nameY, width: nameWidth + 2, height: 16),
                 font: nameFont, color: Token.ink, alignment: .left)

        drawSegments(item.segments, cellX: cellX, top: nameY - 16, spacing: 13)
    }

    /// 横条形态：只显示 5h / w 两条额度条。
    /// 原先的「主进度条」用的是 5 小时余量，和下方 5h 条完全重复，已移除；
    /// 这样百分比也只有一处来源，刷新后不会再出现两个数字对不上的情况。
    private func drawBarCell(_ item: RingItem, cellX: CGFloat, cellTop: CGFloat) {
        let nameFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let nameY = cellTop - 16

        BrandIcon.draw(id: item.id, in: NSRect(x: cellX + 2, y: nameY + 1.5,
                                               width: 13, height: 13),
                       tint: BrandIcon.defaultTint(for: item.id))
        drawText(item.name,
                 rect: NSRect(x: cellX + 19, y: nameY,
                              width: contentWidth - 21, height: 15),
                 font: nameFont, color: Token.ink, alignment: .left)

        // 过期快照在名称末尾加「旧」，避免旧数字被当成实时余量。
        if item.isStale {
            let nameWidth = (item.name as NSString).size(withAttributes: [.font: nameFont]).width
            drawText("旧",
                     rect: NSRect(x: cellX + 21 + nameWidth + 3, y: nameY + 1,
                                  width: 16, height: 13),
                     font: .systemFont(ofSize: 9, weight: .semibold),
                     color: .systemOrange, alignment: .left)
        }

        drawSegments(item.segments, cellX: cellX, top: nameY - 14, spacing: 13)
    }

    /// 额度窗口缩写：5 小时 → 5h，周 → w，避免面板里出现长串中文。
    private static func shortSegmentName(_ name: String) -> String {
        if isFiveHourName(name) { return "5h" }
        if isWeeklyName(name) { return "w" }
        if name.localizedCaseInsensitiveContains("pro") { return "Pro" }
        if name.localizedCaseInsensitiveContains("flash") { return "Flash" }
        return String(name.prefix(4))
    }

    private static func isFiveHourName(_ name: String) -> Bool {
        name.contains("5") || name.contains("小时") || name.lowercased().contains("hour")
    }

    private static func isWeeklyName(_ name: String) -> Bool {
        name.contains("周") || name.lowercased().contains("week")
    }

    /// 5h 固定排在 w 前面，其他模型额度排后面。
    private static func segmentRank(_ name: String) -> Int {
        if isFiveHourName(name) { return 0 }
        if isWeeklyName(name) { return 1 }
        return 2
    }

    /// 按展示名去重：多个来源同时给出「5 小时」时只保留一条。
    private static func segmentKey(_ name: String) -> String {
        if isFiveHourName(name) { return "5h" }
        if isWeeklyName(name) { return "w" }
        return shortSegmentName(name)
    }

    /// 最多两条迷你进度条：第一条 5h，第二条 w，各自显示自己的余量百分比。
    private func drawSegments(_ segments: [QuotaSegment], cellX: CGFloat,
                              top: CGFloat, spacing: CGFloat) {
        var seen = Set<String>()
        let ordered = segments.filter { $0.remainingPercent.isFinite }
            .sorted { lhs, rhs in
                let lRank = Self.segmentRank(lhs.name)
                let rRank = Self.segmentRank(rhs.name)
                if lRank != rRank { return lRank < rRank }
                // 同类窗口保留余量更紧张的一条，避免同一口径出现两个数字。
                return lhs.remainingPercent < rhs.remainingPercent
            }
            .filter { seen.insert(Self.segmentKey($0.name)).inserted }
        let list = Array(ordered.prefix(2))
        guard !list.isEmpty else {
            drawText("暂无额度", rect: NSRect(x: cellX + 2, y: top, width: contentWidth - 3,
                                             height: 13),
                     font: .systemFont(ofSize: 9.5), color: Token.inkFaint, alignment: .center)
            return
        }

        let hasBalance = list.contains { $0.balanceText != nil }
        let labelWidth: CGFloat = 30
        // 余额（如「2,587」）比百分比长，右侧数字列相应加宽，进度条仍保留填充比例。
        let valueWidth: CGFloat = hasBalance ? 44 : 34
        let barX = cellX + 2 + labelWidth + 5
        let barWidth = max(12, contentWidth - 3 - labelWidth - 5 - valueWidth - 3)

        for (index, segment) in list.enumerated() {
            let rowY = top - CGFloat(index) * spacing
            let percent = min(100, max(0, segment.remainingPercent))
            let intPercent = Int(percent.rounded())

            drawText(Self.shortSegmentName(segment.name),
                     rect: NSRect(x: cellX + 2, y: rowY + 1, width: labelWidth, height: 12),
                     font: .systemFont(ofSize: 9.5, weight: .semibold),
                     color: Token.inkMuted, alignment: .left)

            let trackRect = NSRect(x: barX, y: rowY + 3, width: barWidth, height: 4)
            Token.track.setFill()
            NSBezierPath(roundedRect: trackRect, xRadius: 2, yRadius: 2).fill()
            if percent > 0 {
                let fillRect = NSRect(x: barX, y: rowY + 3,
                                      width: max(2, barWidth * CGFloat(percent / 100)), height: 4)
                Token.signal(MetricPanelView.remainingLevel(percent)).setFill()
                NSBezierPath(roundedRect: fillRect, xRadius: 2, yRadius: 2).fill()
            }

            drawText(segment.balanceText ?? "\(intPercent)%",
                     rect: NSRect(x: cellX + contentWidth - valueWidth, y: rowY + 1,
                                  width: valueWidth, height: 12),
                     font: .monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
                     color: segment.balanceText == nil ? Token.inkMuted : Token.ink,
                     alignment: .right)
        }
    }

    private func drawSeparator(at y: CGFloat) {
        Token.rule.setFill()
        NSBezierPath(rect: NSRect(x: pad, y: y, width: panelWidth - 2 * pad, height: 1)).fill()
    }

    private func drawText(_ string: String, rect: NSRect, font: NSFont, color: NSColor,
                          alignment: NSTextAlignment = .left, kern: CGFloat? = nil) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        if let kern { attributes[.kern] = kern }
        (string as NSString).draw(in: rect, withAttributes: attributes)
    }
}
