import AppKit

/// 可拖动、可磁吸的无形面板：使用非激活面板，避免抢走当前应用焦点。
final class FloatingPanel: NSPanel {
    var onDockChanged: ((DockEdge) -> Void)?
    var currentDock: DockEdge = .none

    private let detachThreshold: CGFloat = 72
    private let snapThreshold: CGFloat = 56
    /// 贴边时完全贴合屏幕边缘，不留缝隙。
    private let edgeMargin: CGFloat = 0
    private var dragStartMouse: NSPoint = .zero
    private var dragStartOrigin: NSPoint = .zero
    private var buttonInteraction = false
    /// 刚手动脱离时抑制即时回吸，直到窗口离开边缘区域。
    private var suppressSnap = false

    override func mouseDown(with event: NSEvent) {
        // 用量环上的「立即刷新」按钮照常响应，其余区域用于拖动窗口。
        if let hit = contentView?.hitTest(event.locationInWindow), hit is NSButton {
            buttonInteraction = true
            super.mouseDown(with: event)
            return
        }
        buttonInteraction = false
        suppressSnap = false
        dragStartMouse = NSEvent.mouseLocation
        dragStartOrigin = frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        if buttonInteraction {
            super.mouseDragged(with: event)
            return
        }
        var mouse = NSEvent.mouseLocation
        var origin = dragStartOrigin

        // 从吸附位置拖开足够距离后手动脱离。
        if currentDock != .none {
            let dx = mouse.x - dragStartMouse.x
            let dy = mouse.y - dragStartMouse.y
            if hypot(dx, dy) > detachThreshold {
                currentDock = .none
                suppressSnap = true // 本次拖动不再回吸，避免刚脱离又被吸住
                onDockChanged?(.none)
                dragStartOrigin = frame.origin
                dragStartMouse = mouse
                mouse = NSEvent.mouseLocation
                origin = dragStartOrigin
            } else {
                return
            }
        }

        let newOrigin = NSPoint(x: origin.x + (mouse.x - dragStartMouse.x),
                                y: origin.y + (mouse.y - dragStartMouse.y))
        setFrameOrigin(clamped(newOrigin, on: pointerScreen))

        // 拖动中靠近边缘即自动吸附；判断用鼠标所在屏幕，支持拖到其他显示器。
        if !suppressSnap,
           let targetScreen = pointerScreen ?? screen ?? NSScreen.main,
           let edge = detectSnapEdge(in: targetScreen) {
            currentDock = edge
            setFrame(snappedFrame(for: edge, in: targetScreen), display: true)
            onDockChanged?(edge)
            dragStartOrigin = frame.origin
            dragStartMouse = mouse
        }
    }

    override func mouseUp(with event: NSEvent) {
        if buttonInteraction {
            buttonInteraction = false
            super.mouseUp(with: event)
            return
        }
        let target = pointerScreen ?? screen ?? NSScreen.main
        if !suppressSnap, let screen = target, let edge = detectSnapEdge(in: screen) {
            currentDock = edge
            setFrame(snappedFrame(for: edge, in: screen), display: true)
        }
        // 无论是否吸附都回调一次，便于持久化当前位置与所在屏幕。
        onDockChanged?(currentDock)
    }

    /// 磁吸到指定边：顶部水平居中贴边，左右垂直居中贴边。
    func snappedFrame(for edge: DockEdge, in screen: NSScreen) -> NSRect {
        let area = screen.visibleFrame
        var frame = self.frame
        switch edge {
        case .none:
            break
        case .top:
            frame.origin.x = area.midX - frame.width / 2
            frame.origin.y = area.maxY - frame.height - edgeMargin
        case .left:
            frame.origin.x = area.minX + edgeMargin
        case .right:
            frame.origin.x = area.maxX - frame.width - edgeMargin
        }
        // 只贴合吸附轴，另一条轴保留用户拖到的位置，否则每次应用配置都会被拉回居中。
        if edge == .left || edge == .right {
            frame.origin.y = min(max(frame.origin.y, area.minY), area.maxY - frame.height)
        }
        return NSRect(origin: frame.origin, size: frame.size)
    }

