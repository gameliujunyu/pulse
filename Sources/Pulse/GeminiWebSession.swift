import AppKit
import WebKit

/// Pulse 自己的 Gemini 网页会话。
///
/// 为什么不复用现有登录态：
/// - 浏览器 / 其他 App 的 cookie 落在 `~/Library/Cookies`，受「完全磁盘访问」保护，
///   读取它等于提取用户凭据，不做；
/// - Gemini 应用走的是原生 OAuth，WebKit 数据目录里没有落盘的会话 cookie。
///
/// 所以这里由 Pulse 自己托管一个 `WKWebView`，用户登录一次后会话留在 Pulse 的默认数据仓库里。
/// 之后读额度只是「加载用量页 + 取页面文本」，既不用开设置窗，也不依赖辅助功能。
final class GeminiWebSession: NSObject {
    static let shared = GeminiWebSession()

    static let homeURL = URL(string: "https://gemini.google.com/app")!
    static let usageURL = URL(string: "https://gemini.google.com/usage")!

    /// WKWebView 默认 UA 缺 `Version/… Safari/…`，Google 会当成不安全浏览器；
    /// 换成正常的 Safari UA，登录页才不会被拦。
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"

    /// 页面文本落盘位置，方便排查解析问题。
    static var probeFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pulse/gemini-web-probe.txt")
    }

    private var webView: WKWebView?
    private var window: NSWindow?
    private var loginWindow: NSWindow?
    private var loginTimer: Timer?

    private var pendingCompletion: ((String?, URL?) -> Void)?
    private var settleTimer: Timer?
    private var timeoutTimer: Timer?
    private var pendingToken = 0
    private var settleDelay: TimeInterval = 3

    private let lock = NSLock()
    private var cached: GeminiUsageReader.Usage?

    // MARK: - 会话状态

    /// 是否存在已登录的 Google 会话（`__Secure-1PSID` 只在登录后才会下发）。
    func hasSession(_ completion: @escaping (Bool) -> Void) {
        onMain {
            let store = self.hostWebView().configuration.websiteDataStore
            store.httpCookieStore.getAllCookies { cookies in
                let loggedIn = cookies.contains { cookie in
                    cookie.domain.contains("google.com")
                        && (cookie.name == "__Secure-1PSID"
                            || cookie.name == "__Secure-3PSID"
                            || cookie.name == "SID")
                }
                DispatchQueue.main.async { completion(loggedIn) }
            }
        }
    }

    /// 最近一次通过网页读到的额度；超过 `maxAge` 视为过期。
    func cachedUsage(maxAge: TimeInterval) -> GeminiUsageReader.Usage? {
        lock.lock()
        defer { lock.unlock() }
        guard let usage = cached, Date().timeIntervalSince(usage.capturedAt) <= maxAge else {
            return nil
        }
        return usage
    }

    private func store(_ usage: GeminiUsageReader.Usage) {
        lock.lock()
        cached = usage
        lock.unlock()
    }

    // MARK: - 登录

    /// 打开登录窗口，登录成功后自动关窗并把用量页读一遍。
    func presentLogin(onSuccess: (() -> Void)? = nil) {
        onMain {
            if let existing = self.loginWindow {
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let view = self.hostWebView()
            let window = self.makeWindow(title: "登录 Gemini")
            self.window?.close()
            self.window = window
            self.loginWindow = window
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            view.load(URLRequest(url: Self.homeURL))
            self.startLoginPolling(onSuccess: onSuccess)
        }
    }

    private func startLoginPolling(onSuccess: (() -> Void)?) {
        loginTimer?.invalidate()
        let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.hasSession { loggedIn in
                guard loggedIn else { return }
                timer.invalidate()
                self.loginTimer = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    self.finishLogin(onSuccess: onSuccess)
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        loginTimer = timer
    }

    private func finishLogin(onSuccess: (() -> Void)?) {
        loginWindow?.orderOut(nil)
        loginWindow?.close()
        loginWindow = nil
        loginTimer?.invalidate()
        loginTimer = nil
        // 登录完顺手读一次，立刻把数字填上。
        refresh { _ in
            NotificationCenter.default.post(name: .pulseGeminiWebDidLogin, object: nil)
            onSuccess?()
        }
    }

    // MARK: - 读取用量

    /// 后台读一次用量：登录态有效就更新缓存，失败静默返回 nil。
    func refresh(completion: ((GeminiUsageReader.Usage?) -> Void)? = nil) {
        hasSession { loggedIn in
            guard loggedIn else {
                completion?(nil)
                return
            }
            self.loadText(url: Self.usageURL, settle: 3.5, timeout: 30) { text, url in
                let usage = text.flatMap { Self.parse($0) }
                if let usage { self.store(usage) }
                self.dumpProbe(text: text, url: url, usage: usage)
                completion?(usage)
            }
        }
    }

    /// 把页面文本写到磁盘，解析失败时可以直接看原文定位。
    private func dumpProbe(text: String?, url: URL?, usage: GeminiUsageReader.Usage?) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines = ["# \(stamp)", "# url: \(url?.absoluteString ?? "-")"]
        if let usage {
            lines.append("# parsed: 当前已用 \(usage.currentUsed)% / 每周已用 \(usage.weeklyUsed)%"
                         + " / reset \(usage.currentReset ?? "-") / \(usage.weeklyReset ?? "-")")
        } else {
            lines.append("# parsed: 失败")
        }
        lines.append("")
        lines.append(text ?? "(空)")
        let body = lines.joined(separator: "\n")
        let url = Self.probeFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? body.write(to: url, atomically: true, encoding: .utf8)
    }

    /// 网页上的措辞和应用内一致（「当前用量」「每周限额」），解析逻辑直接复用。
    static func parse(_ text: String) -> GeminiUsageReader.Usage? {
        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return GeminiUsageReader.parse(lines)
    }

    // MARK: - 加载

    private func loadText(url: URL,
                          settle: TimeInterval,
                          timeout: TimeInterval,
                          completion: @escaping (String?, URL?) -> Void) {
        onMain {
            guard self.pendingCompletion == nil else {
                // 同时只跑一个加载，避免互相覆盖回调。
                completion(nil, nil)
                return
            }
            self.pendingToken += 1
            let token = self.pendingToken
            self.pendingCompletion = completion
            self.settleDelay = settle
            let view = self.hostWebView()
            view.navigationDelegate = self
            view.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: timeout))
            self.timeoutTimer?.invalidate()
            self.timeoutTimer = Timer.scheduledTimer(withTimeInterval: timeout, repeats: false) { _ in
                self.finish(token: token, text: nil)
            }
        }
    }

    private func finish(token: Int, text: String?) {
        guard token == pendingToken, let completion = pendingCompletion else { return }
        pendingCompletion = nil
        settleTimer?.invalidate()
        timeoutTimer?.invalidate()
        completion(text, webView?.url)
    }

    // MARK: - WKWebView 宿主

    private func hostWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 1000, height: 720),
                             configuration: config)
        view.customUserAgent = Self.userAgent
        view.navigationDelegate = self
        webView = view
        return view
    }

    private func makeWindow(title: String) -> NSWindow {
        let view = hostWebView()
        let frame = NSRect(x: 0, y: 0, width: 1000, height: 720)
        let window = NSWindow(contentRect: frame,
                              styleMask: [.titled, .closable, .resizable],
                              backing: .buffered,
                              defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.center()

        let host = NSView(frame: frame)
        view.frame = NSRect(x: 0, y: 34, width: frame.width, height: frame.height - 34)
        view.autoresizingMask = [.width, .height]
        host.addSubview(view)

        let footer = NSTextField(labelWithString: "登录完成后窗口会自动关闭，额度随即同步到菜单栏")
        footer.frame = NSRect(x: 16, y: 10, width: frame.width - 32, height: 16)
        footer.font = .systemFont(ofSize: 11)
        footer.textColor = .secondaryLabelColor
        host.addSubview(footer)

        window.contentView = host
        return window
    }

    private func onMain(_ work: @escaping () -> Void) {
        if Thread.isMainThread { work() } else { DispatchQueue.main.async(execute: work) }
    }
}

extension Notification.Name {
    /// 网页版 Gemini 登录成功，用于触发一次即时同步。
    static let pulseGeminiWebDidLogin = Notification.Name("PulseGeminiWebDidLogin")
}

extension GeminiWebSession: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let token = pendingToken
        guard pendingCompletion != nil else { return }
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: settleDelay, repeats: false) { [weak self] _ in
            guard let self else { return }
            webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, _ in
                let text = value as? String
                if let text, !text.isEmpty {
                    self.finish(token: token, text: text)
                } else {
                    // 单页应用偶尔要再来一帧才有内容。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                        webView.evaluateJavaScript("document.body ? document.body.innerText : ''") { v, _ in
                            self.finish(token: token, text: v as? String)
                        }
                    }
                }
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(token: pendingToken, text: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(token: pendingToken, text: nil)
    }
}
