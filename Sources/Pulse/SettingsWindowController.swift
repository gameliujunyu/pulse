import AppKit
import QuartzCore

/// 设置窗口的改动集合，保存后由 AppDelegate 统一生效。
struct SettingsChanges {
    var refreshInterval: TimeInterval
    var floating: FloatingWindowConfig
    var activeProviderID: String
    var progressStyle: ProgressStyle
}

/// Pulse 设置窗口：左侧导航（设置 / AI 配置 / 悬浮窗 / 进度样式 / 关于），右侧内容区。
/// 保持原生浅色风格，与深色悬浮窗/菜单栏面板形成明确分工。
final class SettingsWindowController: NSWindowController {
    private enum Page: Int {
        case settings = 0
        case aiConfig = 1
        case floating = 2
        case progressStyle = 3
        case about = 4
    }

    /// 自定义导航项：图标 + 名称固定对齐，悬停与选中态带过渡动画和左侧指示条。
    private final class NavItemView: NSView {
        let symbolName: String
        let title: String
        let pageTag: Int
        var onSelect: ((NavItemView) -> Void)?

        var isSelected = false {
            didSet { updateAppearance(animated: true) }
        }
        var isHovered = false {
            didSet { updateAppearance(animated: true) }
        }

        private let iconView = NSImageView()
        private let titleLabel = NSTextField(labelWithString: "")
        private let accentBar = NSView()
        private var trackingArea: NSTrackingArea?

        init(title: String, symbolName: String, tag: Int) {
            self.title = title
            self.symbolName = symbolName
            self.pageTag = tag
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 9
            needsLayout = true

            iconView.imageScaling = .scaleProportionallyUpOrDown
            addSubview(iconView)

            titleLabel.stringValue = title
            titleLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
            titleLabel.isBezeled = false
            titleLabel.drawsBackground = false
            titleLabel.isEditable = false
            titleLabel.isSelectable = false
            titleLabel.lineBreakMode = .byTruncatingTail
            addSubview(titleLabel)

            accentBar.wantsLayer = true
            accentBar.layer?.cornerRadius = 1.5
            accentBar.layer?.backgroundColor = NSColor.white.cgColor
            accentBar.alphaValue = 0
            addSubview(accentBar)

            updateAppearance(animated: false)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            let h = bounds.height
            accentBar.frame = NSRect(x: 0, y: 8, width: 3, height: h - 16)
            iconView.frame = NSRect(x: 14, y: (h - 18) / 2, width: 18, height: 18)
            titleLabel.frame = NSRect(x: 42, y: (h - 16) / 2,
                                      width: bounds.width - 50, height: 16)
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds,
                                      options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                      owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            isHovered = true
        }

        override func mouseExited(with event: NSEvent) {
            super.mouseExited(with: event)
            isHovered = false
        }

        override func mouseDown(with event: NSEvent) {
            super.mouseDown(with: event)
            onSelect?(self)
        }

        private func updateAppearance(animated: Bool) {
            let background: NSColor
            let tint: NSColor
            let labelColor: NSColor
            if isSelected {
                background = .controlAccentColor
                tint = .white
                labelColor = .white
            } else if isHovered {
                background = NSColor.controlAccentColor.withAlphaComponent(0.12)
                tint = .controlAccentColor
                labelColor = .labelColor
            } else {
                background = .clear
                tint = .secondaryLabelColor
                labelColor = .labelColor
            }

            let weight: NSFont.Weight = isSelected ? .semibold : .medium
            let config = NSImage.SymbolConfiguration(pointSize: 17, weight: weight)
            let image = NSImage(systemSymbolName: symbolName,
                                accessibilityDescription: title)?.withSymbolConfiguration(config)
            image?.isTemplate = true

            let apply = {
                self.layer?.backgroundColor = background.cgColor
                self.iconView.image = image
                self.iconView.contentTintColor = tint
                self.titleLabel.textColor = labelColor
                self.titleLabel.font = .systemFont(ofSize: 12.5, weight: weight)
                self.accentBar.alphaValue = self.isSelected ? 1 : 0
            }

            guard animated else {
                apply()
                return
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.18
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                self.animator().layer?.backgroundColor = background.cgColor
                self.iconView.animator().contentTintColor = tint
                self.titleLabel.animator().textColor = labelColor
                self.accentBar.animator().alphaValue = self.isSelected ? 1 : 0
                self.iconView.image = image
                self.titleLabel.font = .systemFont(ofSize: 12.5, weight: weight)
            }
        }
    }

    /// AI 配置卡片上的控件 tag。
    private enum AITag: Int {
        case enabledBase = 500
        case activeBase = 600
        case webLogin = 700
    }

    /// 网页版是否已登录（登录一次后由 Pulse 自己保存会话）。
    private var geminiWebLoggedIn = false
    private var geminiWebLoginButton: NSButton?
    private var workBuddyWebLoggedIn = false
    private var workBuddyWebLoginButton: NSButton?

    /// 快照文件超过这个时长就视为过期，界面给恢复指引而不是让旧数字冒充实时数据。
    private static let staleThreshold: TimeInterval = 30 * 60

    /// 读取某个 AI 的本地快照时间；返回是否过期与可读的时间文字。
    private func snapshotFreshness(for providerID: String) -> (stale: Bool, text: String)? {
        let fileName = providerID == "gemini" ? "gemini-app-usage.json" : "workbuddy-usage.json"
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pulse/\(fileName)")
        guard let date = (try? FileManager.default.attributesOfItem(atPath: url.path))?
            .first(where: { $0.key == .modificationDate })?.value as? Date else { return nil }
        let age = Date().timeIntervalSince(date)
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return (age > Self.staleThreshold, formatter.string(from: date))
    }

    private let store: AIQuotaStore
    private let onSave: (SettingsChanges) -> Void

    private var workingProviders: [AIProvider]
    private var workingInterval: TimeInterval
    private var workingFloating: FloatingWindowConfig
    private var workingProgressStyle: ProgressStyle
    private var workingActiveID: String

    private var navButtons: [NavItemView] = []
    /// 最近一次点击的色块：系统取色面板会贴着它显示，避免弹到屏幕角落。
    private weak var colorAnchorWell: NSColorWell?
    /// 简洁模式下位置与尺寸整组隐藏（不是置灰），由简洁模式勾选框实时控制。
    private var positionSection: NSView?
    /// 外观区控件的基础 Y 与简洁模式下的上移量，用来消除隐藏位置组后的空白。
    private var appearanceLayout: [(view: NSView, baseY: CGFloat, compactOffset: CGFloat)] = []
    private var settingsView: NSView!
    private var aiConfigView: NSView!
    private var floatingView: NSView!
    private var progressStyleView: NSView!
    private var aboutView: NSView!
    private var aiCheckboxes: [NSButton] = []
    private var aiStatusLabels: [NSTextField] = []
    private var aiActiveButtons: [NSButton] = []
    private var intervalPopup: NSPopUpButton!
    private var progressPreview: ProgressIndicator!
    private var progressMessage: NSTextField!
    private var currentPage: Page?

    private let windowWidth: CGFloat = 680
    private let windowHeight: CGFloat = 620
    private let sidebarWidth: CGFloat = 160
    private let pad: CGFloat = 20
    private let progressLeftWidth: CGFloat = 300

    // 悬浮窗控件 tag
    private enum Tag: Int {
        case enable = 101, visible = 102, shadow = 103
        case dock = 104, level = 105, compact = 106
        case width = 110, height = 111, originX = 112, originY = 113, borderColor = 114
        case textColor = 115
        case opacity = 120, corner = 121, borderWidth = 122
    }

    // 进度样式控件 tag
    private enum ProgressTag: Int {
        case shape = 401, animation = 402
        case value = 410, primaryColor = 411, backgroundColor = 412
        case size = 413, thickness = 414, cornerRadius = 415
        case text = 416, showsText = 417, duration = 418, textColor = 419
    }

    /// 直观预览模式的控件 tag，避免与隐藏的原始字段 tag 冲突。
    private enum ProgressControlTag: Int {
        case shapeControl = 3001
        case slider = 4000
        case sliderValue = 5000
        case colorWell = 6000
    }

