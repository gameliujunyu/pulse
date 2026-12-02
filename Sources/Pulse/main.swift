import AppKit

@main
struct PulseMain {
    static func main() {
        // 子进程管道提前关闭时不要终止菜单栏应用
        signal(SIGPIPE, SIG_IGN)

        if CommandLine.arguments.contains("--gemini-probe") {
            print("trusted:", GeminiUsageReader.isTrusted)
            print("running:", GeminiUsageReader.geminiProcess()?.localizedName ?? "no")
            if let usage = GeminiUsageReader.readVisible() {
                print("current:", usage.currentUsed, "%", "reset", usage.currentReset ?? "-")
                print("weekly:", usage.weeklyUsed, "%", "reset", usage.weeklyReset ?? "-")
                print("credits:", usage.credits.map(String.init) ?? "-")
            } else {
                print("no visible usage page")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--gemini-web-probe") {
            // 网页会话诊断：看是否已登录、用量页取到什么文本。
            NSApplication.shared.setActivationPolicy(.accessory)
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                GeminiWebSession.shared.hasSession { loggedIn in
                    print("web session:", loggedIn ? "已登录" : "未登录")
                    GeminiWebSession.shared.refresh { usage in
                        if let usage {
                            print("current:", usage.currentUsed, "%", "weekly:", usage.weeklyUsed, "%")
                            print("reset:", usage.currentReset ?? "-", "/", usage.weeklyReset ?? "-")
                        } else {
                            print("web: 未取到额度")
                        }
                        print("probe:", GeminiWebSession.probeFileURL.path)
                        done.signal()
                    }
                }
            }
            // AX / WebKit 需要主线程跑起来，这里等结果再退出。
            DispatchQueue.global().async {
                _ = done.wait(timeout: .now() + 45)
                exit(0)
            }
            NSApplication.shared.run()
        }

        if CommandLine.arguments.contains("--gemini-parse-probe") {
            // 用最近抓到的网页文本验证解析（中英文都要认）。
            let text = (try? String(contentsOf: GeminiWebSession.probeFileURL, encoding: .utf8)) ?? ""
            let lines = text.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
            if let usage = GeminiUsageReader.parse(lines) {
                print("解析成功: current=\(usage.currentUsed)% weekly=\(usage.weeklyUsed)%")
                print("reset: \(usage.currentReset ?? "-") / \(usage.weeklyReset ?? "-")")
                let result = QuotaCollector.geminiResult(from: usage)
                for segment in result.segments {
                    let reset = segment.resetAt.map { date -> String in
                        let formatter = DateFormatter()
                        formatter.dateFormat = "M/d HH:mm"
                        return formatter.string(from: date)
                    } ?? "-"
                    print("窗口 \(segment.name): 余 \(Int(segment.remainingPercent.rounded()))% "
                          + "重置 \(reset)")
                }
            } else {
                print("解析失败")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--gemini-web-login") {
            // 打开登录窗口，登录成功后读一次用量并退出（诊断用）。
            NSApplication.shared.setActivationPolicy(.accessory)
            DispatchQueue.main.async {
                GeminiWebSession.shared.presentLogin {
                    print("登录成功")
                    GeminiWebSession.shared.refresh { usage in
                        if let usage {
                            print("current:", usage.currentUsed, "%", "weekly:", usage.weeklyUsed, "%")
                            print("reset:", usage.currentReset ?? "-", "/", usage.weeklyReset ?? "-")
                        } else {
                            print("web: 未取到额度，见 \(GeminiWebSession.probeFileURL.path)")
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                    }
                }
            }
            NSApplication.shared.run()
        }

        if CommandLine.arguments.contains("--workbuddy-web-probe") {
            // 网页会话诊断：看是否已登录、额度接口取到什么数据。
            NSApplication.shared.setActivationPolicy(.accessory)
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                WorkBuddyWebSession.shared.hasSession { loggedIn in
                    print("web session:", loggedIn ? "已登录" : "未登录")
                    WorkBuddyWebSession.shared.refresh { segments, detail in
                        if let segments {
                            print("detail:", detail ?? "-")
                            for segment in segments {
                                print("\(segment.name):", Int(segment.remainingPercent.rounded()), "%")
                            }
                        } else {
                            print("web: 未取到额度")
                        }
                        print("probe:", WorkBuddyWebSession.probeFileURL.path)
                        done.signal()
                    }
                }
            }
            DispatchQueue.global().async {
                _ = done.wait(timeout: .now() + 45)
                exit(0)
            }
            NSApplication.shared.run()
        }

        if CommandLine.arguments.contains("--workbuddy-web-login") {
            // 打开登录窗口，登录成功后读一次额度并退出（诊断用）。
            NSApplication.shared.setActivationPolicy(.accessory)
            DispatchQueue.main.async {
                WorkBuddyWebSession.shared.presentLogin {
                    print("登录成功")
                    WorkBuddyWebSession.shared.refresh { segments, detail in
                        if let segments {
                            print("detail:", detail ?? "-")
                            for segment in segments {
                                print("\(segment.name):", Int(segment.remainingPercent.rounded()), "%")
                            }
                        } else {
                            print("web: 未取到额度，见 \(WorkBuddyWebSession.probeFileURL.path)")
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { exit(0) }
                    }
                }
            }
            NSApplication.shared.run()
        }

        // 离线回放网页诊断样本，用于核对接口字段变化后的解析结果。
        if let fixtureIndex = CommandLine.arguments.firstIndex(of: "--workbuddy-parse-fixture"),
           fixtureIndex + 1 < CommandLine.arguments.count,
           let data = try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[fixtureIndex + 1])),
           let payload = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let usage = WorkBuddyWebSession.parse(payload) {
                print("detail:", usage.detail)
                for segment in usage.segments {
                    let reset = segment.resetAt.map { ISO8601DateFormatter().string(from: $0) } ?? "-"
                    print("\(segment.name): \(Int(segment.remainingPercent.rounded()))% "
                          + "note=\(segment.note ?? "-") reset=\(reset)")
                }
            } else {
                print("parse: 失败")
            }
            exit(0)
        }