    private func detectSnapEdge(in screen: NSScreen) -> DockEdge? {
        let area = screen.visibleFrame
        if abs(frame.maxY - area.maxY) <= snapThreshold { return .top }
        if abs(frame.minX - area.minX) <= snapThreshold { return .left }
        if abs(frame.maxX - area.maxX) <= snapThreshold { return .right }
        return nil
    }

    /// 鼠标所在屏幕：拖动时以它为准，才能把窗口拖到其他显示器。
    private var pointerScreen: NSScreen? {
        let point = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(point) }
    }

    private func clamped(_ origin: NSPoint, on target: NSScreen? = nil) -> NSPoint {
        guard let area = (target ?? screen ?? NSScreen.main)?.visibleFrame else { return origin }
        // 已吸附时允许完全贴合屏幕边缘；自由状态留 4pt，避免贴死后难以拖回。
        let inset: CGFloat = currentDock == .none ? 4 : 0
        let minX = area.minX + inset
        let maxX = max(minX, area.maxX - frame.width - inset)
        let minY = area.minY + inset
        let maxY = max(minY, area.maxY - frame.height - inset)
        return NSPoint(x: min(max(origin.x, minX), maxX),
                       y: min(max(origin.y, minY), maxY))
    }

    func clampToScreen() {
        setFrameOrigin(clamped(frame.origin))
    }
}

/// 悬浮窗生命周期、样式应用与数据同步。
final class FloatingWindowController: NSObject {
    private let store = FloatingConfigStore.shared
    private let onRefresh: () -> Void
    private var panel: FloatingPanel?
    private var hostView: NSView?
    private var cardView: NSView?
    private let panelView = MetricPanelView()
    private let compactView = FloatingCompactView()
    private let detailView = QuotaDetailView()
    private var detailPanel: NSPanel?
    private var latestSnapshot: Snapshot?
    /// 鼠标位置轮询：非激活浮窗的追踪区不保证收到 mouseMoved，用轻量轮询兜住悬停。
    private var hoverTimer: Timer?

    /// 磁吸状态或样式被用户交互改变时回调，便于设置页/菜单同步。
    var onConfigChanged: ((FloatingWindowConfig) -> Void)?

    init(onRefresh: @escaping () -> Void) {
        self.onRefresh = onRefresh
        super.init()
        panelView.drawsBackground = false
        panelView.onRefresh = onRefresh
        compactView.onHoverRow = { [weak self] index, rect in
            self?.handleHover(index: index, rowRect: rect)
        }
        startHoverTracking()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersDidChange),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    deinit {
        hoverTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
        detailPanel?.orderOut(nil)
    }

    // MARK: - 悬停轮询

    private func startHoverTracking() {
        guard hoverTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            self?.pollHover()
        }
        timer.tolerance = 0.03
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    /// 诊断用：把第 row 行当作被悬停，返回明细面板的落位与尺寸，便于离屏核对。
    func debugHover(row: Int) -> String {
        guard latestSnapshot?.aiProviders.indices.contains(row) == true else {
            return "row \(row): 无对应数据"
        }
        let rect = NSRect(x: 0, y: 8 + CGFloat(row) * 24,
                          width: compactView.bounds.width, height: 24)
        handleHover(index: row, rowRect: rect)
        let name = latestSnapshot?.aiProviders[row].provider.name ?? "?"
        guard let detail = detailPanel else { return "row \(row) \(name): 未创建明细面板" }
        return "row \(row) \(name): visible=\(detail.isVisible) frame=\(detail.frame)"
    }

