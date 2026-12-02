import AppKit
import WebKit

/// WorkBuddy 网页会话里的额度读数。
struct WorkBuddyUsage {
    var capturedAt: Date
    var segments: [QuotaSegment]
    var detail: String
    var plan: String?
}

/// Pulse 自己托管的 WorkBuddy 网页会话。
///
/// 和 Gemini 一样：不读浏览器 cookie，也不提取 WorkBuddy.app 的凭据。
/// 用户在 Pulse 的窗口里登录一次，会话留在 Pulse 自己的 WebsiteDataStore，
/// 之后只需静默加载用量页并读取同源的账号额度接口。
final class WorkBuddyWebSession: NSObject {
    static let shared = WorkBuddyWebSession()

    static let homeURL = URL(string: "https://www.workbuddy.cn/")!
    /// 官网用户菜单里的「套餐与用量」。
    static let usageURL = URL(string: "https://www.workbuddy.cn/profile/plans-usage")!

    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
        + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.1 Safari/605.1.15"

    /// 页面与接口原文落盘位置，解析失败时可以直接看原文定位。
    static var probeFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pulse/workbuddy-web-probe.txt")
    }

    /// 登录会话备份：WebKit 的默认存储目录（~/Library/WebKit/<bundle id>）会被
    /// 清理工具当垃圾移走，导致反复掉登录。这里把 cookie 单独导出到应用自己的
    /// 配置目录，启动时若会话丢失就恢复回去，做到「登录一次就长期有效」。
    static var sessionBackupURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pulse/workbuddy-session.json")
    }

    private var webView: WKWebView?
    private var window: NSWindow?
    private var loginWindow: NSWindow?
    private var loginTimer: Timer?
    private var isLoggingIn = false
    private var isReady = false

    private static let handlerName = "pulseWorkBuddy"

    /// WKUserContentController 会强持有 handler，用弱引用代理避免和单例互持。
    private final class MessageProxy: NSObject, WKScriptMessageHandler {
        weak var owner: WorkBuddyWebSession?
        init(owner: WorkBuddyWebSession) { self.owner = owner }
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            owner?.handle(message: message)
        }
    }

    private var pendingSessionCompletion: ((Bool) -> Void)?
    private var pendingCompletion: (([QuotaSegment]?, String?) -> Void)?
    private var pendingToken = 0
    private var settleTimer: Timer?
    private var timeoutTimer: Timer?
    private var sessionTimeoutTimer: Timer?

    private let lock = NSLock()
    private var cached: WorkBuddyUsage?

    // MARK: - 会话状态

    /// 是否已登录：同源的 `/console/accounts` 能取到账号即视为已登录。
    func hasSession(_ completion: @escaping (Bool) -> Void) {
        onMain {
            let view = self.hostWebView()
            // 登录过程中绝不重新加载页面，否则会把用户正在填的登录页冲掉。
            if !self.isLoggingIn, view.url == nil || view.url?.host?.contains("workbuddy") != true {
                self.pendingSessionCompletion = completion
                view.load(URLRequest(url: Self.homeURL))
                return
            }
            // 默认存储被清理工具移走时先自愈：从备份恢复 cookie 再判断。
            self.restoreSessionCookiesIfNeeded { [weak self] restored in
                guard let self else { completion(false); return }
                if restored, view.url?.absoluteString.contains("plans-usage") != true {
                    // 刚恢复会话，重新加载用量页让页面进入已登录态。
                    self.pendingSessionCompletion = completion
                    view.load(URLRequest(url: Self.usageURL,
                                         cachePolicy: .reloadIgnoringLocalCacheData,
                                         timeoutInterval: 30))
                    return
                }
                self.checkAccount(on: view, completion: completion)
            }
        }
    }

    /// 最近一次通过网页读到的额度；超过 `maxAge` 视为过期。
    func cachedUsage(maxAge: TimeInterval) -> WorkBuddyUsage? {
        lock.lock()
        defer { lock.unlock() }
        guard let usage = cached, Date().timeIntervalSince(usage.capturedAt) <= maxAge else {
            return nil
        }
        return usage
    }

    private func store(_ segments: [QuotaSegment], detail: String, plan: String?) {
        lock.lock()
        cached = WorkBuddyUsage(capturedAt: Date(), segments: segments,
                                detail: detail, plan: plan)
        lock.unlock()
    }

    // MARK: - 会话备份

    /// 把 workbuddy 相关的 cookie 导出到自己的配置目录（只存 cookie 属性，不写页面内容）。
    private func backupSessionCookies() {
        let store = hostWebView().configuration.websiteDataStore.httpCookieStore
        store.getAllCookies { cookies in
            let relevant = cookies.filter { cookie in
                cookie.domain.contains("workbuddy") || cookie.domain.contains("codebuddy")
            }
            let items: [[String: Any]] = relevant.compactMap { cookie in
                var item: [String: Any] = ["name": cookie.name, "value": cookie.value,
                                           "domain": cookie.domain, "path": cookie.path]
                if let expires = cookie.expiresDate {
                    item["expires"] = expires.timeIntervalSince1970
                }
                return item
            }
            guard !items.isEmpty else { return }
            let payload: [String: Any] = ["savedAt": Date().timeIntervalSince1970,
                                          "cookies": items]
            guard let data = try? JSONSerialization.data(withJSONObject: payload,
                                                          options: .prettyPrinted) else { return }
            let url = Self.sessionBackupURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    /// 若默认存储里没有登录 cookie，则从备份恢复。用于清理工具移走 WebKit 目录后自愈。
    private func restoreSessionCookiesIfNeeded(completion: @escaping (Bool) -> Void) {
        let store = hostWebView().configuration.websiteDataStore.httpCookieStore
        store.getAllCookies { cookies in
            let hasLogin = cookies.contains { $0.domain.contains("workbuddy") }
            if hasLogin {
                // 返回 false 表示「无需恢复」——调用方据此跳过重载。
                completion(false)
                return
            }
            guard let data = try? Data(contentsOf: Self.sessionBackupURL),
                  let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let items = object["cookies"] as? [[String: Any]] else {
                completion(false)
                return
            }
            let group = DispatchGroup()
            for item in items {
                guard let name = item["name"] as? String,
                      let value = item["value"] as? String,
                      let domain = item["domain"] as? String else { continue }
                var props: [HTTPCookiePropertyKey: Any] = [
                    .name: name, .value: value, .domain: domain,
                    .path: item["path"] as? String ?? "/"
                ]
                if let expires = item["expires"] as? TimeInterval {
                    props[.expires] = Date(timeIntervalSince1970: expires)
                }
                guard let cookie = HTTPCookie(properties: props) else { continue }
                group.enter()
                store.setCookie(cookie) { group.leave() }
            }
            group.notify(queue: .main) { completion(!items.isEmpty) }
        }
    }

    // MARK: - 登录

    /// 打开登录窗口，登录成功后自动关窗并把额度读一遍。
    func presentLogin(onSuccess: (() -> Void)? = nil) {
        onMain {
            if let existing = self.loginWindow {
                existing.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            let view = self.hostWebView()
            let window = self.makeWindow(title: "登录 WorkBuddy")
            self.window?.close()
            self.window = window
            self.loginWindow = window
            self.isLoggingIn = true
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            if view.url?.absoluteString.contains("plans-usage") != true {
                view.load(URLRequest(url: Self.usageURL))
            }
            self.startLoginPolling(onSuccess: onSuccess)
        }
    }

    private func startLoginPolling(onSuccess: (() -> Void)?) {
        loginTimer?.invalidate()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.hasSession { loggedIn in
                guard loggedIn else { return }
                timer.invalidate()
                self.loginTimer = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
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
        isLoggingIn = false
        refresh { _, _ in
            NotificationCenter.default.post(name: .pulseWorkBuddyWebDidLogin, object: nil)
            onSuccess?()
        }
    }

    // MARK: - 读取用量

    /// 后台静默读一次用量：已登录就更新缓存，失败返回 nil。
    func refresh(completion: (([QuotaSegment]?, String?) -> Void)? = nil) {
        onMain {
            guard self.pendingCompletion == nil else {
                completion?(nil, nil)
                return
            }
            self.pendingToken += 1
            let token = self.pendingToken
            self.pendingCompletion = completion
            let view = self.hostWebView()
            view.navigationDelegate = self
            if self.isReady,
               view.url?.absoluteString.contains("plans-usage") == true {
                self.extract(token: token)
            } else {
                view.load(URLRequest(url: Self.usageURL,
                                     cachePolicy: .reloadIgnoringLocalCacheData,
                                     timeoutInterval: 30))
                self.armTimeout(token: token)
            }
        }
    }

    private func armTimeout(token: Int) {
        timeoutTimer?.invalidate()
        timeoutTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: false) { [weak self] _ in
            self?.finish(token: token, payload: nil)
        }
    }

    /// 先读账号额度，再读资源汇总；两者都是用量页自己调用的同源接口。
    private func extract(token: Int) {
        let js = """
        (async () => {
          const get = async (auth) => {
            const h = {'Accept': 'application/json'};
            if (auth) h['Authorization'] = 'Bearer ' + auth;
            try {
              const r = await fetch('/console/accounts', {credentials: 'include', headers: h});
              return {status: r.status, body: (await r.text()).slice(0, 40000)};
            } catch (e) { return {status: -1, body: String(e)}; }
          };
          let a = await get(null);
          // 真正的 Bearer 令牌只认 JWT（eyJ 开头）或名字含 token 的键。
          // aegis_session_id 是站点会话标识，不是 API 令牌，塞进 Authorization 会让请求失败。
          const tokens = [];
          for (let i = 0; i < localStorage.length; i++) {
            const k = localStorage.key(i) || '';
            const v = localStorage.getItem(k) || '';
            if (v.length > 40 && (/token/i.test(k) || /^eyJ/.test(v))) tokens.push(v);
          }
          if (a.status !== 200) {
            for (const t of tokens) {
              a = await get(t);
              if (a.status === 200) break;
            }
          }
          // 积分接口优先走 cookie（credentials: include）——登录态有效时无需任何 Bearer。
          // 只有当明确返回 401/403 时才尝试 JWT，避免用错令牌把本来能成的请求搞挂。
          let s = {status: 0, body: ''};
          const postSummary = async (auth) => {
            const h = {'Content-Type': 'application/json', 'Accept-Language': 'zh-CN'};
            if (auth) h['Authorization'] = 'Bearer ' + auth;
            const r = await fetch('/billing/meter/get-user-resource-summary', {
              method: 'POST', credentials: 'include', headers: h, body: '{}'
            });
            return {status: r.status, body: (await r.text()).slice(0, 40000)};
          };
          try {
            s = await postSummary(null);
            if ((s.status === 401 || s.status === 403) && tokens.length > 0) {
              for (const t of tokens) {
                s = await postSummary(t);
                if (s.status === 200) break;
              }
            }
          } catch (e) { s = {status: -1, body: String(e)}; }
          window.webkit.messageHandlers.pulseWorkBuddy.postMessage(JSON.stringify({
            kind: 'usage',
            accounts: a,
            summary: s,
            selectedId: localStorage.getItem('CODEBUDDY_IDE_SELECTED_ACCOUNT_ID') || '',
            page: ((document.body && document.body.innerText) || '').slice(0, 8000)
          }));
        })()
        """
        webView?.evaluateJavaScript(js, completionHandler: nil)
    }

    /// 仅判断登录态：取账号列表，不做任何页面跳转。
    private func checkAccount(on webView: WKWebView, completion: @escaping (Bool) -> Void) {
        let js = """
        (async () => {
          // /console/accounts 是公开接口：未登录时页面上也返回 200 加账号列表，
          // 用它判断登录会误判。先排除「当前页面是登录页」这种情况。
          const body = ((document.body && document.body.innerText) || '').slice(0, 4000);
          if (/扫码登录|其他登录方式|手机号登录|登录即表示|Sign in|log in/i.test(body)) {
            window.webkit.messageHandlers.pulseWorkBuddy.postMessage(
              JSON.stringify({kind: 'session', loggedIn: false}));
            return;
          }
          // 再用真正需要鉴权的用量接口确认：cookie 有效时无需 Bearer 就返回 200。
          try {
            const r = await fetch('/billing/meter/get-user-resource-summary', {
              method: 'POST', credentials: 'include',
              headers: {'Content-Type': 'application/json', 'Accept-Language': 'zh-CN'},
              body: '{}'
            });
            const ok = r.status === 200;
            // 先读一次响应体，避免 unhandled rejection。
            try { await r.text(); } catch (e) {}
            window.webkit.messageHandlers.pulseWorkBuddy.postMessage(
              JSON.stringify({kind: 'session', loggedIn: ok}));
          } catch (e) {
            window.webkit.messageHandlers.pulseWorkBuddy.postMessage(
              JSON.stringify({kind: 'session', loggedIn: false}));
          }
        })()
        """
        pendingSessionCompletion = completion
        sessionTimeoutTimer?.invalidate()
        sessionTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: false) {
            [weak self] _ in self?.resolveSession(false)
        }
        webView.evaluateJavaScript(js, completionHandler: nil)
    }

    private func resolveSession(_ loggedIn: Bool) {
        sessionTimeoutTimer?.invalidate()
        sessionTimeoutTimer = nil
        let completion = pendingSessionCompletion
        pendingSessionCompletion = nil
        completion?(loggedIn)
    }

    private func finish(token: Int, payload: [String: Any]?) {
        guard token == pendingToken, let completion = pendingCompletion else { return }
        pendingCompletion = nil
        settleTimer?.invalidate()
        timeoutTimer?.invalidate()

        let usage = payload.flatMap { Self.parse($0) }
        if let segments = usage?.segments {
            store(segments, detail: usage?.detail ?? "", plan: usage?.plan)
            // 读到数据说明当前会话有效，趁机把 cookie 备份下来，
            // 这样即使清理工具移走了 WebKit 目录也能自愈，不用反复登录。
            backupSessionCookies()
        }
        dumpProbe(payload: payload, usage: usage)
        completion(usage?.segments, usage?.detail)
    }

    /// 解析同源接口返回值。账号列表只用于确认登录态；
    /// 额度取自用量页自己的积分汇总（Packages / CreditGroups）。
    static func parse(_ payload: [String: Any]) -> (segments: [QuotaSegment], detail: String, plan: String?)? {
        guard let accountPacket = payload["accounts"] as? [String: Any],
              let body = accountPacket["body"] as? String,
              let object = (try? JSONSerialization.jsonObject(with: Data(body.utf8)))
                as? [String: Any] else { return nil }
        let data = object["data"] as? [String: Any] ?? object
        let accounts = data["accounts"] as? [[String: Any]] ?? []
        guard !accounts.isEmpty else { return nil }

        let selected = payload["selectedId"] as? String ?? ""
        let account = accounts.first { item in
            guard !selected.isEmpty else { return true }
            return (item["uid"] as? String) == selected
                || (item["enterpriseId"] as? String) == selected
        } ?? accounts[0]

        var summaryData: [String: Any]?
        var plan: String? = account["editionType"] as? String ?? account["name"] as? String
        if let summaryPacket = payload["summary"] as? [String: Any],
           let summaryBody = summaryPacket["body"] as? String,
           let summaryObject = (try? JSONSerialization.jsonObject(with: Data(summaryBody.utf8)))
             as? [String: Any] {
            summaryData = summaryObject["data"] as? [String: Any] ?? summaryObject
            if plan == nil { plan = summaryData?["SubscriptionPackageName"] as? String }
        }

        var segments: [QuotaSegment] = []

        // 页面上的「剩余积分 X / Y」就是用户看到的余额，优先采用：
        // 接口汇总的 TotalCredits 与页面显示口径/时刻都可能不同，直接读页面才不会数字对不上。
        if let text = payload["page"] as? String,
           let pair = Self.parsePageAmounts(text) {
            let (left, total) = pair
            var segment = QuotaSegment(name: "积分",
                                       remainingPercent: max(0, min(100, left / total * 100)),
                                       resetAt: Self.parsePageReset(text))
            segment.note = "剩余 \(Self.amount(left)) / 总计 \(Self.amount(total)) 积分"
            segment.balanceText = Self.credits(left)
            segments.append(segment)
        }

        // 兼容旧字段：页面没有余额文本时读账号接口的 usageLeft / usageTotal。
        if segments.isEmpty, let total = number(account["usageTotal"]), total > 0,
           let left = number(account["usageLeft"]) {
            var segment = QuotaSegment(name: "积分",
                                       remainingPercent: max(0, min(100, left / total * 100)),
                                       resetAt: parseReset(account["refreshAt"]))
            segment.note = "剩余 \(Self.amount(left)) / 总计 \(Self.amount(total)) 积分"
            segment.balanceText = Self.credits(left)
            segments.append(segment)
        }

        // 再兜底：积分包 CycleRemainCapacity / CycleTotalCapacity。
        if segments.isEmpty, let summaryData {
            let groups = (summaryData["Packages"] as? [[String: Any]])
                ?? (summaryData["CreditGroups"] as? [[String: Any]]) ?? []
            var total = 0.0
            var left = 0.0
            for item in groups {
                total += number(item["CycleTotalCapacity"]) ?? 0
                left += number(item["CycleRemainCapacity"]) ?? 0
            }
            if total > 0 {
                var segment = QuotaSegment(name: "积分",
                                           remainingPercent: max(0, min(100, left / total * 100)),
                                           resetAt: Self.parsePageReset(payload["page"] as? String))
                segment.note = "剩余 \(Self.amount(left)) / 总计 \(Self.amount(total)) 积分"
                segment.balanceText = Self.credits(left)
                segments.append(segment)
            }
        }

        guard !segments.isEmpty else { return nil }
        let detail = segments.map {
            if let balance = $0.balanceText { return "\($0.name) \(balance)" }
            return "\($0.name) \(Int($0.remainingPercent.rounded()))%"
        }.joined(separator: " · ")
        return (segments, detail, plan)
    }

    /// 余额文字：与用量页显示一致，保留两位小数并加千位分隔（2639.61 → 2,639.61）。
    static func credits(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 2
        formatter.minimumFractionDigits = 0
        formatter.groupingSeparator = ","
        formatter.usesGroupingSeparator = true
        return formatter.string(from: NSNumber(value: max(0, value))) ?? String(format: "%.2f", value)
    }

    private static func amount(_ value: Double) -> String {
        if abs(value - value.rounded()) < 0.01 { return "\(Int(value.rounded()))" }
        return String(format: "%.2f", value)
    }

    private static func parsePageAmounts(_ text: String) -> (Double, Double)? {
        let pattern = "剩余积分\\s*([\\d,]+(?:\\.\\d+)?)\\s*/\\s*([\\d,]+(?:\\.\\d+)?)"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 3,
              let leftRange = Range(match.range(at: 1), in: text),
              let totalRange = Range(match.range(at: 2), in: text) else { return nil }
        let clean: (Substring) -> Double? = { raw in
            Double(raw.replacingOccurrences(of: ",", with: ""))
        }
        guard let left = clean(text[leftRange]), let total = clean(text[totalRange]),
              total > 0 else { return nil }
        return (left, total)
    }

    /// 页面上有「下次刷新时间：2027/01/01 00:00:00」，接口本身没有重置时间字段。
    private static func parsePageReset(_ text: String?) -> Date? {
        guard let text else { return nil }
        let pattern = "下次刷新时间[：:]\\s*(\\d{4})/(\\d{1,2})/(\\d{1,2})\\s+(\\d{1,2}):(\\d{2})(?::(\\d{2}))?"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges >= 6 else { return nil }
        func part(_ index: Int) -> Int? {
            guard let range = Range(match.range(at: index), in: text) else { return nil }
            return Int(text[range])
        }
        guard let year = part(1), let month = part(2), let day = part(3),
              let hour = part(4), let minute = part(5) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour, minute: minute,
                                        second: part(6) ?? 0)
        return calendar.date(from: components)
    }

    private static func number(_ value: Any?) -> Double? {
        if let number = value as? NSNumber { return number.doubleValue }
        guard let text = value as? String else { return nil }
        let cleaned = String(text.filter { $0.isNumber || $0 == "." })
        return Double(cleaned)
    }

    private static func parseReset(_ value: Any?) -> Date? {
        guard let seconds = number(value), seconds > 1_000_000_000_000 else { return nil }
        return Date(timeIntervalSince1970: seconds / 1000)
    }

    /// 只写诊断信息，绝不把令牌写进文件。
    private func dumpProbe(payload: [String: Any]?, usage: (segments: [QuotaSegment], detail: String, plan: String?)?) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var lines = ["# \(stamp)", "# url: \(webView?.url?.absoluteString ?? "-")"]
        if let payload {
            let accounts = payload["accounts"] as? [String: Any]
            let summary = payload["summary"] as? [String: Any]
            lines.append("# accounts status: \(accounts?["status"] as? Int ?? -1)")
            lines.append("# summary status: \(summary?["status"] as? Int ?? -1)")
            lines.append("# parsed: \(usage?.detail ?? "失败")")
            lines.append("")
            lines.append("## accounts")
            lines.append(accounts?["body"] as? String ?? "(空)")
            lines.append("")
            lines.append("## summary")
            lines.append(summary?["body"] as? String ?? "(空)")
            lines.append("")
            lines.append("## page")
            lines.append(payload["page"] as? String ?? "(空)")
        } else {
            lines.append("# parsed: 失败（无返回）")
        }
        let url = Self.probeFileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // MARK: - WKWebView 宿主

    private func hostWebView() -> WKWebView {
        if let webView { return webView }
        let config = WKWebViewConfiguration()
        // 独立数据仓库：Pulse 自己保管会话，不共享浏览器 cookie。
        config.websiteDataStore = .default()
        config.userContentController.add(MessageProxy(owner: self), name: Self.handlerName)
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
    /// 网页版 WorkBuddy 登录成功，用于触发一次即时同步。
    static let pulseWorkBuddyWebDidLogin = Notification.Name("PulseWorkBuddyWebDidLogin")
}

extension WorkBuddyWebSession {
    fileprivate func handle(message: WKScriptMessage) {
        guard message.name == Self.handlerName,
              let raw = message.body as? String,
              let payload = (try? JSONSerialization.jsonObject(with: Data(raw.utf8)))
                as? [String: Any] else { return }
        if payload["kind"] as? String == "session" {
            resolveSession(payload["loggedIn"] as? Bool == true)
        } else if pendingCompletion != nil {
            finish(token: pendingToken, payload: payload)
        }
    }
}

extension WorkBuddyWebSession: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isReady = true
        if let completion = pendingSessionCompletion {
            pendingSessionCompletion = nil
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                self.checkAccount(on: webView, completion: completion)
            }
        }
        guard pendingCompletion != nil else { return }
        let token = pendingToken
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: false) { [weak self] _ in
            self?.extract(token: token)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(token: pendingToken, payload: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        finish(token: pendingToken, payload: nil)
    }
}