        if CommandLine.arguments.contains("--print-once") {
            printDiagnosticSnapshot()
            exit(0)
        }

        if CommandLine.arguments.contains("--render-panel") {
            renderPanelDiagnostic()
            exit(0)
        }

        if CommandLine.arguments.contains("--render-floating-settings") {
            renderFloatingSettingsDiagnostic()
            exit(0)
        }

        if CommandLine.arguments.contains("--render-compact") {
            renderCompactDiagnostic()
            exit(0)
        }

        if CommandLine.arguments.contains("--hover-probe") {
            hoverProbeDiagnostic()
            exit(0)
        }

        if CommandLine.arguments.contains("--render-detail") {
            renderDetailDiagnostic()
            exit(0)
        }

        if CommandLine.arguments.contains("--render-ai-settings") {
            renderSettingsDiagnostic(page: "ai")
            exit(0)
        }

        if CommandLine.arguments.contains("--render-progress-settings") {
            renderSettingsDiagnostic(page: "progress")
            exit(0)
        }

        if CommandLine.arguments.contains("--render-settings") {
            renderSettingsDiagnostic(page: "main")
            exit(0)
        }

        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }

    private static func renderPanelDiagnostic() {
        let panel = MetricPanelView()
        // 与顶部菜单保持一致：固定横向进度条；--ring 用于核对圆环形态不回归
        var style = ProgressStyleStore.shared.style
        style.shape = CommandLine.arguments.contains("--ring") ? .ring : .bar
        panel.progressStyle = style
        panel.refreshInterval = 3
        var snapshot = Snapshot()
        // 示意数据：贴近真实状态，便于核对健康 / 警告 / 告警三种语义色
        let defaults = AIProvider.defaults()
        snapshot.activeProviderID = defaults[0].id
        snapshot.aiProviders = [
            AIProviderState(provider: defaults[0], remainingPercent: 42,
                            detail: "5 小时 / 周额度自动采集",
                            segments: [
                                QuotaSegment(name: "5 小时", remainingPercent: 100,
                                             resetAt: Date().addingTimeInterval(4 * 3600)),
                                QuotaSegment(name: "周", remainingPercent: 42,
                                             resetAt: Date().addingTimeInterval(3 * 86400))
                            ]),
            AIProviderState(provider: defaults[1], remainingPercent: 65,
                            detail: "积分 2,639.61",
                            segments: [
                                {
                                    var segment = QuotaSegment(name: "积分", remainingPercent: 65,
                                                               resetAt: Date().addingTimeInterval(9 * 86400))
                                    segment.note = "剩余 2586.85 / 总计 3951 积分"
                                    segment.balanceText = "2,639.61"
                                    return segment
                                }()
                            ]),
            AIProviderState(provider: defaults[2], remainingPercent: 91,
                            detail: "Gemini 应用账号额度",
                            segments: [
                                QuotaSegment(name: "Gemini 3 Pro", remainingPercent: 91,
                                             resetAt: Date().addingTimeInterval(6 * 3600)),
                                QuotaSegment(name: "Gemini 3 Flash", remainingPercent: 96,
                                             resetAt: Date().addingTimeInterval(6 * 3600))
                            ]),
            AIProviderState(provider: defaults[3], remainingPercent: 73,
                            detail: "Gemini 模型额度",
                            segments: [
                                QuotaSegment(name: "周", remainingPercent: 73,
                                             resetAt: Date().addingTimeInterval(3 * 86400)),
                                QuotaSegment(name: "5 小时", remainingPercent: 96,
                                             resetAt: Date().addingTimeInterval(2 * 3600))
                            ])
        ]
        // --live：用真实采集结果渲染，核对面板上的实际数字
        if CommandLine.arguments.contains("--live") {
            let store = AIQuotaStore.shared
            snapshot.aiProviders = QuotaCollector.shared.collect(store.providers)
            snapshot.activeProviderID = store.activeProviderID
        }
        panel.snapshot = snapshot

        let scale: CGFloat = 2
        let width = Int(panel.frame.width * scale)
        let height = Int(panel.frame.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return }

        NSGraphicsContext.saveGraphicsState()
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        panel.draw(panel.bounds)
        // 自绘内容之外再补一遍子视图（右上角图标按钮），否则预览里看不到它们。
        panel.layoutSubtreeIfNeeded()
        let previousAppearance = NSAppearance.current
        NSAppearance.current = NSAppearance(named: .darkAqua)
        for subview in panel.subviews {
            context.saveGraphicsState()
            let origin = subview.frame.origin
            context.cgContext.translateBy(x: origin.x, y: origin.y)
            subview.draw(subview.bounds)
            context.restoreGraphicsState()
        }
        NSAppearance.current = previousAppearance
        NSGraphicsContext.restoreGraphicsState()

        let url = URL(fileURLWithPath: "/tmp/pulse_panel_preview.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("面板预览已输出: \(url.path) (\(width)x\(height))")
    }

    /// 离屏渲染悬浮窗设置页，便于在窗口无法前置时核对布局。
    private static func renderFloatingSettingsDiagnostic() {
        let settings = SettingsWindowController(
            store: AIQuotaStore.shared,
            refreshInterval: 3,
            floatingConfig: FloatingConfigStore.shared.config,
            onSave: { _ in }
        )
        settings.presentFloating()
        guard let window = settings.window, let content = window.contentView else { return }
        window.layoutIfNeeded()
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        let url = URL(fileURLWithPath: "/tmp/pulse_floating_settings_offscreen.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("悬浮窗设置页预览已输出: \(url.path)")
    }

    /// 离屏渲染简洁悬浮窗，核对宽度与图标/余量排版。
    private static func renderCompactDiagnostic() {
        let view = FloatingCompactView()
        var snapshot = Snapshot()
        let defaults = AIProvider.defaults()
        let samples: [Double] = [42, 100, 8, 74]
        snapshot.aiProviders = defaults.enumerated().map { index, provider in
            var segments: [QuotaSegment] = []
            if provider.id == "workbuddy" {
                var segment = QuotaSegment(name: "积分", remainingPercent: 65)
                segment.balanceText = "2,639.61"
                segments = [segment]
            }
            return AIProviderState(provider: provider,
                                   remainingPercent: samples[index % samples.count],
                                   detail: "示意",
                                   segments: segments)
        }
        view.snapshot = snapshot

        let size = view.intrinsicContentSize
        let container = NSView(frame: NSRect(x: 0, y: 0,
                                            width: size.width + 12, height: size.height + 12))
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor(calibratedRed: 0.09, green: 0.09, blue: 0.11,
                                                   alpha: 1).cgColor
        view.frame = NSRect(x: 6, y: 6, width: size.width, height: size.height)
        container.addSubview(view)
        container.layoutSubtreeIfNeeded()
        // cacheDisplay 会按视图自身坐标系渲染，翻转视图的顶部行顺序与真机一致。
        guard let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds) else { return }
        container.cacheDisplay(in: container.bounds, to: rep)

        let url = URL(fileURLWithPath: "/tmp/pulse_compact_preview.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("简洁悬浮窗预览: \(url.path) 内容 \(Int(size.width))x\(Int(size.height)) 窗口 \(Int(size.width) + 12)x\(Int(size.height) + 12)")
    }

    /// 离屏核对悬停明细：逐行模拟悬停，输出明细面板的落位与尺寸。
    private static func hoverProbeDiagnostic() {
        let controller = FloatingWindowController(onRefresh: {})
        var config = FloatingConfigStore.shared.config
        config.enabled = true
        config.visible = true
        config.compact = true
        config.dock = .right
        controller.apply(config)

        var snapshot = Snapshot()
        let defaults = AIProvider.defaults()
        snapshot.activeProviderID = defaults[0].id
        snapshot.aiProviders = [
            AIProviderState(provider: defaults[0], remainingPercent: 42, detail: "",
                            segments: [
                                QuotaSegment(name: "5 小时", remainingPercent: 100,
                                             resetAt: Date().addingTimeInterval(4 * 3600)),
                                QuotaSegment(name: "周", remainingPercent: 42,
                                             resetAt: Date().addingTimeInterval(3 * 86400))
                            ]),
            AIProviderState(provider: defaults[1], remainingPercent: 100, detail: "",
                            segments: [
                                QuotaSegment(name: "周", remainingPercent: 100,
                                             resetAt: Date().addingTimeInterval(5 * 86400))
                            ]),
            AIProviderState(provider: defaults[2], remainingPercent: 73, detail: "",
                            segments: [
                                QuotaSegment(name: "周", remainingPercent: 73,
                                             resetAt: Date().addingTimeInterval(2 * 86400)),
                                QuotaSegment(name: "5 小时", remainingPercent: 97,
                                             resetAt: Date().addingTimeInterval(3600))
                            ]),
            AIProviderState(provider: defaults[3], remainingPercent: -1,
                            detail: "WorkBuddy 未提供本机额度接口")
        ]
        controller.updateSnapshot(snapshot)
        for row in 0..<snapshot.aiProviders.count {
            print(controller.debugHover(row: row))
        }
    }

    /// 离屏渲染设置页（ai = AI 配置页），便于在窗口无法前置时核对布局。
    private static func renderSettingsDiagnostic(page: String) {
        let settings = SettingsWindowController(
            store: AIQuotaStore.shared,
            refreshInterval: 3,
            floatingConfig: FloatingConfigStore.shared.config,
            onSave: { _ in }
        )
        if page == "ai" {
            settings.presentAIConfig()
        } else if page == "progress" {
            settings.presentProgressStyle()
        } else {
            settings.present()
        }
        guard let window = settings.window, let content = window.contentView else { return }
        window.layoutIfNeeded()
        content.layoutSubtreeIfNeeded()
        guard let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
        content.cacheDisplay(in: content.bounds, to: rep)
        let url = URL(fileURLWithPath: "/tmp/pulse_settings_\(page).png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("设置页预览: \(url.path) (\(Int(content.bounds.width))x\(Int(content.bounds.height)))")
    }

    /// 离屏渲染悬停明细卡片，核对多窗口额度项的排版。
    private static func renderDetailDiagnostic() {
        let view = QuotaDetailView()
        var segment = QuotaSegment(name: "积分", remainingPercent: 65,
                                   resetAt: Date().addingTimeInterval(9 * 86400))
        segment.note = "剩余 2586.85 / 总计 3951 积分"
        segment.balanceText = "2,639.61"
        view.update(providerID: "workbuddy", name: "WorkBuddy",
                    segments: [segment], overall: 65)
        let size = view.intrinsicContentSize
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let url = URL(fileURLWithPath: "/tmp/pulse_detail_preview.png")
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
        print("明细预览: \(url.path) \(Int(size.width))x\(Int(size.height))")
    }

    private static func printDiagnosticSnapshot() {
        let store = AIQuotaStore.shared
        print("当前 AI: \(AIProviderRegistry.displayName(for: store.activeProviderID))")
        for state in QuotaCollector.shared.collect(store.providers) {
            let marker = state.provider.id == store.activeProviderID ? " [当前]" : ""
            let percent = state.remainingPercent >= 0
                ? "\(Int(state.remainingPercent))%" : "—"
            print("AI 余量 · \(state.provider.name): 余 \(percent) · \(state.detail)\(marker)")
            if !state.segments.isEmpty {
                let summary = state.segments.map { segment -> String in
                    let value = segment.remainingPercent >= 0
                        ? "\(Int(segment.remainingPercent))%" : "—"
                    let reset = segment.resetAt.map { date -> String in
                        let formatter = DateFormatter()
                        formatter.dateFormat = "M/d HH:mm"
                        return " 重置 " + formatter.string(from: date)
                    } ?? ""
                    return "\(segment.name) \(value)\(reset)"
                }.joined(separator: " · ")
                print("  额度窗口: \(summary)")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = AIQuotaStore.shared
    private let panel = MetricPanelView()

    private var statusItem: NSStatusItem!
    /// 面板用 NSPopover 承载。之前塞进 NSMenu 的自定义 view 在「保存设置后重建菜单」时
    /// 会丢掉内容，只剩一片空白，换 popover 后不再受 NSMenu 的复用逻辑影响。
    private lazy var popover: NSPopover = {
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = panelController
        return popover
    }()
    private lazy var panelController: NSViewController = {
        let controller = NSViewController()
        controller.view = panel
        return controller
    }()
    private var timer: Timer?
    /// 刷新间隔：设置页保存后重启仍记住。非法值回退到 3 秒。
    private static let allowedIntervals: [TimeInterval] = [2, 3, 5, 10, 30]
    private var interval: TimeInterval = {
        let saved = UserDefaults.standard.double(forKey: "pulse.refreshInterval")
        return allowedIntervals.contains(where: { abs($0 - saved) < 0.01 }) ? saved : 3
    }()
    private var snapshot = Snapshot()
    private var collecting = false
    /// 采集进行中又收到刷新请求时记一笔，采集完成后立刻补刷，避免登录/手动刷新被吞掉。
    private var pendingRefresh = false
    /// 用量页被打开时被动抓一次（零打扰）；不主动开窗，不抢焦点。
    private var geminiWatcher: Timer?
    private var geminiWebTimer: Timer?
    private var lastGeminiSignature: String?
    private var workBuddyWebTimer: Timer?
    private var lastWorkBuddySignature: String?
    /// 单次网页读取约 2.5 秒，刷新间隔最小时会重叠。用标志串行化，
    /// force 请求（登录/手动）排队等当前读取结束后补跑，避免会话请求互相覆盖。
    private var geminiWebPolling = false
    private var geminiWebPendingForce = false
    private var workBuddyWebPolling = false
    private var workBuddyWebPendingForce = false
    private var settings: SettingsWindowController?
    private lazy var floating: FloatingWindowController = FloatingWindowController { [weak self] in
        QuotaCollector.shared.invalidateCache()
        self?.refresh()
    }
    private let floatingStore = FloatingConfigStore.shared
    private let progressStore = ProgressStyleStore.shared

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.toolTip = "\(AppBrand.displayName) · AI 额度监测"
        // 先占住位置，避免采集完成前状态项宽度为 0、在菜单栏上看不见。
        statusItem.button?.title = AppBrand.displayName

        panel.refreshInterval = interval
        panel.progressStyle = menuProgressStyle
        panel.onRefresh = { [weak self] in
            // 手动刷新要真的重新采集：清掉 5 分钟缓存，再用网页会话取一次 Gemini。
            QuotaCollector.shared.invalidateCache()
            GeminiWebSession.shared.refresh { _ in
                DispatchQueue.main.async { self?.refresh() }
            }
        }
        wirePanelActions()
        // 先铺一份占位数据，让菜单项在首次弹出前就拿到最终尺寸；
        // 否则打开菜单后数据回来一 resize，NSMenu 会留下整片未重绘的空白。
        panel.snapshot = placeholderSnapshot()
        buildMenu()
        floating.apply(floatingStore.config)
        scheduleTimer()
        startGeminiWatcher()
        startGeminiWebWatcher()
        startWorkBuddyWebWatcher()
        NotificationCenter.default.addObserver(forName: .pulseGeminiWebDidLogin,
                                               object: nil, queue: .main) { [weak self] _ in
            // 登录后数据已在网页会话缓存里：让采集缓存失效并立即刷新界面。
            // 不能再走 pollGeminiWeb——它会重复加载网页，且不保证刷新到界面。
            QuotaCollector.shared.invalidateCache()
            self?.refresh()
        }
        NotificationCenter.default.addObserver(forName: .pulseWorkBuddyWebDidLogin,
                                               object: nil, queue: .main) { [weak self] _ in
            // 同上：清掉 QuotaCollector 的 5 分钟缓存，否则采集会复用登录前的旧结果，
            // 快照和菜单栏都不会更新（登录成功却看不到新积分的根因）。
            QuotaCollector.shared.invalidateCache()
            self?.refresh()
        }
        refresh()
        if CommandLine.arguments.contains("--settings") {
            openSettings()
        } else if CommandLine.arguments.contains("--floating-settings") {
            openFloatingSettings()
        }
        if CommandLine.arguments.contains("--menu-probe") {
            runMenuProbe()
        }
    }

    /// 诊断：用真实鼠标事件点状态项，走系统命中测试，复现用户操作路径。
    private func clickStatusItemByMouse() {
        guard let button = statusItem.button, let window = button.window else {
            print("PROBE no status button")
            return
        }
        let rect = window.convertToScreen(button.convert(button.bounds, to: nil))
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let point = CGPoint(x: rect.midX, y: mainHeight - rect.midY)
        print("PROBE click at \(point) rect=\(rect)")
        let source = CGEventSource(stateID: .hidSystemState)
        CGEvent(mouseEventSource: source, mouseType: .mouseMoved,
                mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(80_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseDown,
                mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
        usleep(50_000)
        CGEvent(mouseEventSource: source, mouseType: .leftMouseUp,
                mouseCursorPosition: point, mouseButton: .left)?.post(tap: .cghidEventTap)
    }

    /// 诊断：自动点开状态项菜单并截图，用来复现「菜单面板空白」。
    private func runMenuProbe() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            guard let self else { return }
            print("PROBE before: frame=\(self.panel.frame) bounds=\(self.panel.bounds) "
                  + "hidden=\(self.panel.isHidden) alpha=\(self.panel.alphaValue) "
                  + "superview=\(String(describing: self.panel.superview)) "
                  + "needsDisplay=\(self.panel.needsDisplay) "
                  + "popoverShown=\(self.popover.isShown)")
            NSApplication.shared.activate(ignoringOtherApps: true)
            self.statusItem.button?.performClick(nil)
        }
        // 复现用户路径：打开 → 相当于点「保存」重建菜单 → 关掉 → 再打开。
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
            guard let self else { return }
            self.buildMenu()
            self.popover.performClose(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.9) { [weak self] in
            self?.statusItem.button?.performClick(nil)
        }
        // 采集通常要 20 秒左右，需要看真实数值时设 PULSE_PROBE_DELAY=22。
        let shotDelay = Double(ProcessInfo.processInfo.environment["PULSE_PROBE_DELAY"] ?? "") ?? 4
        DispatchQueue.global().asyncAfter(deadline: .now() + shotDelay) { [weak self] in
            guard let self else { return }
            print("PROBE during: frame=\(self.panel.frame) bounds=\(self.panel.bounds) "
                  + "superview=\(String(describing: self.panel.superview)) "
                  + "window=\(String(describing: self.panel.window)) "
                  + "needsDisplay=\(self.panel.needsDisplay)")
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            // 直接拍菜单窗口本身，避免菜单开在另一块屏幕上拍空。
            if let number = self.panel.window?.windowNumber, number > 0 {
                task.arguments = ["-x", "-o", "-l", "\(number)", "/tmp/pulse_menu_probe.png"]
            } else {
                task.arguments = ["-x", "-D", "2", "/tmp/pulse_menu_probe.png"]
            }
            try? task.run()
            task.waitUntilExit()
            exit(0)
        }
    }

    /// 顶部菜单固定使用横向进度条，悬浮窗仍按用户保存的样式展示。
    private var menuProgressStyle: ProgressStyle {
        var style = progressStore.style
        style.shape = .bar
        return style
    }

    /// 采集完成前的占位快照：只用于撑出菜单面板的最终尺寸，数值一律显示「—」。
    private func placeholderSnapshot() -> Snapshot {
        var snapshot = Snapshot()
        snapshot.activeProviderID = store.activeProviderID
        snapshot.aiProviders = store.providers.filter(\.enabled).map { provider in
            AIProviderState(provider: provider,
                            remainingPercent: unknownPercent,
                            detail: "正在读取额度…")
        }
        return snapshot
    }

    private func buildMenu() {
        // 状态项直接弹 popover，不再挂 NSMenu。
        statusItem.menu = nil
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(togglePanel)
        button.sendAction(on: [.leftMouseUp])
        if panel.superview == nil {
            panel.onSizeChange = { [weak self] size in
                guard let self, self.popover.isShown else { return }
                if self.popover.contentSize != size { self.popover.contentSize = size }
            }
        }
    }

    @objc private func togglePanel() {
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        showPanel()
    }

    private func showPanel() {
        guard let button = statusItem.button else { return }
        panel.prepareForMenuPresentation()
        popover.contentSize = panel.frame.size
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    /// 设置与退出收进面板右上角的两个图标，面板本身就是全部内容。
    private func wirePanelActions() {
        panel.onSettings = { [weak self] in
            self?.popover.performClose(nil)
            self?.openSettings()
        }
        panel.onQuit = { [weak self] in
            self?.popover.performClose(nil)
            self?.quit()
        }
    }

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(timeInterval: interval, target: self,
                                     selector: #selector(refresh), userInfo: nil, repeats: true)
        RunLoop.main.add(timer!, forMode: .common)
    }

    /// 每 5 秒瞄一眼 Gemini 的「用量限额」页；页面没打开时几乎无开销。
    private func startGeminiWatcher() {
        geminiWatcher?.invalidate()
        geminiWatcher = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            self?.pollGeminiUsagePage()
        }
        RunLoop.main.add(geminiWatcher!, forMode: .common)
    }

    /// 网页会话读取频率跟随设置的「自动刷新间隔」（2/3/5/10/30 秒）。
    /// 只在 Pulse 自己的隐藏 webview 里加载页面，不会开窗、不抢焦点。
    private func startGeminiWebWatcher() {
        geminiWebTimer?.invalidate()
        geminiWebTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.pollGeminiWeb(force: false)
        }
        RunLoop.main.add(geminiWebTimer!, forMode: .common)
        // 启动后先读一次，让数字尽快可用。
        DispatchQueue.main.asyncAfter(deadline: .now() + min(interval, 8)) { [weak self] in
            self?.pollGeminiWeb(force: false)
        }
    }

    /// `force` 为真时忽略「数值没变」的判断，用于刚登录完的即时同步。
    private func pollGeminiWeb(force: Bool) {
        // 上次读取还没结束：定时 tick 直接跳过；force 请求排队等结束后补跑，
        // 避免并发刷新同一个 webview 导致会话请求互相覆盖。
        if geminiWebPolling {
            if force { geminiWebPendingForce = true }
            return
        }
        geminiWebPolling = true
        GeminiWebSession.shared.hasSession { [weak self] loggedIn in
            guard let self else { return }
            guard loggedIn else { self.finishGeminiPoll(); return }
            let previous = GeminiWebSession.shared.cachedUsage(maxAge: 24 * 60 * 60)
            GeminiWebSession.shared.refresh { usage in
                defer { self.finishGeminiPoll() }
                guard let usage else { return }
                // 重置点也要参与比对：额度用尽后回到同一百分比时，时间仍会推进。
                let changed = previous?.currentUsed != usage.currentUsed
                    || previous?.weeklyUsed != usage.weeklyUsed
                    || previous?.currentReset != usage.currentReset
                    || previous?.weeklyReset != usage.weeklyReset
                if force || changed {
                    // 数值变了先清采集缓存，否则 refresh 会复用旧结果，界面不更新。
                    QuotaCollector.shared.invalidateCache()
                    DispatchQueue.main.async { self.refresh() }
                }
            }
        }
    }

    private func finishGeminiPoll() {
        geminiWebPolling = false
        if geminiWebPendingForce {
            geminiWebPendingForce = false
            DispatchQueue.main.async { [weak self] in self?.pollGeminiWeb(force: true) }
        }
    }

    /// WorkBuddy 网页会话读取频率同样跟随设置的「自动刷新间隔」，全程静默。
    private func startWorkBuddyWebWatcher() {
        workBuddyWebTimer?.invalidate()
        workBuddyWebTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.pollWorkBuddyWeb(force: false)
        }
        RunLoop.main.add(workBuddyWebTimer!, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + min(interval, 10)) { [weak self] in
            self?.pollWorkBuddyWeb(force: false)
        }
    }

    private func pollWorkBuddyWeb(force: Bool) {
        if workBuddyWebPolling {
            if force { workBuddyWebPendingForce = true }
            return
        }
        workBuddyWebPolling = true
        WorkBuddyWebSession.shared.hasSession { [weak self] loggedIn in
            guard let self else { return }
            guard loggedIn else { self.finishWorkBuddyPoll(); return }
            WorkBuddyWebSession.shared.refresh { segments, _ in
                defer { self.finishWorkBuddyPoll() }
                guard let segments else { return }
                // 用积分余额而不是百分比做指纹：2594 与 2596 都是 67%，
                // 只看百分比会漏掉真实变化，界面就一直停在旧快照。
                let signature = segments.map { segment in
                    let value = segment.balanceText ?? "\(Int(segment.remainingPercent.rounded()))"
                    return "\(segment.name)=\(value)"
                }.joined(separator: "|")
                guard force || signature != self.lastWorkBuddySignature else { return }
                self.lastWorkBuddySignature = signature
                // 数值变了必须清掉采集缓存，否则 collect 复用 5 分钟前的旧结果，
                // 快照和菜单栏都不更新（登录了却看不到新积分的根因）。
                QuotaCollector.shared.invalidateCache()
                DispatchQueue.main.async { self.refresh() }
            }
        }
    }

    private func finishWorkBuddyPoll() {
        workBuddyWebPolling = false
        if workBuddyWebPendingForce {
            workBuddyWebPendingForce = false
            DispatchQueue.main.async { [weak self] in self?.pollWorkBuddyWeb(force: true) }
        }
    }

    private func pollGeminiUsagePage() {
        guard !collecting,
              GeminiUsageReader.isTrusted,
              GeminiUsageReader.geminiProcess() != nil,
              let usage = GeminiUsageReader.readVisible() else { return }
        let signature = "\(usage.currentUsed)|\(usage.weeklyUsed)"
        guard signature != lastGeminiSignature else { return }
        lastGeminiSignature = signature
        refresh()
    }

    private func apply(_ changes: SettingsChanges) {
        if store.activeProviderID != changes.activeProviderID {
            store.activate(changes.activeProviderID)
        }
        interval = changes.refreshInterval
        UserDefaults.standard.set(interval, forKey: "pulse.refreshInterval")
        panel.refreshInterval = interval
        let style = progressStore.save(changes.progressStyle)
        panel.progressStyle = menuProgressStyle
        floating.applyProgressStyle(style)
        floatingStore.save(changes.floating)
        floating.apply(changes.floating)
        scheduleTimer()
        // Gemini / WorkBuddy 网页读取跟随同一刷新间隔，改设置后立即按新频率跑。
        startGeminiWebWatcher()
        startWorkBuddyWebWatcher()
        buildMenu()
        updateStatusTitle()
        refresh()
    }

    @objc private func openFloatingSettings() {
        settings = makeSettingsController()
        settings?.presentFloating()
    }

    @objc private func openProgressStyleSettings() {
        settings = makeSettingsController()
        settings?.presentProgressStyle()
    }

    @objc private func refresh() {
        // 正在采集时不直接丢弃：记下待刷新，采集完成后再跑一轮，
        // 否则登录成功/手动刷新撞上一次采集就永远看不到新数据。
        guard !collecting else { pendingRefresh = true; return }
        collecting = true

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }

            var snapshot = Snapshot()
            snapshot.aiProviders = QuotaCollector.shared.collect(self.store.providers)
            snapshot.displayItems = self.store.displayItems
            snapshot.activeProviderID = self.store.activeProviderID

            DispatchQueue.main.async {
                self.snapshot = snapshot
                self.panel.snapshot = snapshot
                self.floating.updateSnapshot(snapshot)
                self.updateStatusTitle()
                self.collecting = false
                if self.pendingRefresh {
                    self.pendingRefresh = false
                    self.refresh()
                }
            }
        }
    }

    private func updateStatusTitle() {
        // 优先显示当前激活的 AI；若该服务未启用，回退到余量最低（有数据）的服务。
        let active = snapshot.aiProviders.first { $0.provider.id == store.activeProviderID }
        let known = snapshot.aiProviders.filter { $0.remainingPercent.isFinite && $0.remainingPercent >= 0 }
        let shown = active ?? known.min(by: { $0.remainingPercent < $1.remainingPercent })
        if let shown {
            let percent = shown.remainingPercent
            // WorkBuddy 这类按积分计量的服务直接显示积分数，不显示百分比。
            // 菜单栏位置紧张：只留整数、不加千位分隔符（2544），避免整项被系统折叠。
            let balance = shown.segments.compactMap(\.balanceText).first
            let text: String
            if let balance {
                let digits = balance.filter { $0.isNumber || $0 == "." }
                text = String(digits.split(separator: ".").first ?? "")
            } else {
                text = percent.isFinite && percent >= 0
                    ? "\(Int(min(100, percent).rounded()))%" : "—"
            }
            statusItem.button?.title = text
            statusItem.button?.toolTip = "\(AppBrand.displayName) · \(shown.provider.name) 余量 \(balance ?? text)"
        } else {
            statusItem.button?.title = AppBrand.displayName
            statusItem.button?.toolTip = "\(AppBrand.displayName) · AI 额度监测"
        }
    }

    private func makeSettingsController() -> SettingsWindowController {
        SettingsWindowController(store: store,
                                 refreshInterval: interval,
                                 floatingConfig: floatingStore.config) { [weak self] changes in
            QuotaCollector.shared.invalidateCache()
            self?.apply(changes)
        }
    }

    @objc func openSettings() {
        settings = makeSettingsController()
        settings?.present()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }
}