    /// 把屏幕坐标换算成简洁模式下的行号，交给视图更新高亮与明细。
    private func pollHover() {
        guard store.config.compact, store.config.enabled, store.config.visible,
              let panel, panel.isVisible else { return }
        let inWindow = panel.convertPoint(fromScreen: NSEvent.mouseLocation)
        let local = compactView.convert(inWindow, from: nil)
        compactView.updateHover(at: local)
        compactView.updateHover(at: local)
    }

    func updateSnapshot(_ snapshot: Snapshot) {
        latestSnapshot = snapshot
        panelView.snapshot = snapshot
        compactView.snapshot = snapshot
        fitPanelToContent()
        layoutPanelView()
        // 视图与窗口尺寸都已就绪，最后按鼠标位置补回高亮与明细，避免闪烁或错位。
        pollHover()
    }

    /// 进度样式变更时同步到悬浮窗面板，并重新按内容调整尺寸。
    func applyProgressStyle(_ style: ProgressStyle) {
        panelView.progressStyle = style
        fitPanelToContent()
        layoutPanelView()
    }

    /// 屏幕的 display ID，用于记住悬浮窗所在显示器。
    static func displayID(of screen: NSScreen?) -> UInt32? {
        guard let screen else { return nil }
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        return (screen.deviceDescription[key] as? NSNumber)?.uint32Value
    }

    static func screen(matching id: UInt32?) -> NSScreen? {
        guard let id else { return nil }
        return NSScreen.screens.first { displayID(of: $0) == id }
    }

    /// 简洁模式只留极窄内边距，完整模式保留面板呼吸空间。
    private func contentPadding(compact: Bool) -> CGFloat { compact ? 12 : 24 }

    /// 简洁模式严格贴合内容（服务增减时窗口随之缩放）；完整模式把配置尺寸作为下限，只扩不缩。
    private func fitPanelToContent() {
        guard let panel else { return }
        let useCompact = store.config.compact
        let contentSize = useCompact ? compactView.intrinsicContentSize
                                     : panelView.intrinsicContentSize
        let padding = contentPadding(compact: useCompact)
        let needed = NSSize(width: contentSize.width + padding,
                            height: contentSize.height + padding)
        var frame = panel.frame
        if useCompact {
            let old = panel.frame
            frame.size = needed
            // 未吸附时收缩尺寸，保持贴近原来靠着的屏幕边缘，避免缩完离边变远。
            if store.config.dock == .none, let screen = panel.screen ?? NSScreen.main {
                let area = screen.visibleFrame
                if area.maxX - old.maxX < old.minX - area.minX {
                    frame.origin.x = old.maxX - needed.width
                }
                if area.maxY - old.maxY < old.minY - area.minY {
                    frame.origin.y = old.maxY - needed.height
                }
            }
        } else {
            guard frame.width < needed.width || frame.height < needed.height else { return }
            if frame.width < needed.width {
                frame.origin.x -= (needed.width - frame.width) / 2
                frame.size.width = needed.width
            }
            if frame.height < needed.height {
                frame.origin.y -= (needed.height - frame.height) / 2
                frame.size.height = needed.height
            }
        }
        guard frame.size != panel.frame.size else { return }
        panel.setFrame(frame, display: false)
        if store.config.dock != .none, let screen = panel.screen ?? NSScreen.main {
            panel.setFrame(panel.snappedFrame(for: store.config.dock, in: screen), display: false)
        }
        panel.clampToScreen()
    }