    init(store: AIQuotaStore,
         refreshInterval: TimeInterval,
         floatingConfig: FloatingWindowConfig,
         onSave: @escaping (SettingsChanges) -> Void) {
        self.store = store
        self.onSave = onSave
        self.workingProviders = store.providers
        self.workingInterval = refreshInterval
        self.workingFloating = floatingConfig.sanitized()
        self.workingProgressStyle = ProgressStyleStore.shared.style
        self.workingActiveID = store.activeProviderID

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: windowWidth, height: windowHeight),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered, defer: false
        )
        window.title = "\(AppBrand.displayName) · 设置"
        window.center()
        window.isReleasedWhenClosed = false
        super.init(window: window)
        // 系统选色面板是独立浮窗，多屏环境下可能落到屏幕外；打开时按宿主屏幕夹紧。
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(colorPanelDidBecomeKey(_:)),
                                               name: NSWindow.didBecomeKeyNotification,
                                               object: nil)
        NotificationCenter.default.addObserver(self,
                                               selector: #selector(colorPanelDidBecomeKey(_:)),
                                               name: NSWindow.didMoveNotification,
                                               object: nil)
        buildUI()
        selectPage(.settings)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func colorPanelDidBecomeKey(_ note: Notification) {
        guard let panel = note.object as? NSColorPanel, let host = window else { return }
        // 打开时贴着被点的色块显示；拖动时只做边界夹紧，不跟用户抢位置。
        if note.name == NSWindow.didBecomeKeyNotification, anchorColorPanel(panel, host: host) {
            return
        }
        clampColorPanel(panel, host: host)
    }

    /// 把系统取色面板放到被点击色块旁边：右侧放不下就放左侧，并夹在屏幕可见区域内。
    /// 返回 false 表示没有可用的锚点，交给调用方做普通夹紧。
    @discardableResult
    private func anchorColorPanel(_ panel: NSColorPanel, host: NSWindow) -> Bool {
        guard let well = colorAnchorWell, well.window != nil,
              !well.isHiddenOrHasHiddenAncestor else { return false }
        let wellRect = well.window!.convertToScreen(well.convert(well.bounds, to: nil))
        let visible = (host.screen ?? NSScreen.main)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 10
        let size = panel.frame.size

        var origin = NSPoint(x: host.frame.maxX + margin, y: wellRect.midY - size.height / 2)
        if origin.x + size.width > visible.maxX - 8 {
            origin.x = host.frame.minX - size.width - margin
        }
        origin.x = min(max(origin.x, visible.minX + 8), max(visible.minX + 8, visible.maxX - size.width - 8))
        origin.y = min(max(origin.y, visible.minY + 8),
                       max(visible.minY + 8, visible.maxY - size.height - 8))

        var frame = panel.frame
        frame.origin = origin
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        return true
    }

    private func clampColorPanel(_ panel: NSColorPanel, host: NSWindow) {
        // 面板宽度可能大于小屏可见区域，此时只夹 X 的左侧，避免把它压成负数坐标。
        let visible = (host.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1024, height: 768)
        var frame = panel.frame
        let margin: CGFloat = 8
        frame.origin.x = min(max(frame.origin.x, visible.minX + margin),
                             max(visible.minX + margin, visible.maxX - frame.width - margin))
        frame.origin.y = min(max(frame.origin.y, visible.minY + margin),
                             max(visible.minY + margin, visible.maxY - frame.height - margin))
        if panel.frame.origin != frame.origin { panel.setFrame(frame, display: true) }
    }

    /// 点击色块后立刻把取色面板挪到它旁边（面板稍后才显示，放到下一轮 runloop）。
    /// 面板显示动画结束后再补一次，避免系统用自己记住的旧位置覆盖。
    private func prepareColorPanel(for well: NSColorWell) {
        colorAnchorWell = well
        let place: () -> Void = { [weak self, weak well] in
            guard let self, let host = self.window, well != nil else { return }
            self.anchorColorPanel(NSColorPanel.shared, host: host)
        }
        DispatchQueue.main.async(execute: place)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: place)
    }

    // MARK: - 构建

    private func buildUI() {
        guard let content = window?.contentView else { return }
        content.wantsLayer = true
        content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor

        buildSidebar(in: content)
        buildSettingsPage(in: content)
        buildAIConfigPage(in: content)
        buildFloatingPage(in: content)
        buildProgressStylePage(in: content)
        buildAboutPage(in: content)

        let contentFrame = NSRect(x: sidebarWidth, y: 0,
                                  width: windowWidth - sidebarWidth, height: windowHeight)
        settingsView.frame = contentFrame
        aiConfigView.frame = contentFrame
        floatingView.frame = contentFrame
        progressStyleView.frame = contentFrame
        aboutView.frame = contentFrame
        content.addSubview(settingsView)
        content.addSubview(aiConfigView)
        content.addSubview(floatingView)
        content.addSubview(progressStyleView)
        content.addSubview(aboutView)
    }

    private func buildSidebar(in content: NSView) {
        let sidebar = NSView(frame: NSRect(x: 0, y: 0, width: sidebarWidth, height: windowHeight))
        sidebar.wantsLayer = true
        sidebar.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        content.addSubview(sidebar)

        let brand = NSTextField(labelWithString: AppBrand.displayName)
        brand.frame = NSRect(x: 18, y: windowHeight - 44, width: 130, height: 24)
        brand.font = .boldSystemFont(ofSize: 15)
        brand.textColor = .labelColor
        sidebar.addSubview(brand)

        let caption = NSTextField(labelWithString: "AI 额度监测")
        caption.frame = NSRect(x: 18, y: windowHeight - 64, width: 130, height: 16)
        caption.font = .systemFont(ofSize: 11, weight: .medium)
        caption.textColor = .labelColor
        sidebar.addSubview(caption)

        let navDivider = NSBox(frame: NSRect(x: 18, y: windowHeight - 90,
                                             width: sidebarWidth - 36, height: 1))
        navDivider.boxType = .separator
        sidebar.addSubview(navDivider)

        // 去掉「导航」标题后，用固定的行距与统一起始位置让图标/名称成列对齐。
        let items: [(Page, String, String)] = [
            (.settings, "设置", "gearshape"),
            (.aiConfig, "AI 配置", "sparkles"),
            (.floating, "悬浮窗", "macwindow.on.rectangle"),
            (.progressStyle, "进度样式", "chart.bar.fill"),
            (.about, "关于", "info.circle")
        ]
        for (index, item) in items.enumerated() {
            let y = windowHeight - 116 - CGFloat(index) * 44
            let nav = NavItemView(title: item.1, symbolName: item.2, tag: item.0.rawValue)
            nav.frame = NSRect(x: 10, y: y, width: sidebarWidth - 20, height: 36)
            nav.needsLayout = true
            nav.onSelect = { [weak self] _ in self?.selectPage(item.0) }
            sidebar.addSubview(nav)
            navButtons.append(nav)
        }

        let version = NSTextField(labelWithString: "macOS 菜单栏常驻")
        version.frame = NSRect(x: 18, y: 16, width: 130, height: 16)
        version.font = .systemFont(ofSize: 10.5)
        version.textColor = .secondaryLabelColor
        sidebar.addSubview(version)
    }

    private func buildSettingsPage(in content: NSView) {
        let page = NSView()
        settingsView = page

        let title = NSTextField(labelWithString: "设置")
        title.frame = NSRect(x: pad, y: windowHeight - 44, width: 300, height: 26)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        page.addSubview(title)

        sectionTitle("自动刷新", y: windowHeight - 100, in: page)
        let intervalLabel = NSTextField(labelWithString: "刷新间隔")
        intervalLabel.frame = NSRect(x: pad, y: windowHeight - 132, width: 80, height: 18)
        intervalLabel.font = .systemFont(ofSize: 12)
        page.addSubview(intervalLabel)

        intervalPopup = NSPopUpButton(frame: NSRect(x: pad + 80, y: windowHeight - 136,
                                                    width: 180, height: 26), pullsDown: false)
        let intervals: [TimeInterval] = [2, 3, 5, 10, 30]
        for value in intervals { intervalPopup.addItem(withTitle: "每 \(Int(value)) 秒") }
        for (i, value) in intervals.enumerated() {
            intervalPopup.item(at: i)?.representedObject = value
        }
        intervalPopup.selectItem(at: intervals.firstIndex { abs($0 - workingInterval) < 0.01 } ?? 1)
        page.addSubview(intervalPopup)

        sectionTitle("配置文件", y: windowHeight - 186, in: page)
        let configHint = NSTextField(labelWithString:
            "高级用户可直接编辑配置文件，保存后重启应用生效。")
        configHint.frame = NSRect(x: pad, y: windowHeight - 212,
                                  width: windowWidth - sidebarWidth - 2 * pad - 150, height: 18)
        configHint.font = .systemFont(ofSize: 11.5)
        configHint.textColor = .labelColor
        page.addSubview(configHint)

        let openConfig = NSButton(title: "打开配置文件", target: self, action: #selector(openConfigTapped))
        openConfig.frame = NSRect(x: windowWidth - sidebarWidth - pad - 140, y: windowHeight - 220,
                                  width: 140, height: 28)
        openConfig.bezelStyle = .rounded
        page.addSubview(openConfig)

        sectionTitle("悬浮窗", y: windowHeight - 272, in: page)
        let floatingHint = NSTextField(wrappingLabelWithString:
            "悬浮窗模式、磁吸、简洁模式与样式在「悬浮窗」页配置；进度条/圆环在「进度样式」页配置。顶部菜单固定使用横向进度条。")
        floatingHint.frame = NSRect(x: pad, y: windowHeight - 342,
                                    width: windowWidth - sidebarWidth - 2 * pad, height: 76)
        floatingHint.font = .systemFont(ofSize: 11.5)
        floatingHint.textColor = .labelColor
        page.addSubview(floatingHint)

        addBottomButtons(to: page)
    }

    /// 四种 AI 全部平铺展示：启用开关、自动采集说明与「设为当前」。
    private func buildAIConfigPage(in content: NSView) {
        let page = NSView()
        aiConfigView = page
        let contentWidth = windowWidth - sidebarWidth
        let cardWidth = contentWidth - 2 * pad

        let title = NSTextField(labelWithString: "AI 配置")
        title.frame = NSRect(x: pad, y: windowHeight - 44, width: 300, height: 26)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        page.addSubview(title)

        let intro = NSTextField(wrappingLabelWithString:
            "所有 AI 一屏展示。额度自动调用本地 CLI 获取，无需手动填写；「当前」决定菜单栏主显示。")
        intro.frame = NSRect(x: pad, y: windowHeight - 92,
                             width: cardWidth, height: 36)
        intro.font = .systemFont(ofSize: 11.5)
        intro.textColor = .secondaryLabelColor
        page.addSubview(intro)

        let cardHeight: CGFloat = 84
        let gap: CGFloat = 8
        let topY = windowHeight - 144

        for (index, provider) in workingProviders.enumerated() {
            let y = topY - cardHeight - CGFloat(index) * (cardHeight + gap)
            let card = NSView(frame: NSRect(x: pad, y: y, width: cardWidth, height: cardHeight))
            card.wantsLayer = true
            card.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
            card.layer?.cornerRadius = 10
            card.layer?.borderWidth = 1
            card.layer?.borderColor = NSColor.separatorColor.cgColor
            page.addSubview(card)

            let icon = BrandIconView(id: provider.id)
            icon.frame = NSRect(x: 14, y: (cardHeight - 30) / 2, width: 30, height: 30)
            card.addSubview(icon)

            let name = NSTextField(labelWithString: provider.name)
            name.frame = NSRect(x: 56, y: cardHeight - 34, width: 220, height: 20)
            name.font = .systemFont(ofSize: 13, weight: .semibold)
            card.addSubview(name)

            let note = NSTextField(labelWithString: "自动采集 · \(provider.note)")
            note.frame = NSRect(x: 56, y: cardHeight - 52, width: 250, height: 15)
            note.font = .systemFont(ofSize: 11)
            note.textColor = .labelColor
            note.lineBreakMode = .byTruncatingTail
            card.addSubview(note)

            let status = NSTextField(labelWithString: "")
            status.frame = NSRect(x: 56, y: 12, width: 220, height: 16)
            status.font = .systemFont(ofSize: 10.5)
            status.textColor = .secondaryLabelColor
            card.addSubview(status)
            aiStatusLabels.append(status)

            let toggle = NSButton(checkboxWithTitle: "监控", target: self,
                                  action: #selector(aiEnabledToggled(_:)))
            toggle.frame = NSRect(x: cardWidth - 182, y: cardHeight - 44, width: 80, height: 20)
            toggle.state = provider.enabled ? .on : .off
            toggle.font = .systemFont(ofSize: 11)
            toggle.tag = AITag.enabledBase.rawValue + index
            card.addSubview(toggle)
            aiCheckboxes.append(toggle)

            let activeButton = NSButton(title: "设为当前", target: self,
                                        action: #selector(setActiveAITapped(_:)))
            activeButton.frame = NSRect(x: cardWidth - 172, y: 10, width: 110, height: 24)
            activeButton.bezelStyle = .rounded
            activeButton.font = .systemFont(ofSize: 11)
            activeButton.tag = AITag.activeBase.rawValue + index
            card.addSubview(activeButton)
            aiActiveButtons.append(activeButton)

            // Gemini / WorkBuddy 的额度走网页会话：登录态由 Pulse 自己保管，读取全程不打扰用户。
            if provider.id == "gemini" || provider.id == "workbuddy" {
                status.frame.size.width = 150
                let action = provider.id == "gemini"
                    ? #selector(geminiWebLoginTapped)
                    : #selector(workBuddyWebLoginTapped)
                let login = NSButton(title: "登录网页版", target: self, action: action)
                login.frame = NSRect(x: cardWidth - 272, y: 10, width: 92, height: 24)
                login.bezelStyle = .rounded
                login.font = .systemFont(ofSize: 10.5)
                login.tag = AITag.webLogin.rawValue
                card.addSubview(login)
                if provider.id == "gemini" {
                    geminiWebLoginButton = login
                } else {
                    workBuddyWebLoginButton = login
                }
            }
        }

        addBottomButtons(to: page)
        refreshAIStatuses()
        checkGeminiWebSession()
        checkWorkBuddyWebSession()
    }

    // MARK: - 网页版登录

    @objc private func workBuddyWebLoginTapped() {
        WorkBuddyWebSession.shared.presentLogin { [weak self] in
            DispatchQueue.main.async { self?.checkWorkBuddyWebSession() }
        }
    }

    private func checkWorkBuddyWebSession() {
        WorkBuddyWebSession.shared.hasSession { [weak self] loggedIn in
            DispatchQueue.main.async {
                guard let self else { return }
                self.workBuddyWebLoggedIn = loggedIn
                self.refreshAIStatuses()
                let button = self.workBuddyWebLoginButton
                button?.title = loggedIn ? "已登录" : "登录网页版"
                button?.toolTip = loggedIn
                    ? "网页版已登录，应用会自己读取额度；点一下可重新登录"
                    : "用 WorkBuddy 账号登录一次，之后自动读取额度"
            }
        }
    }

    @objc private func geminiWebLoginTapped() {
        GeminiWebSession.shared.presentLogin { [weak self] in
            DispatchQueue.main.async { self?.checkGeminiWebSession() }
        }
    }

    private func checkGeminiWebSession() {
        GeminiWebSession.shared.hasSession { [weak self] loggedIn in
            DispatchQueue.main.async {
                guard let self else { return }
                self.geminiWebLoggedIn = loggedIn
                self.refreshAIStatuses()
                let button = self.geminiWebLoginButton
                button?.title = loggedIn ? "已登录" : "登录网页版"
                button?.toolTip = loggedIn
                    ? "网页版已登录，应用会自己读取额度；点一下可重新登录"
                    : "用 Google 账号登录一次，之后自动读取额度，不再需要辅助功能"
            }
        }
    }

    private func buildFloatingPage(in content: NSView) {
        let page = NSView()
        floatingView = page
        let contentWidth = windowWidth - sidebarWidth
        let leftX = pad
        let rightX = contentWidth / 2 + 10
        let columnWidth = contentWidth / 2 - pad - 10

        let title = NSTextField(labelWithString: "悬浮窗")
        title.frame = NSRect(x: pad, y: windowHeight - 44, width: 300, height: 26)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        page.addSubview(title)

        sectionTitle("状态", y: windowHeight - 86, in: page)
        let enable = NSButton(checkboxWithTitle: "启用悬浮窗模式",
                              target: self, action: nil)
        enable.frame = NSRect(x: leftX, y: windowHeight - 120, width: columnWidth, height: 20)
        enable.state = workingFloating.enabled ? .on : .off
        enable.font = .systemFont(ofSize: 12)
        enable.tag = Tag.enable.rawValue
        page.addSubview(enable)

        let visible = NSButton(checkboxWithTitle: "显示悬浮窗",
                               target: self, action: nil)
        visible.frame = NSRect(x: leftX, y: windowHeight - 152, width: columnWidth, height: 20)
        visible.state = workingFloating.visible ? .on : .off
        visible.font = .systemFont(ofSize: 12)
        visible.tag = Tag.visible.rawValue
        page.addSubview(visible)

        let compact = NSButton(checkboxWithTitle: "简洁模式（图标 + 余量）",
                               target: self, action: nil)
        compact.frame = NSRect(x: rightX, y: windowHeight - 120, width: columnWidth, height: 20)
        compact.state = workingFloating.compact ? .on : .off
        compact.font = .systemFont(ofSize: 12)
        compact.tag = Tag.compact.rawValue
        compact.action = #selector(compactToggled(_:))
        page.addSubview(compact)

        let compactHint = NSTextField(labelWithString: "仅图标与余量数字，竖向排列，宽度最小")
        // 紧跟在勾选框正下方，别和左列第二行并排，否则看起来错位。
        compactHint.frame = NSRect(x: rightX + 18, y: windowHeight - 138, width: columnWidth - 18, height: 16)
        compactHint.font = .systemFont(ofSize: 11)
        compactHint.textColor = .secondaryLabelColor
        page.addSubview(compactHint)

        sectionTitle("磁吸", y: windowHeight - 190, in: page)
        let dockLabel = NSTextField(labelWithString: "停靠位置")
        dockLabel.frame = NSRect(x: leftX, y: windowHeight - 220, width: 80, height: 18)
        dockLabel.font = .systemFont(ofSize: 11.5)
        dockLabel.textColor = .labelColor
        page.addSubview(dockLabel)
        let dockPopup = NSPopUpButton(frame: NSRect(x: leftX + 84, y: windowHeight - 224,
                                                    width: columnWidth - 84, height: 26),
                                      pullsDown: false)
        for edge in DockEdge.allCases {
            dockPopup.addItem(withTitle: edge.title)
            dockPopup.lastItem?.representedObject = edge.rawValue
        }
        dockPopup.selectItem(at: DockEdge.allCases.firstIndex(of: workingFloating.dock) ?? 0)
        dockPopup.tag = Tag.dock.rawValue
        page.addSubview(dockPopup)

        let dockHint = NSTextField(labelWithString: "拖动窗口靠近边缘会自动吸附，拖离即可脱离。")
        dockHint.frame = NSRect(x: leftX, y: windowHeight - 250, width: columnWidth, height: 16)
        dockHint.font = .systemFont(ofSize: 11)
        dockHint.textColor = .secondaryLabelColor
        page.addSubview(dockHint)

        // 简洁模式严格贴合内容，位置与尺寸无法设置：整组隐藏，不留置灰项或说明占位。
        // 控件仍保留在视图树里（保存时照常读取原值），只是随组一起隐藏。
        let positionWidth = contentWidth - 2 * pad
        let position = NSView(frame: NSRect(x: leftX, y: windowHeight - 380,
                                            width: positionWidth, height: 120))
        page.addSubview(position)
        positionSection = position

        let positionTitle = NSTextField(labelWithString: "位置与尺寸")
        positionTitle.frame = NSRect(x: 0, y: 96, width: 300, height: 18)
        positionTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        positionTitle.textColor = .labelColor
        position.addSubview(positionTitle)

        // 两列按整组宽度等分：输入框加宽，标签与前一列输入框留出明确间距，避免文字压在输入框上。
        let secondColumnX = positionWidth / 2
        addNumberField(Tag.width, label: "宽度", value: workingFloating.width,
                       x: 0, y: 64, fieldWidth: 120, to: position)
        addNumberField(Tag.height, label: "高度", value: workingFloating.height,
                       x: secondColumnX, y: 64, fieldWidth: 120, to: position)
        addNumberField(Tag.originX, label: "X 坐标", value: workingFloating.originX ?? -1,
                       x: 0, y: 28, fieldWidth: 120, to: position)
        addNumberField(Tag.originY, label: "Y 坐标", value: workingFloating.originY ?? -1,
                       x: secondColumnX, y: 28, fieldWidth: 120, to: position)
        let originHint = NSTextField(labelWithString: "坐标填 -1 表示自动定位")
        originHint.frame = NSRect(x: 0, y: 4, width: positionWidth, height: 16)
        originHint.font = .systemFont(ofSize: 11)
        originHint.textColor = .secondaryLabelColor
        position.addSubview(originHint)

        appearanceLayout = []

        let appearanceTitle = NSTextField(labelWithString: "外观")
        appearanceTitle.frame = NSRect(x: pad, y: windowHeight - 402, width: 300, height: 18)
        appearanceTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        appearanceTitle.textColor = .labelColor
        page.addSubview(appearanceTitle)
        registerAppearance(appearanceTitle, compactOffset: 100)

        // 三行均匀拉开，末行贴近底部按钮，减少页面下半部的空旷感。
        let row1 = windowHeight - 434
        let row2 = windowHeight - 482
        let row3 = windowHeight - 525
        addSlider(Tag.opacity, label: "透明度", min: 0.2, max: 1,
                  value: Double(workingFloating.opacity), x: leftX, y: row1,
                  width: columnWidth, to: page)
        addSlider(Tag.corner, label: "圆角", min: 0, max: 40,
                  value: Double(workingFloating.cornerRadius), x: rightX, y: row1,
                  width: columnWidth, to: page)
        addSlider(Tag.borderWidth, label: "边框", min: 0, max: 8,
                  value: Double(workingFloating.borderWidth), x: leftX, y: row2,
                  width: columnWidth, to: page)
        for tag in [Tag.opacity, .corner] {
            registerSliderAppearance(tag, in: page, offset: 85)
        }
        registerSliderAppearance(.borderWidth, in: page, offset: 55)

        let colorLabel = NSTextField(labelWithString: "颜色")
        colorLabel.frame = NSRect(x: rightX, y: row2 + 3, width: 40, height: 18)
        colorLabel.font = .systemFont(ofSize: 11.5)
        colorLabel.textColor = .labelColor
        colorLabel.tag = Tag.borderColor.rawValue + 300
        page.addSubview(colorLabel)
        registerAppearance(colorLabel, compactOffset: 55)
        let colorField = NSTextField(frame: NSRect(x: rightX + 44, y: row2,
                                                   width: columnWidth - 44, height: 24))
        colorField.stringValue = workingFloating.borderColor
        colorField.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        colorField.placeholderString = "#33FFFFFF"
        colorField.tag = Tag.borderColor.rawValue
        page.addSubview(colorField)
        registerAppearance(colorField, compactOffset: 55)

        let shadow = NSButton(checkboxWithTitle: "阴影", target: self, action: nil)
        shadow.frame = NSRect(x: leftX, y: row3, width: columnWidth, height: 20)
        shadow.state = workingFloating.shadow ? .on : .off
        shadow.font = .systemFont(ofSize: 12)
        shadow.tag = Tag.shadow.rawValue
        page.addSubview(shadow)
        registerAppearance(shadow, compactOffset: 25)

        let levelLabel = NSTextField(labelWithString: "层级")
        levelLabel.frame = NSRect(x: rightX, y: row3 + 3, width: 40, height: 18)
        levelLabel.font = .systemFont(ofSize: 11.5)
        levelLabel.textColor = .labelColor
        levelLabel.tag = Tag.level.rawValue + 300
        page.addSubview(levelLabel)
        registerAppearance(levelLabel, compactOffset: 25)
        let levelPopup = NSPopUpButton(frame: NSRect(x: rightX + 44, y: row3 - 2,
                                                     width: columnWidth - 44, height: 26),
                                       pullsDown: false)
        for level in FloatingLevel.allCases {
            levelPopup.addItem(withTitle: level.title)
            levelPopup.lastItem?.representedObject = level.rawValue
        }
        levelPopup.selectItem(at: FloatingLevel.allCases.firstIndex(of: workingFloating.level) ?? 1)
        levelPopup.tag = Tag.level.rawValue
        page.addSubview(levelPopup)
        registerAppearance(levelPopup, compactOffset: 25)

        // 文字色单独一行：浅色背景或低透明度时，白色余量数字容易看不清。
        let textColorRow = windowHeight - 555
        let textColorLabel = NSTextField(labelWithString: "文字色")
        textColorLabel.frame = NSRect(x: leftX, y: textColorRow + 3, width: 58, height: 18)
        textColorLabel.font = .systemFont(ofSize: 11.5)
        textColorLabel.textColor = .labelColor
        textColorLabel.tag = Tag.textColor.rawValue + 300
        page.addSubview(textColorLabel)
        registerAppearance(textColorLabel, compactOffset: 12)

        let textColorWell = NSColorWell(frame: NSRect(x: leftX + 62, y: textColorRow,
                                                      width: columnWidth - 62, height: 24))
        textColorWell.color = FloatingWindowConfig.color(from: workingFloating.textColor) ?? .white
        textColorWell.tag = Tag.textColor.rawValue
        textColorWell.target = self
        textColorWell.action = #selector(floatingTextColorChanged(_:))
        textColorWell.focusRingType = .none
        textColorWell.toolTip = "文字色"
        page.addSubview(textColorWell)
        registerAppearance(textColorWell, compactOffset: 12)

        applyAppearanceLayout(compact: workingFloating.compact)
        addBottomButtons(to: page)
    }

    /// 进度样式：所见即所得模式。左侧只用形态按钮、滑杆和颜色块调整，右侧实时预览。
    /// 原始字段仍以隐藏控件保留，沿用原有读取 / 保存逻辑。
    private func buildProgressStylePage(in content: NSView) {
        let page = NSView()
        progressStyleView = page
        let contentWidth = windowWidth - sidebarWidth
        let leftWidth = progressLeftWidth
        let rightX = pad + leftWidth + 16
        let previewWidth = contentWidth - rightX - pad
        let style = workingProgressStyle

        installHiddenProgressFields(in: page)

        let title = NSTextField(labelWithString: "进度样式")
        title.frame = NSRect(x: pad, y: windowHeight - 44, width: 300, height: 26)
        title.font = .systemFont(ofSize: 18, weight: .semibold)
        page.addSubview(title)

        let intro = NSTextField(labelWithString: "直接拖动或点选，右侧立即看到效果。")
        intro.frame = NSRect(x: pad, y: windowHeight - 76,
                             width: contentWidth - 2 * pad, height: 20)
        intro.font = .systemFont(ofSize: 11.5)
        intro.textColor = .secondaryLabelColor
        page.addSubview(intro)

        // 形态：两个大按钮，比下拉框更直观。
        addProgressLabel("形态", x: pad, y: windowHeight - 112, to: page)
        let shapeControl = NSSegmentedControl(labels: ["圆环", "进度条"],
                                              trackingMode: .selectOne,
                                              target: self,
                                              action: #selector(progressShapeChanged(_:)))
        shapeControl.frame = NSRect(x: pad + 74, y: windowHeight - 116,
                                    width: leftWidth - 74, height: 28)
        shapeControl.selectedSegment = style.shape == .bar ? 1 : 0
        shapeControl.tag = ProgressControlTag.shapeControl.rawValue
        shapeControl.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        page.addSubview(shapeControl)

        addProgressSlider(.value, label: "进度", min: 0, max: 100,
                          value: style.value, x: pad, y: windowHeight - 166,
                          width: leftWidth, to: page)
        addProgressSlider(.size, label: "尺寸", min: 40, max: 140,
                          value: Double(style.size), x: pad, y: windowHeight - 212,
                          width: leftWidth, to: page)
        addProgressSlider(.thickness, label: "粗细", min: 1, max: 16,
                          value: Double(style.thickness), x: pad, y: windowHeight - 258,
                          width: leftWidth, to: page)
        addProgressSlider(.cornerRadius, label: "圆角", min: 0, max: 12,
                          value: Double(style.cornerRadius), x: pad, y: windowHeight - 304,
                          width: leftWidth, to: page)

        let wellWidth: CGFloat = 76
        let wellGap: CGFloat = 12
        addProgressColorWell(.primaryColor, label: "主色", value: style.primaryColor,
                             x: pad, y: windowHeight - 366, width: wellWidth, to: page)
        addProgressColorWell(.backgroundColor, label: "背景", value: style.backgroundColor,
                             x: pad + wellWidth + wellGap, y: windowHeight - 366,
                             width: wellWidth, to: page)
        addProgressColorWell(.textColor, label: "文字", value: style.textColor,
                             x: pad + (wellWidth + wellGap) * 2, y: windowHeight - 366,
                             width: wellWidth, to: page)

        addProgressLabel("动画", x: pad, y: windowHeight - 410, to: page)
        let animationPopup = NSPopUpButton(frame: NSRect(x: pad + 74, y: windowHeight - 414,
                                                         width: leftWidth - 74, height: 26),
                                           pullsDown: false)
        for animation in ProgressAnimation.allCases {
            animationPopup.addItem(withTitle: animation.title)
            animationPopup.lastItem?.representedObject = animation.rawValue
        }
        animationPopup.selectItem(at: ProgressAnimation.allCases.firstIndex(of: style.animation) ?? 0)
        animationPopup.tag = ProgressTag.animation.rawValue
        animationPopup.target = self
        animationPopup.action = #selector(progressControlChanged(_:))
        page.addSubview(animationPopup)

        let showsText = NSButton(checkboxWithTitle: "显示百分比文字",
                                 target: self, action: #selector(progressControlChanged(_:)))
        showsText.frame = NSRect(x: pad, y: windowHeight - 452, width: leftWidth, height: 20)
        showsText.font = .systemFont(ofSize: 11.5)
        showsText.state = style.showsText ? .on : .off
        showsText.tag = ProgressTag.showsText.rawValue
        page.addSubview(showsText)

        // 实时预览
        let previewBox = NSView(frame: NSRect(x: rightX, y: windowHeight - 472,
                                              width: previewWidth, height: 372))
        previewBox.wantsLayer = true
        previewBox.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 1).cgColor
        previewBox.layer?.cornerRadius = 16
        page.addSubview(previewBox)

        let previewTip = NSTextField(labelWithString: "实时预览")
        previewTip.frame = NSRect(x: rightX + 14, y: windowHeight - 100,
                                  width: previewWidth - 28, height: 18)
        previewTip.font = .systemFont(ofSize: 11, weight: .semibold)
        previewTip.textColor = .secondaryLabelColor
        page.addSubview(previewTip)

        progressPreview = ProgressIndicator(style: style)
        progressPreview.animated = false
        progressPreview.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(progressPreview)
        NSLayoutConstraint.activate([
            progressPreview.centerXAnchor.constraint(equalTo: previewBox.centerXAnchor),
            progressPreview.centerYAnchor.constraint(equalTo: previewBox.centerYAnchor),
            progressPreview.widthAnchor.constraint(equalToConstant: 120),
            progressPreview.heightAnchor.constraint(equalToConstant: 120)
        ])

        progressMessage = NSTextField(wrappingLabelWithString: "")
        progressMessage.frame = NSRect(x: rightX, y: windowHeight - 486,
                                       width: previewWidth, height: 14)
        progressMessage.font = .systemFont(ofSize: 10)
        progressMessage.textColor = .systemRed
        page.addSubview(progressMessage)

        let reset = NSButton(title: "恢复默认样式", target: self,
                             action: #selector(resetProgressStyle))
        reset.frame = NSRect(x: rightX, y: 84, width: 140, height: 28)
        reset.bezelStyle = .rounded
        reset.font = .systemFont(ofSize: 11)
        page.addSubview(reset)

        addBottomButtons(to: page)
    }

    /// 保留原始字段的 tag 映射，隐藏但可被 readProgressStyle / save 正常读取。
    private func installHiddenProgressFields(in page: NSView) {
        let style = workingProgressStyle
        let numbers: [(ProgressTag, Double)] = [
            (.value, style.value),
            (.size, Double(style.size)),
            (.thickness, Double(style.thickness)),
            (.cornerRadius, Double(style.cornerRadius)),
            (.duration, style.animationDuration)
        ]
        for (tag, value) in numbers {
            let field = NSTextField(frame: .zero)
            field.stringValue = String(format: "%g", value)
            field.tag = tag.rawValue
            field.isHidden = true
            page.addSubview(field)
        }

        let texts: [(ProgressTag, String)] = [
            (.primaryColor, style.primaryColor),
            (.backgroundColor, style.backgroundColor),
            (.text, style.text),
            (.textColor, style.textColor)
        ]
        for (tag, value) in texts {
            let field = NSTextField(frame: .zero)
            field.stringValue = value
            field.tag = tag.rawValue
            field.isHidden = true
            page.addSubview(field)
        }

        let shapePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        for shape in ProgressShape.allCases {
            shapePopup.addItem(withTitle: shape.title)
            shapePopup.lastItem?.representedObject = shape.rawValue
        }
        shapePopup.selectItem(at: ProgressShape.allCases.firstIndex(of: style.shape) ?? 0)
        shapePopup.tag = ProgressTag.shape.rawValue
        shapePopup.isHidden = true
        page.addSubview(shapePopup)
    }

    private func addProgressLabel(_ text: String, x: CGFloat, y: CGFloat, to page: NSView) {
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: x, y: y, width: 70, height: 18)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .labelColor
        page.addSubview(label)
    }

    private func addProgressSlider(_ tag: ProgressTag, label text: String,
                                   min: Double, max: Double, value: Double,
                                   x: CGFloat, y: CGFloat, width: CGFloat, to page: NSView) {
        addProgressLabel(text, x: x, y: y + 5, to: page)
        let slider = NSSlider(frame: NSRect(x: x + 62, y: y,
                                            width: width - 62 - 56, height: 20))
        slider.minValue = min
        slider.maxValue = max
        slider.doubleValue = value
        slider.isContinuous = true
        slider.tag = ProgressControlTag.slider.rawValue + tag.rawValue
        slider.target = self
        slider.action = #selector(progressSliderChanged(_:))
        page.addSubview(slider)

        let valueLabel = NSTextField(labelWithString: progressSliderText(tag, value))
        valueLabel.frame = NSRect(x: x + width - 52, y: y + 4, width: 52, height: 16)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.tag = ProgressControlTag.sliderValue.rawValue + tag.rawValue
        page.addSubview(valueLabel)
    }

    private func addProgressColorWell(_ tag: ProgressTag, label text: String,
                                     value: String, x: CGFloat, y: CGFloat,
                                     width: CGFloat, to page: NSView) {
        let label = NSTextField(labelWithString: text)
        // 标签与色块左边缘对齐，三列都落在同一条网格线上，不再居中飘着。
        label.frame = NSRect(x: x, y: y + 28, width: width, height: 14)
        label.font = .systemFont(ofSize: 10.5)
        label.textColor = .secondaryLabelColor
        label.alignment = .left
        page.addSubview(label)

        let well = NSColorWell(frame: NSRect(x: x, y: y, width: width, height: 24))
        well.color = value.parseHexColor() ?? .white
        well.tag = ProgressControlTag.colorWell.rawValue + tag.rawValue
        well.target = self
        well.action = #selector(progressColorChanged(_:))
        // 系统焦点环会盖住上方标签，看起来像控件错位；这里关掉，靠面板位置反馈。
        well.focusRingType = .none
        well.toolTip = text
        page.addSubview(well)
    }

    private func progressSliderText(_ tag: ProgressTag, _ value: Double) -> String {
        if tag == .value { return "\(Int(value.rounded()))%" }
        return String(format: "%g", value)
    }

    private func buildAboutPage(in content: NSView) {
        let page = NSView()
        aboutView = page

        let title = NSTextField(labelWithString: AppBrand.displayName)
        title.frame = NSRect(x: pad, y: windowHeight - 88, width: 300, height: 40)
        title.font = .systemFont(ofSize: 30, weight: .bold)
        page.addSubview(title)

        let subtitle = NSTextField(labelWithString: "AI 额度监测 · macOS 菜单栏常驻")
        subtitle.frame = NSRect(x: pad, y: windowHeight - 118, width: 400, height: 20)
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        page.addSubview(subtitle)

        let rule = NSView(frame: NSRect(x: pad, y: windowHeight - 142,
                                        width: windowWidth - sidebarWidth - 2 * pad, height: 1))
        rule.wantsLayer = true
        rule.layer?.backgroundColor = NSColor.separatorColor.cgColor
        page.addSubview(rule)

        let body = NSTextField(wrappingLabelWithString:
            "\(AppBrand.displayName) 在菜单栏集中显示 Codex、Antigravity 与 Gemini 的剩余额度。\n\n"
            + "数据来自本机已登录的命令行工具与 Gemini CLI，不会上传额度信息。"
            + "可在「设置」中选择要监控的服务、调整刷新间隔；在「额度展示」中为每个 AI 自定义展示项；"
            + "在「悬浮窗」中配置常驻窗口、磁吸与样式。")
        body.frame = NSRect(x: pad, y: 180, width: windowWidth - sidebarWidth - 2 * pad, height: 200)
        body.font = .systemFont(ofSize: 12)
        body.textColor = .labelColor
        page.addSubview(body)

        let version = NSTextField(labelWithString: "版本 1.1 · 仅限本机使用")
        version.frame = NSRect(x: pad, y: 24, width: 300, height: 16)
        version.font = .systemFont(ofSize: 10)
        version.textColor = .tertiaryLabelColor
        page.addSubview(version)
    }

    // MARK: - 控件工厂

    private func sectionTitle(_ text: String, y: CGFloat, in page: NSView) {
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: pad, y: y, width: 300, height: 18)
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.textColor = .labelColor
        page.addSubview(label)
    }

    private func addBottomButtons(to page: NSView) {
        // 内容区与按钮之间加一条细线，避免最后一行控件看起来和按钮粘在一起。
        let separator = NSBox(frame: NSRect(x: pad, y: 58,
                                            width: windowWidth - sidebarWidth - 2 * pad, height: 1))
        separator.boxType = .separator
        page.addSubview(separator)

        let cancel = NSButton(title: "取消", target: self, action: #selector(cancelTapped))
        cancel.frame = NSRect(x: windowWidth - sidebarWidth - pad - 180, y: 18, width: 84, height: 28)
        cancel.bezelStyle = .rounded
        page.addSubview(cancel)

        let save = NSButton(title: "保存", target: self, action: #selector(saveTapped))
        save.frame = NSRect(x: windowWidth - sidebarWidth - pad - 88, y: 18, width: 88, height: 28)
        save.bezelStyle = .rounded
        save.keyEquivalent = "\r"
        page.addSubview(save)
    }

    private func addNumberField(_ tag: Tag, label text: String, value: CGFloat,
                                x: CGFloat, y: CGFloat,
                                labelWidth: CGFloat = 62, fieldWidth: CGFloat = 78,
                                to page: NSView) {
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: x, y: y + 3, width: labelWidth, height: 16)
        label.font = .systemFont(ofSize: 11)
        label.textColor = .labelColor
        label.tag = tag.rawValue + 300
        page.addSubview(label)

        let field = NSTextField(frame: NSRect(x: x + labelWidth, y: y,
                                              width: fieldWidth, height: 24))
        field.stringValue = String(Int(value))
        field.font = NSFont.systemFont(ofSize: 11)
        field.tag = tag.rawValue
        page.addSubview(field)
    }

    private func addSlider(_ tag: Tag, label text: String, min: Double, max: Double,
                           value: Double, x: CGFloat, y: CGFloat, width: CGFloat, to page: NSView) {
        let label = NSTextField(labelWithString: text)
        label.frame = NSRect(x: x, y: y + 5, width: 58, height: 16)
        label.font = .systemFont(ofSize: 11.5)
        label.textColor = .labelColor
        label.tag = tag.rawValue + 300
        page.addSubview(label)

        let slider = NSSlider(frame: NSRect(x: x + 62, y: y, width: width - 118, height: 20))
        slider.minValue = min
        slider.maxValue = max
        slider.doubleValue = value
        slider.isContinuous = true
        slider.tag = tag.rawValue
        // 拖动时同步右侧数值，否则标签一直停在初始值。
        slider.target = self
        slider.action = #selector(floatingSliderChanged(_:))
        page.addSubview(slider)

        let valueLabel = NSTextField(labelWithString: Self.sliderText(tag: tag, value: value))
        valueLabel.frame = NSRect(x: x + width - 52, y: y + 4, width: 52, height: 16)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.textColor = .labelColor
        valueLabel.alignment = .right
        valueLabel.tag = tag.rawValue + 200
        page.addSubview(valueLabel)
    }

    @objc private func floatingSliderChanged(_ sender: NSSlider) {
        guard let tag = Tag(rawValue: sender.tag) else { return }
        let label = sender.superview?.viewWithTag(tag.rawValue + 200) as? NSTextField
        label?.stringValue = Self.sliderText(tag: tag, value: sender.doubleValue)
    }

    /// 简洁模式开启时位置与尺寸不可设置，直接隐藏整组；关闭后恢复原值与布局。
    @objc private func compactToggled(_ sender: NSButton) {
        applyAppearanceLayout(compact: sender.state == .on)
    }

    private func registerAppearance(_ view: NSView, compactOffset: CGFloat) {
        appearanceLayout.append((view, view.frame.origin.y, compactOffset))
    }

    /// 一个滑杆由「标题 / 滑杆 / 数值」三个视图组成，三者需要一起移动。
    private func registerSliderAppearance(_ tag: Tag, in page: NSView, offset: CGFloat) {
        for viewTag in [tag.rawValue, tag.rawValue + 200, tag.rawValue + 300] {
            guard let view = page.viewWithTag(viewTag) else { continue }
            registerAppearance(view, compactOffset: offset)
        }
    }

    /// 隐藏位置组后把外观区上移并压缩行距，既消除中间空白，也不让底部过空。
    private func applyAppearanceLayout(compact: Bool) {
        positionSection?.isHidden = compact
        for entry in appearanceLayout {
            var frame = entry.view.frame
            frame.origin.y = entry.baseY + (compact ? entry.compactOffset : 0)
            entry.view.frame = frame
        }
    }

    /// 透明度按百分比显示，圆角与边框取整，避免出现 40.00 这种读起来费劲的数字。
    private static func sliderText(tag: Tag, value: Double) -> String {
        switch tag {
        case .opacity:
            return "\(Int((value * 100).rounded()))%"
        case .corner, .borderWidth:
            return value == value.rounded() ? "\(Int(value))" : String(format: "%.1f", value)
        default:
            return String(format: "%.2f", value)
        }
    }

    // MARK: - AI 配置

    /// 刷新每张卡片的启用/当前状态与按钮可用性。
    private func refreshAIStatuses() {
        for (index, provider) in workingProviders.enumerated() {
            guard aiStatusLabels.indices.contains(index),
                  aiCheckboxes.indices.contains(index),
                  aiActiveButtons.indices.contains(index) else { continue }
            let enabled = aiCheckboxes[index].state == .on
            let active = workingActiveID == provider.id
            let status = aiStatusLabels[index]
            // 网页会话型服务：未登录或快照过期时说清楚，别让用户对着旧数字猜。
            if (provider.id == "gemini" || provider.id == "workbuddy") && enabled,
               let freshness = snapshotFreshness(for: provider.id) {
                let loggedIn = provider.id == "gemini" ? geminiWebLoggedIn : workBuddyWebLoggedIn
                if freshness.stale {
                    status.stringValue = loggedIn
                        ? "数据停在 \(freshness.text) · 用量页未打开"
                        : "数据停在 \(freshness.text) · 未登录"
                    status.textColor = .systemOrange
                } else {
                    status.stringValue = loggedIn
                        ? "● 已登录 · 自动采集 \(freshness.text)"
                        : "● 用时采集 \(freshness.text)"
                    status.textColor = .systemGreen
                }
            } else if active && enabled {
                status.stringValue = "● 菜单栏显示 · 自动采集"
                status.textColor = .systemGreen
            } else if enabled {
                status.stringValue = "已启用 · 自动采集"
                status.textColor = .secondaryLabelColor
            } else {
                status.stringValue = "未启用"
                status.textColor = .secondaryLabelColor
            }
            let button = aiActiveButtons[index]
            // 只有「已启用且非当前」时才允许设为当前；其余情况隐藏按钮，不留禁用态。
            let canSetActive = enabled && !active
            button.isHidden = !canSetActive
            if canSetActive { button.title = "设为当前" }
        }
    }

    @objc private func aiEnabledToggled(_ sender: NSButton) {
        let index = sender.tag - AITag.enabledBase.rawValue
        guard workingProviders.indices.contains(index) else { return }
        // 停用当前 AI 时，自动把「当前」交给下一个已启用的服务。
        if sender.state == .off, workingActiveID == workingProviders[index].id {
            if let fallback = aiCheckboxes.enumerated().first(where: {
                $0.offset != index && $0.element.state == .on
            }) {
                workingActiveID = workingProviders[fallback.offset].id
            }
        }
        refreshAIStatuses()
    }

    @objc private func setActiveAITapped(_ sender: NSButton) {
        let index = sender.tag - AITag.activeBase.rawValue
        guard workingProviders.indices.contains(index),
              aiCheckboxes.indices.contains(index),
              aiCheckboxes[index].state == .on else { return }
        workingActiveID = workingProviders[index].id
        refreshAIStatuses()
    }

    // MARK: - 交互

    private func selectPage(_ page: Page) {
        if currentPage == .progressStyle, page != .progressStyle {
            workingProgressStyle = readProgressStyle()
        }
        currentPage = page
        settingsView.isHidden = page != .settings
        aiConfigView.isHidden = page != .aiConfig
        floatingView.isHidden = page != .floating
        progressStyleView.isHidden = page != .progressStyle
        aboutView.isHidden = page != .about
        for button in navButtons {
            button.isSelected = button.pageTag == page.rawValue
        }
    }

    // MARK: - 进度样式配置

    /// 从控件读取当前样式；非法数值保留原值，避免预览时崩溃。
    private func readProgressStyle() -> ProgressStyle {
        var style = workingProgressStyle
        if let popup = progressStyleView.viewWithTag(ProgressTag.shape.rawValue) as? NSPopUpButton,
           let raw = popup.item(at: popup.indexOfSelectedItem)?.representedObject as? String,
           let shape = ProgressShape(rawValue: raw) {
            style.shape = shape
        }
        if let popup = progressStyleView.viewWithTag(ProgressTag.animation.rawValue) as? NSPopUpButton,
           let raw = popup.item(at: popup.indexOfSelectedItem)?.representedObject as? String,
           let animation = ProgressAnimation(rawValue: raw) {
            style.animation = animation
        }
        style.value = progressNumber(.value, fallback: style.value)
        style.size = CGFloat(progressNumber(.size, fallback: Double(style.size)))
        style.thickness = CGFloat(progressNumber(.thickness, fallback: Double(style.thickness)))
        style.cornerRadius = CGFloat(progressNumber(.cornerRadius, fallback: Double(style.cornerRadius)))
        style.animationDuration = progressNumber(.duration, fallback: style.animationDuration)
        style.primaryColor = progressText(.primaryColor, fallback: style.primaryColor)
        style.backgroundColor = progressText(.backgroundColor, fallback: style.backgroundColor)
        style.text = progressText(.text, fallback: style.text)
        style.textColor = progressText(.textColor, fallback: style.textColor)
        if let checkbox = progressStyleView.viewWithTag(ProgressTag.showsText.rawValue) as? NSButton {
            style.showsText = checkbox.state == .on
        }
        return style
    }

    private func progressNumber(_ tag: ProgressTag, fallback: Double) -> Double {
        guard let field = progressStyleView.viewWithTag(tag.rawValue) as? NSTextField,
              let value = Double(field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines))
        else { return fallback }
        return value
    }

    private func progressText(_ tag: ProgressTag, fallback: String) -> String {
        guard let field = progressStyleView.viewWithTag(tag.rawValue) as? NSTextField else { return fallback }
        return field.stringValue
    }

    @objc private func progressShapeChanged(_ sender: NSSegmentedControl) {
        let shape: ProgressShape = sender.selectedSegment == 1 ? .bar : .ring
        if let popup = progressStyleView.viewWithTag(ProgressTag.shape.rawValue) as? NSPopUpButton {
            popup.selectItem(at: ProgressShape.allCases.firstIndex(of: shape) ?? 0)
        }
        progressControlChanged(sender)
    }

    @objc private func progressSliderChanged(_ sender: NSSlider) {
        guard let tag = ProgressTag(rawValue: sender.tag - ProgressControlTag.slider.rawValue) else { return }
        setProgressNumber(tag, sender.doubleValue)
        if let label = progressStyleView.viewWithTag(ProgressControlTag.sliderValue.rawValue + tag.rawValue)
            as? NSTextField {
            label.stringValue = progressSliderText(tag, sender.doubleValue)
        }
        progressControlChanged(sender)
    }

    @objc private func progressColorChanged(_ sender: NSColorWell) {
        prepareColorPanel(for: sender)
        guard let tag = ProgressTag(rawValue: sender.tag - ProgressControlTag.colorWell.rawValue) else { return }
        setProgressText(tag, hexString(from: sender.color))
        progressControlChanged(sender)
    }

    /// 悬浮窗文字色：保存时统一读取，这里只负责把取色面板贴到色块旁边。
    @objc private func floatingTextColorChanged(_ sender: NSColorWell) {
        prepareColorPanel(for: sender)
    }

    private func hexString(from color: NSColor) -> String {
        let rgb = color.usingColorSpace(.deviceRGB) ?? color
        let red = Int(max(0, min(1, rgb.redComponent)) * 255)
        let green = Int(max(0, min(1, rgb.greenComponent)) * 255)
        let blue = Int(max(0, min(1, rgb.blueComponent)) * 255)
        return String(format: "#%02X%02X%02X", red, green, blue)
    }

    @objc private func progressControlChanged(_ sender: Any) {
        let style = readProgressStyle()
        workingProgressStyle = style
        let errors = style.validationErrors()
        progressMessage.stringValue = errors.first ?? ""
        progressMessage.textColor = errors.isEmpty ? .secondaryLabelColor : .systemRed
        let clean = style.sanitized()
        progressPreview.setStyle(clean, animated: true)
        // 形态变化时调整预览宽高比：进度条用扁平原形，圆环保持正方形。
        let isBar = clean.shape == .bar
        let previewSize: CGFloat = isBar ? 90 : 120
        for constraint in progressPreview.constraints {
            if constraint.firstAttribute == .width { constraint.constant = previewSize }
            if constraint.firstAttribute == .height { constraint.constant = isBar ? 24 : previewSize }
        }
    }

    @objc private func resetProgressStyle() {
        workingProgressStyle = .default
        progressMessage.stringValue = ""
        progressPreview.setStyle(.default, animated: false)
        loadProgressStyleFields()
    }

    private func loadProgressStyleFields() {
        let style = workingProgressStyle
        if let popup = progressStyleView.viewWithTag(ProgressTag.shape.rawValue) as? NSPopUpButton {
            popup.selectItem(at: ProgressShape.allCases.firstIndex(of: style.shape) ?? 0)
        }
        if let popup = progressStyleView.viewWithTag(ProgressTag.animation.rawValue) as? NSPopUpButton {
            popup.selectItem(at: ProgressAnimation.allCases.firstIndex(of: style.animation) ?? 0)
        }
        if let control = progressStyleView.viewWithTag(ProgressControlTag.shapeControl.rawValue)
            as? NSSegmentedControl {
            control.selectedSegment = style.shape == .bar ? 1 : 0
        }
        setProgressSlider(.value, style.value)
        setProgressSlider(.size, Double(style.size))
        setProgressSlider(.thickness, Double(style.thickness))
        setProgressSlider(.cornerRadius, Double(style.cornerRadius))
        setProgressColorWell(.primaryColor, style.primaryColor)
        setProgressColorWell(.backgroundColor, style.backgroundColor)
        setProgressColorWell(.textColor, style.textColor)
        setProgressNumber(.value, style.value)
        setProgressNumber(.size, Double(style.size))
        setProgressNumber(.thickness, Double(style.thickness))
        setProgressNumber(.cornerRadius, Double(style.cornerRadius))
        setProgressNumber(.duration, style.animationDuration)
        setProgressText(.primaryColor, style.primaryColor)
        setProgressText(.backgroundColor, style.backgroundColor)
        setProgressText(.text, style.text)
        setProgressText(.textColor, style.textColor)
        if let checkbox = progressStyleView.viewWithTag(ProgressTag.showsText.rawValue) as? NSButton {
            checkbox.state = style.showsText ? .on : .off
        }
    }

    private func setProgressNumber(_ tag: ProgressTag, _ value: Double) {
        guard let field = progressStyleView.viewWithTag(tag.rawValue) as? NSTextField else { return }
        field.stringValue = String(format: "%g", value)
    }

    private func setProgressSlider(_ tag: ProgressTag, _ value: Double) {
        guard let slider = progressStyleView.viewWithTag(ProgressControlTag.slider.rawValue + tag.rawValue)
            as? NSSlider else { return }
        slider.doubleValue = value
        if let label = progressStyleView.viewWithTag(ProgressControlTag.sliderValue.rawValue + tag.rawValue)
            as? NSTextField {
            label.stringValue = progressSliderText(tag, value)
        }
    }

    private func setProgressColorWell(_ tag: ProgressTag, _ value: String) {
        guard let well = progressStyleView.viewWithTag(ProgressControlTag.colorWell.rawValue + tag.rawValue)
            as? NSColorWell else { return }
        well.color = value.parseHexColor() ?? .white
    }

    private func setProgressText(_ tag: ProgressTag, _ value: String) {
        (progressStyleView.viewWithTag(tag.rawValue) as? NSTextField)?.stringValue = value
    }

    private func isOn(_ tag: Tag) -> Bool {
        (floatingView.viewWithTag(tag.rawValue) as? NSButton)?.state == .on
    }

    private func number(_ tag: Tag, fallback: Double) -> Double {
        guard let view = floatingView.viewWithTag(tag.rawValue) else { return fallback }
        if let slider = view as? NSSlider { return slider.doubleValue }
        if let field = view as? NSTextField, let value = Double(field.stringValue) { return value }
        return fallback
    }

    private func text(_ tag: Tag, fallback: String) -> String {
        guard let field = floatingView.viewWithTag(tag.rawValue) as? NSTextField else { return fallback }
        return field.stringValue.isEmpty ? fallback : field.stringValue
    }

    private func colorText(_ tag: Tag, fallback: String) -> String {
        if let well = floatingView.viewWithTag(tag.rawValue) as? NSColorWell {
            return hexString(from: well.color)
        }
        return text(tag, fallback: fallback)
    }

    private func represented<T>(_ tag: Tag, as type: T.Type, fallback: T) -> T {
        guard let popup = floatingView.viewWithTag(tag.rawValue) as? NSPopUpButton,
              let raw = popup.item(at: popup.indexOfSelectedItem)?.representedObject as? T
        else { return fallback }
        return raw
    }

    @objc private func saveTapped() {
        for index in workingProviders.indices {
            guard aiCheckboxes.indices.contains(index) else { continue }
            workingProviders[index].enabled = aiCheckboxes[index].state == .on
            // 参数只保留自动采集；手动/远端字段不再暴露。
            workingProviders[index].source = "auto"
        }
        if !workingProviders.contains(where: { $0.enabled }) {
            let alert = NSAlert()
            alert.messageText = "至少启用一个 AI"
            alert.informativeText = "请在「AI 配置」页勾选需要监控的服务。"
            alert.alertStyle = .warning
            alert.addButton(withTitle: "返回修改")
            alert.runModal()
            selectPage(.aiConfig)
            return
        }
        if !workingProviders.contains(where: { $0.enabled && $0.id == workingActiveID }) {
            workingActiveID = workingProviders.first(where: \.enabled)?.id ?? AIProviderRegistry.defaultActiveID
        }

        workingProgressStyle = readProgressStyle()

        let progressErrors = workingProgressStyle.validationErrors()
        if !progressErrors.isEmpty {
            let alert = NSAlert()
            alert.messageText = "进度样式配置有误"
            alert.informativeText = progressErrors.prefix(4).joined(separator: "\n")
            alert.alertStyle = .warning
            alert.addButton(withTitle: "返回修改")
            alert.runModal()
            selectPage(.progressStyle)
            progressMessage.stringValue = progressErrors.first ?? ""
            return
        }

        // 保留历史自定义展示数据，界面已不再提供编辑入口。
        store.save(providers: workingProviders, displayItems: store.displayItems,
                   activeProviderID: workingActiveID)

        let index = intervalPopup.indexOfSelectedItem
        let interval = intervalPopup.item(at: index)?.representedObject as? TimeInterval ?? 3

        // 从现有配置起改，保留未在界面上暴露的字段（如所在屏幕 ID）。
        var floating = workingFloating
        floating.enabled = isOn(.enable)
        floating.visible = isOn(.visible)
        floating.compact = isOn(.compact)
        floating.shadow = isOn(.shadow)
        floating.width = CGFloat(number(.width, fallback: 180))
        floating.height = CGFloat(number(.height, fallback: 140))
        let originX = number(.originX, fallback: -1)
        let originY = number(.originY, fallback: -1)
        floating.originX = originX < 0 ? nil : CGFloat(originX)
        floating.originY = originY < 0 ? nil : CGFloat(originY)
        floating.opacity = number(.opacity, fallback: 0.96)
        floating.cornerRadius = CGFloat(number(.corner, fallback: 16))
        floating.borderWidth = CGFloat(number(.borderWidth, fallback: 1))
        floating.borderColor = text(.borderColor, fallback: "#33FFFFFF")
        floating.textColor = colorText(.textColor, fallback: "#FFFFFF")
        let dockRaw: String = represented(.dock, as: String.self, fallback: "none")
        floating.dock = DockEdge(rawValue: dockRaw) ?? .none
        let levelRaw: Int = represented(.level, as: Int.self, fallback: 1)
        floating.level = FloatingLevel(rawValue: levelRaw) ?? .floating
        floating = floating.sanitized()

        onSave(SettingsChanges(
            refreshInterval: interval,
            floating: floating,
            activeProviderID: workingActiveID,
            progressStyle: workingProgressStyle
        ))
        window?.close()
    }

    @objc private func cancelTapped() {
        window?.close()
    }

    @objc private func openConfigTapped() {
        NSWorkspace.shared.open(store.fileURL)
    }

    func present() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func presentAbout() {
        selectPage(.about)
        present()
    }

    /// 直接打开 AI 配置页（悬浮窗/AI 卡片等入口共用）。
    func presentAIConfig() {
        selectPage(.aiConfig)
        present()
    }

    func presentFloating() {
        selectPage(.floating)
        present()
    }

    func presentProgressStyle() {
        selectPage(.progressStyle)
        present()
    }
}