    /// 应用配置：窗口存在则原地更新，未创建则按配置初始化。
    func apply(_ rawConfig: FloatingWindowConfig) {
        let config = rawConfig.sanitized()
        let panel = ensurePanel()
        hideDetail()
        // 优先回到配置记录的屏幕（多显示器场景），该屏幕已断开时回退到当前/主屏。
        let screen = Self.screen(matching: config.screenID) ?? panel.screen ?? NSScreen.main

        panel.currentDock = config.dock

        panelView.isHidden = config.compact
        compactView.isHidden = !config.compact
        let contentSize = config.compact ? compactView.intrinsicContentSize
                                        : panelView.intrinsicContentSize
        let padding = contentPadding(compact: config.compact)
        let needed = NSSize(width: contentSize.width + padding,
                            height: contentSize.height + padding)
        // 简洁模式按内容贴合，完整模式把配置尺寸作为下限。
        let size = config.compact
            ? needed
            : NSSize(width: max(config.width, needed.width),
                     height: max(config.height, needed.height))
        if panel.frame.size != size {
            var frame = panel.frame
            frame.size = size
            panel.setFrame(frame, display: false)
        }
        if let screen {
            let target: NSRect
            if config.dock != .none {
                // 先用记录的位置占据「非吸附轴」，再只把吸附轴贴到屏幕边缘。
                if let x = config.originX, let y = config.originY {
                    panel.setFrameOrigin(NSPoint(x: x, y: y))
                }
                target = panel.snappedFrame(for: config.dock, in: screen)
            } else if let x = config.originX, let y = config.originY {
                var origin = NSPoint(x: x, y: y)
                // 简洁模式比完整模式窄很多：原来贴着右/上边缘的，按旧间距重新贴边，
                // 避免窄窗出现后离屏幕边缘空出一大截。
                if config.compact {
                    let area = screen.visibleFrame
                    let rightGap = area.maxX - (x + config.width)
                    if rightGap >= 0 && rightGap < 40 {
                        origin.x = area.maxX - size.width - rightGap
                    }
                    let topGap = area.maxY - (y + config.height)
                    if topGap >= 0 && topGap < 40 {
                        origin.y = area.maxY - size.height - topGap
                    }
                }
                target = NSRect(origin: origin, size: size)
            } else {
                let area = screen.visibleFrame
                target = NSRect(origin: NSPoint(x: area.midX - size.width / 2,
                                                y: area.midY - size.height / 2),
                                size: size)
            }
            panel.setFrame(target, display: false)
            panel.clampToScreen()
        }

        panel.alphaValue = CGFloat(config.opacity)
        panel.level = config.level.nsLevel
        panel.hasShadow = false // 阴影由宿主 layer 绘制，避免系统阴影与圆角叠加

        hostView?.layer?.shadowOpacity = config.shadow ? 0.35 : 0
        hostView?.layer?.shadowRadius = 14
        hostView?.layer?.shadowOffset = NSSize(width: 0, height: -6)
        hostView?.layer?.shadowColor = NSColor.black.cgColor

        cardView?.layer?.cornerRadius = config.cornerRadius
        cardView?.layer?.maskedCorners = Self.cornerMask(for: config.dock)
        cardView?.layer?.borderWidth = config.borderWidth
        cardView?.layer?.borderColor = FloatingWindowConfig.color(from: config.borderColor)?.cgColor
        panelView.cornerRadius = config.cornerRadius
        compactView.textColor = FloatingWindowConfig.color(from: config.textColor) ?? .white
        layoutPanelView()

        if config.enabled && config.visible {
            panel.orderFrontRegardless()
        } else {
            panel.orderOut(nil)
        }
    }

    private func ensurePanel() -> FloatingPanel {
        if let panel { return panel }
        let config = store.config.sanitized()
        let rect = NSRect(x: 0, y: 0, width: config.width, height: config.height)
        let panel = FloatingPanel(contentRect: rect,
                                  styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        // 追踪区的 mouseMoved 依赖窗口接收鼠标移动事件，否则悬停明细不触发。
        panel.acceptsMouseMovedEvents = true

        let host = NSView(frame: rect)
        host.wantsLayer = true
        host.layer?.masksToBounds = false
        panel.contentView = host

        let card = NSView(frame: host.bounds)
        card.wantsLayer = true
        card.layer?.masksToBounds = true
        card.layer?.backgroundColor = NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.11,
                                              alpha: 1).cgColor
        card.autoresizingMask = [.width, .height]
        host.addSubview(card)

        panelView.autoresizingMask = []
        card.addSubview(panelView)

        compactView.autoresizingMask = []
        compactView.isHidden = true
        card.addSubview(compactView)

        panel.onDockChanged = { [weak self] edge in
            guard let self else { return }
            var config = self.store.config
            config.dock = edge
            // 记住所在显示器，重启后留在同一块屏幕上。
            config.screenID = Self.displayID(of: panel.screen)
            // 手动脱离后记住当前位置，避免下次应用配置时跳回旧坐标。
            if edge == .none {
                config.originX = panel.frame.origin.x
                config.originY = panel.frame.origin.y
            }
            self.store.save(config)
            self.cardView?.layer?.maskedCorners = Self.cornerMask(for: edge)
            self.hideDetail()
            self.onConfigChanged?(config)
        }

        self.panel = panel
        self.hostView = host
        self.cardView = card
        return panel
    }

    private func layoutPanelView() {
        guard let card = cardView else { return }
        let useCompact = store.config.compact
        panelView.isHidden = useCompact
        compactView.isHidden = !useCompact
        if useCompact { hideDetail() }
        let view: NSView = useCompact ? compactView : panelView
        let size = view.intrinsicContentSize
        view.setFrameSize(size)
        view.frame.origin = NSPoint(x: (card.bounds.width - size.width) / 2,
                                    y: (card.bounds.height - size.height) / 2)
    }

    // MARK: - 悬停额度明细

    private func handleHover(index: Int?, rowRect: NSRect) {
        guard store.config.compact,
              let panel, panel.isVisible,
              let index,
              let snapshot = latestSnapshot,
              snapshot.aiProviders.indices.contains(index) else {
            hideDetail()
            return
        }
        let state = snapshot.aiProviders[index]
        detailView.update(providerID: state.provider.id,
                          name: state.provider.name,
                          segments: state.segments,
                          overall: state.remainingPercent,
                          note: state.error ?? state.detail)
        let size = detailView.intrinsicContentSize
        let detail = ensureDetailPanel()
        detail.setContentSize(size)

        let rowInWindow = compactView.convert(rowRect, to: nil)
        let rowOnScreen = panel.convertToScreen(rowInWindow)
        let screen = panel.screen ?? NSScreen.main
        let area = screen?.visibleFrame ?? .zero
        var originX = panel.frame.minX - size.width - 8
        if originX < area.minX + 4 { originX = panel.frame.maxX + 8 }
        var originY = rowOnScreen.midY - size.height / 2
        let minY = area.minY + 4
        let maxY = max(minY, area.maxY - size.height - 4)
        originY = min(max(originY, minY), maxY)

        detail.level = panel.level
        detail.setFrameOrigin(NSPoint(x: originX, y: originY))
        detail.orderFrontRegardless()
    }

    private func hideDetail() {
        detailPanel?.orderOut(nil)
    }

    private func ensureDetailPanel() -> NSPanel {
        if let detailPanel { return detailPanel }
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 184, height: 80),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = detailView
        detailPanel = panel
        return panel
    }

    /// 贴边的一侧去掉圆角，让悬浮窗真正与屏幕边缘齐平。
    /// 贴边侧保持直角，另一侧保留圆角：右吸附圆左侧两角，左吸附圆右侧两角，顶吸附圆下侧两角。
    static func cornerMask(for dock: DockEdge) -> CACornerMask {
        switch dock {
        case .none:
            return [.layerMinXMinYCorner, .layerMaxXMinYCorner,
                    .layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        case .top:
            return [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        case .left:
            return [.layerMaxXMinYCorner, .layerMaxXMaxYCorner]
        case .right:
            return [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        }
    }

    @objc private func screenParametersDidChange() {
        guard let panel else { return }
        // 统一走 apply：内部会按记录的屏幕重新定位，屏幕断开时自动回退。
        apply(store.config)
        panel.clampToScreen()
    }
}
