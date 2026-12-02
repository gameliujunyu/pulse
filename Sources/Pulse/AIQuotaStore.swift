import Foundation
import Darwin

// MARK: - Models

struct AIProvider: Codable {
    var id: String = "custom"
    var name: String = "自定义"
    var source: String = "manual"   // auto | remote | manual
    var total: Double = 100
    var used: Double = 0
    var unit: String = "%"
    var resetDate: String = ""
    var note: String = ""
    var remoteURL: String = ""
    /// 自动采集时使用的 CLI 路径覆盖；空表示按默认路径查找。
    var executablePath: String = ""
    var enabled: Bool = true        // 是否在面板中监控该服务

    var remaining: Double { max(0, total - used) }
    var usedPercent: Double { total > 0 ? min(100, max(0, used / total * 100)) : 0 }
    var remainingPercent: Double { 100 - usedPercent }

    init() {}

    init(id: String, name: String, source: String, total: Double, used: Double,
         unit: String, resetDate: String, note: String, remoteURL: String,
         executablePath: String = "", enabled: Bool = true) {
        self.id = id
        self.name = name
        self.source = source
        self.total = total
        self.used = used
        self.unit = unit
        self.resetDate = resetDate
        self.note = note
        self.remoteURL = remoteURL
        self.executablePath = executablePath
        self.enabled = enabled
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? id
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? name
        source = try c.decodeIfPresent(String.self, forKey: .source) ?? source
        total = try c.decodeIfPresent(Double.self, forKey: .total) ?? total
        used = try c.decodeIfPresent(Double.self, forKey: .used) ?? used
        unit = try c.decodeIfPresent(String.self, forKey: .unit) ?? unit
        resetDate = try c.decodeIfPresent(String.self, forKey: .resetDate) ?? resetDate
        note = try c.decodeIfPresent(String.self, forKey: .note) ?? note
        remoteURL = (try? c.decodeIfPresent(String.self, forKey: .remoteURL)) ?? remoteURL
        executablePath = (try? c.decodeIfPresent(String.self, forKey: .executablePath)) ?? executablePath
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? enabled
    }

    /// 四种 AI 的默认配置，顺序与切换菜单一致。
    static func defaults() -> [AIProvider] {
        AIProviderRegistry.specs.compactMap { AIProviderRegistry.defaultProvider(id: $0.id) }
    }
}

/// 一项独立额度窗口，例如「5 小时」「周」。不同 AI 有几项就展示几项。
struct QuotaSegment {
    var name: String
    var remainingPercent: Double
    var resetAt: Date?
    /// 附加说明（例如「剩余点数 0」），没有就不显示。
    var note: String? = nil
    /// 绝对余额（例如 WorkBuddy 的积分「2,587」）。有值时界面直接显示余额，
    /// 百分比只用来决定进度条填充比例，不再作为文字展示。
    var balanceText: String? = nil
}

/// 采集失败时的哨兵值：界面显示「—」，不参与健康度计算，也不用假数据充数。
let unknownPercent: Double = -1

struct AIProviderState {
    var provider: AIProvider
    var remainingPercent: Double
    var detail: String
    var error: String?
    /// 结构化额度窗口，供悬浮详情与面板逐项展示。
    var segments: [QuotaSegment] = []
    /// 数据实际采集时间；来自旧快照时是快照文件的修改时间。
    /// 界面据此判断是否过期，避免把几小时前的数字当实时值显示。
    var dataDate: Date?
    /// 采集受阻时的说明（如「网页未登录」「用量页未打开」），配置页用来给恢复指引。
    var freshnessNote: String?
}

struct QuotaResult {
    var remainingPercent: Double
    var used: Double
    var total: Double
    var detail: String
    var segments: [QuotaSegment] = []
    /// 数据实际采集时间；nil 表示实时采集。
    var dataDate: Date?
    /// 采集受阻说明。
    var freshnessNote: String?
}

private struct LegacyAIQuota: Codable {
    var name: String = ""
    var total: Double = 100
    var used: Double = 0
    var unit: String = "次"
    var resetDate: String = ""
    var note: String = ""
    var remoteURL: String = ""
}

private struct AIQuotaFile: Codable {
    var providers: [AIProvider] = AIProvider.defaults()
    /// 按 AI id 分组的自定义额度展示项；缺省表示使用自动采集的默认展示。
    var displayItems: [String: [QuotaDisplayItem]] = [:]
    /// 当前激活（菜单栏主显示）的 AI id。
    var activeProviderID: String = AIProviderRegistry.defaultActiveID

    init() {}

    init(providers: [AIProvider], displayItems: [String: [QuotaDisplayItem]],
         activeProviderID: String = AIProviderRegistry.defaultActiveID) {
        self.providers = providers
        self.displayItems = displayItems
        self.activeProviderID = activeProviderID
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        providers = (try? c.decodeIfPresent([AIProvider].self, forKey: .providers)) ?? AIProvider.defaults()
        displayItems = (try? c.decodeIfPresent([String: [QuotaDisplayItem]].self,
                                               forKey: .displayItems)) ?? [:]
        activeProviderID = (try? c.decodeIfPresent(String.self, forKey: .activeProviderID))
            ?? AIProviderRegistry.defaultActiveID
    }
}

// MARK: - Store

final class AIQuotaStore {
    static let shared = AIQuotaStore()

    let fileURL: URL
    private(set) var providers: [AIProvider]
    private(set) var displayItems: [String: [QuotaDisplayItem]]
    private(set) var activeProviderID: String = AIProviderRegistry.defaultActiveID

    init() {
        if let override = ProcessInfo.processInfo.environment["PULSE_AI_QUOTA_FILE"],
           !override.isEmpty {
            fileURL = URL(fileURLWithPath: (override as NSString).expandingTildeInPath)
        } else {
            let directory = FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".config/pulse", isDirectory: true)
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            fileURL = directory.appendingPathComponent("config.json")
        }

        let loaded = Self.read(from: fileURL) ?? ([], [:], AIProviderRegistry.defaultActiveID)
        displayItems = loaded.1
        providers = Self.merge(loaded.0)
        activeProviderID = Self.validActiveID(loaded.2, in: providers)
        if !Self.isCurrentFormat(at: fileURL) || loaded.0.map(\.id) != providers.map(\.id)
            || loaded.2 != activeProviderID {
            save(providers: providers, displayItems: displayItems, activeProviderID: activeProviderID)
        }
    }

    /// 激活项必须是启用中的服务；失效时回退到第一个启用项，再回退到 Codex。
    private static func validActiveID(_ id: String, in providers: [AIProvider]) -> String {
        if providers.contains(where: { $0.id == id && $0.enabled }) { return id }
        return providers.first(where: { $0.enabled })?.id ?? AIProviderRegistry.defaultActiveID
    }

    /// 以默认服务为骨架，保留用户已有的开关/配置，并补进新增的服务（如 Gemini）。
    /// 同一 id 只保留第一条，避免重复 AI 造成面板重复渲染。
    private static func merge(_ loaded: [AIProvider]) -> [AIProvider] {
        AIProviderValidator.normalized(loaded)
    }

    private static func isCurrentFormat(at url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return object["providers"] != nil
    }

    private static func read(from url: URL)
        -> ([AIProvider], [String: [QuotaDisplayItem]], String)? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        if isCurrentFormat(at: url),
           let file = try? JSONDecoder().decode(AIQuotaFile.self, from: data) {
            // 读取时即按显示顺序归一化并丢弃无效项，UI 与面板看到一致的顺序。
            let items = file.displayItems.mapValues { QuotaDisplayValidator.usable($0) }
            return (file.providers, items, file.activeProviderID)
        }
        // 兼容旧版单配额配置
        if let old = try? JSONDecoder().decode(LegacyAIQuota.self, from: data) {
            let untouched = old.name == "AI 配额" && old.total == 100 && old.used == 0 &&
                            old.unit == "次" && old.resetDate.isEmpty && old.note.isEmpty &&
                            old.remoteURL.isEmpty
            if untouched { return (AIProvider.defaults(), [:], AIProviderRegistry.defaultActiveID) }
            let custom = AIProvider(
                id: "custom",
                name: old.name.isEmpty ? "自定义" : old.name,
                source: old.remoteURL.isEmpty ? "manual" : "remote",
                total: old.total, used: old.used, unit: old.unit,
                resetDate: old.resetDate, note: old.note, remoteURL: old.remoteURL
            )
            return (AIProvider.defaults() + [custom], [:], AIProviderRegistry.defaultActiveID)
        }
        return nil
    }

    /// 保留原有调用方式：只更新服务列表，不影响已保存的额度展示配置。
    func save(_ value: [AIProvider]) {
        save(providers: value, displayItems: displayItems)
    }

    /// 一次性写入服务列表、额度展示配置与当前激活的 AI。
    func save(providers: [AIProvider], displayItems items: [String: [QuotaDisplayItem]],
              activeProviderID active: String? = nil) {
        var cleaned: [String: [QuotaDisplayItem]] = [:]
        for (id, list) in items where !id.isEmpty {
            let usable = Array(QuotaDisplayValidator.usable(list)
                .prefix(QuotaDisplayItem.maxItemsPerAI))
            if !usable.isEmpty { cleaned[id] = usable }
        }
        let normalizedProviders = AIProviderValidator.normalized(providers)
        let activeID = Self.validActiveID(active ?? activeProviderID, in: normalizedProviders)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(AIQuotaFile(providers: normalizedProviders,
                                                        displayItems: cleaned,
                                                        activeProviderID: activeID)) else { return }
        try? data.write(to: fileURL, options: .atomic)
        self.providers = normalizedProviders
        self.displayItems = cleaned
        self.activeProviderID = activeID
    }

    /// 切换当前激活的 AI；目标必须存在且处于启用状态。
    func activate(_ id: String) {
        guard providers.contains(where: { $0.id == id && $0.enabled }) else { return }
        save(providers: providers, displayItems: displayItems, activeProviderID: id)
    }

    /// 只更新额度展示配置，服务列表保持不变（用于在设置页之外单独修改）。
    func saveDisplayItems(_ items: [String: [QuotaDisplayItem]]) {
        save(providers: providers, displayItems: items)
    }

    func reload() {
        let loaded = Self.read(from: fileURL) ?? (providers, displayItems, activeProviderID)
        providers = Self.merge(loaded.0)
        displayItems = loaded.1.mapValues { QuotaDisplayValidator.usable($0) }
        activeProviderID = Self.validActiveID(loaded.2, in: providers)
    }
}

// MARK: - Collectors

final class QuotaCollector {
    static let shared = QuotaCollector()

    private var cache: [String: (date: Date, result: QuotaResult)] = [:]
    /// 按 CLI 路径分别缓存，避免不同服务配置了不同 agy 路径时互相覆盖。
    private var agyGroupsCache: [String: (date: Date, groups: [[String: Any]])] = [:]
    private var lastAttempt: [String: Date] = [:]
    private let lock = NSLock()
    private let ttl: TimeInterval = 300          // 采集很慢，成功结果缓存 5 分钟
    private let failureCooldown: TimeInterval = 300 // 失败后 5 分钟内不再重试，避免反复拉起 CLI

    func collect(_ providers: [AIProvider]) -> [AIProviderState] {
        // 只采集启用的服务（设置项里的勾选）
        let active = providers.filter { $0.enabled }
        var results = [AIProviderState?](repeating: nil, count: active.count)
        DispatchQueue.concurrentPerform(iterations: active.count) { index in
            let provider = active[index]
            let state: AIProviderState
            switch provider.source {
            case "auto":
                if let cached = self.cachedResult(provider.id) {
                    state = Self.state(provider, cached)
                } else if !self.canAttempt(provider.id) {
                    state = Self.unavailableState(provider)
                } else {
                    self.markAttempt(provider.id)
                    let builtin: QuotaResult?
                    switch provider.id {
                    case "codex": builtin = Self.collectCodex(executableOverride: provider.executablePath)
                    // 反重力展示的是它自带的「Gemini 模型」额度（gemini-* 窗口），
                    // 不是 Claude/GPT（3p-*），两组额度互不相通。
                    case "antigravity": builtin = Self.collectFromAgy(groupID: "gemini",
                                                                      executableOverride: provider.executablePath)
                    // Gemini 走 Gemini 应用自带的 agy 引擎（Helpers/agy），
                    // 读的是应用自己的额度上下文，不借用 Antigravity 的 CLI。
                    case "gemini": builtin = Self.collectGeminiApp()
                    case "workbuddy": builtin = Self.collectWorkBuddy()
                    default: builtin = nil
                    }
                    if let result = builtin {
                        self.saveCache(provider.id, result)
                        state = Self.state(provider, result)
                    } else {
                        state = Self.unavailableState(provider)
                    }
                }
            case "remote":
                if let result = Self.fetchRemote(provider) {
                    state = Self.state(provider, result)
                } else {
                    state = Self.unavailableState(provider, reason: "远端获取失败")
                }
            default:
                state = Self.manualState(provider)
            }
            results[index] = state
        }
        return results.compactMap { $0 }
    }

    func invalidateCache() {
        lock.lock()
        cache.removeAll()
        lastAttempt.removeAll()
        lock.unlock()
        Self.agyLock.lock()
        Self.shared.agyGroupsCache.removeAll()
        Self.agyLock.unlock()
    }

    private func canAttempt(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let last = lastAttempt[id] else { return true }
        return Date().timeIntervalSince(last) >= failureCooldown
    }

    private func markAttempt(_ id: String) {
        lock.lock()
        lastAttempt[id] = Date()
        lock.unlock()
    }

    private func cachedResult(_ id: String) -> QuotaResult? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[id], Date().timeIntervalSince(entry.date) < ttl else { return nil }
        return entry.result
    }

    private func saveCache(_ id: String, _ result: QuotaResult) {
        lock.lock()
        cache[id] = (Date(), result)
        lock.unlock()
    }

    private static func state(_ provider: AIProvider, _ result: QuotaResult) -> AIProviderState {
        let segments = result.segments.isEmpty
            ? [QuotaSegment(name: "总余量", remainingPercent: result.remainingPercent)]
            : result.segments
        // 悬浮窗、菜单栏、卡片大数字统一只露 5 小时窗口的余量；
        // 没有 5 小时窗口（例如只有周额度）时才退回最紧张的一项。
        let percent = Self.externalPercent(in: segments) ?? result.remainingPercent
        return AIProviderState(provider: provider,
                               remainingPercent: min(100, max(0, percent)),
                               detail: result.detail,
                               segments: segments,
                               dataDate: result.dataDate,
                               freshnessNote: result.freshnessNote)
    }

    /// 外部展示口径：优先 5 小时窗口（Gemini 的「当前用量」也是 5 小时周期）。
    private static func externalPercent(in segments: [QuotaSegment]) -> Double? {
        if let fiveHour = segments.first(where: { isFiveHourWindow($0.name) }) {
            return fiveHour.remainingPercent
        }
        return segments.map { $0.remainingPercent }.min()
    }

    private static func isFiveHourWindow(_ name: String) -> Bool {
        let text = name.lowercased().replacingOccurrences(of: " ", with: "")
        return text.contains("5小时") || text.contains("5h") || text.contains("fivehour")
            || text.contains("当前")
    }

    /// 自动采集失败 / 尚无数据：余量用 -1 表示未知，界面显示「—」，不用假数据充数。
    private static func unavailableState(_ provider: AIProvider,
                                         reason: String? = nil) -> AIProviderState {
        let text: String
        if let reason {
            text = reason
        } else if provider.id == "workbuddy" {
            text = "在 AI 配置里登录 WorkBuddy 网页版即可自动读取"
        } else if provider.id == "gemini" {
            // 只用两种安静的方式：网页会话，或用户自己把用量页开着。
            if GeminiWebSession.shared.cachedUsage(maxAge: 30 * 60) != nil {
                text = "已通过网页会话读取额度"
            } else if GeminiUsageReader.readVisible() != nil {
                text = "已从打开的「用量限额」页同步"
            } else if GeminiUsageReader.geminiProcess() == nil {
                text = "未运行 Gemini 应用"
            } else {
                text = "在 AI 配置里登录网页版即可自动读取"
            }
        } else if provider.id == "antigravity" {
            text = "未读到 Antigravity 的 Gemini 模型额度"
        } else {
            text = "暂无额度数据 · 稍后自动重试"
        }
        return AIProviderState(provider: provider,
                               remainingPercent: unknownPercent,
                               detail: text,
                               error: text,
                               segments: [])
    }

    private static func manualState(_ provider: AIProvider, error: String? = nil) -> AIProviderState {
        var detail = "余 \(format(provider.remaining)) / \(format(provider.total)) \(provider.unit)"
        if !provider.resetDate.isEmpty { detail += " · 重置 \(provider.resetDate)" }
        if !provider.note.isEmpty { detail += " · \(provider.note)" }
        return AIProviderState(provider: provider,
                               remainingPercent: provider.remainingPercent,
                               detail: detail,
                               error: error,
                               segments: [QuotaSegment(name: "总余量",
                                                       remainingPercent: provider.remainingPercent)])
    }

    private static func format(_ value: Double) -> String {
        value.rounded() == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    private static func findExecutable(_ name: String, override: String = "") -> String? {
        let fm = FileManager.default
        let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let path = (trimmed as NSString).expandingTildeInPath
            if fm.isExecutableFile(atPath: path) { return path }
        }
        let candidates = [
            fm.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/bin/\(name)").path,
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)"
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) { return path }

        let pathEnv = ProcessInfo.processInfo.environment["PATH"] ?? ""
        for directory in pathEnv.split(separator: ":") {
            let candidate = (String(directory) as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    // 非阻塞读取管道：绝不卡在 readToEnd，无数据时立即返回空
    private static func drain(_ handle: FileHandle, into collected: inout Data) {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = buf.withUnsafeMutableBytes { read(fd, $0.baseAddress, 65536) }
            if n > 0 { collected.append(Data(buf[0..<n])) }
            else { break }
        }
    }

    // 统一的子进程采集：非阻塞轮询 stdout，满足条件或超时后立即清理，绝不阻塞
    private static func runCollect(
        executable: String,
        args: [String],
        environment: [String: String]? = nil,
        timeout: TimeInterval,
        stopWhen: (Data) -> Bool
    ) -> Data {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = args
        let input = Pipe()
        let output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = Pipe()
        if let environment { task.environment = environment }
        do { try task.run() } catch { return Data() }

        var collected = Data()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            drain(output.fileHandleForReading, into: &collected)
            if stopWhen(collected) { break }
            if !task.isRunning { break }
            Thread.sleep(forTimeInterval: 0.15)
        }
        try? input.fileHandleForWriting.close()
        drain(output.fileHandleForReading, into: &collected)
        if task.isRunning { task.terminate() }
        return collected
    }

    // MARK: Codex（app-server JSON-RPC）

    private static func collectCodex(executableOverride: String = "") -> QuotaResult? {
        guard let executable = findExecutable("codex", override: executableOverride) else { return nil }

        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        if environment["TERM"] == nil { environment["TERM"] = "xterm-256color" }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = ["app-server"]
        let input = Pipe()
        let output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = Pipe()
        task.environment = environment
        do { try task.run() } catch { return nil }

        func send(_ line: String) {
            try? input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }
        send("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"pulse\",\"version\":\"1.0\"}}}")
        Thread.sleep(forTimeInterval: 1.2)
        send("{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}")
        Thread.sleep(forTimeInterval: 1.2)
        send("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"account/rateLimits/read\",\"params\":{\"excludeResetCreditDetails\":true}}")

        var collected = Data()
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            drain(output.fileHandleForReading, into: &collected)
            if let text = String(data: collected, encoding: .utf8),
               text.contains("\"id\":2") { break }
            if !task.isRunning { break }
            Thread.sleep(forTimeInterval: 0.15)
        }
        try? input.fileHandleForWriting.close()
        drain(output.fileHandleForReading, into: &collected)
        if task.isRunning { task.terminate() }
        let data = collected
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        for line in text.components(separatedBy: .newlines) {
            guard line.contains("\"id\":2"), line.contains("\"result\""),
                  let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let result = object["result"] as? [String: Any],
                  let limits = result["rateLimits"] as? [String: Any],
                  let primary = limits["primary"] as? [String: Any],
                  let secondary = limits["secondary"] as? [String: Any] else { continue }

            let fiveHourUsed = (primary["usedPercent"] as? NSNumber)?.doubleValue ?? 0
            let weeklyUsed = (secondary["usedPercent"] as? NSNumber)?.doubleValue ?? 0
            let remaining = min(100 - fiveHourUsed, 100 - weeklyUsed)

            var segments: [QuotaSegment] = []
            let primaryName = windowLabel(minutes: (primary["windowDurationMins"] as? NSNumber)?.doubleValue)
            let secondaryName = windowLabel(minutes: (secondary["windowDurationMins"] as? NSNumber)?.doubleValue)
            segments.append(QuotaSegment(
                name: primaryName,
                remainingPercent: max(0, 100 - fiveHourUsed),
                resetAt: (primary["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            ))
            segments.append(QuotaSegment(
                name: secondaryName,
                remainingPercent: max(0, 100 - weeklyUsed),
                resetAt: (secondary["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
            ))

            var detail = segments.map {
                "\($0.name)余 \(Int($0.remainingPercent.rounded()))%"
            }.joined(separator: " · ")
            if let reset = segments.first?.resetAt {
                let formatter = DateFormatter()
                formatter.dateFormat = "HH:mm"
                detail += " · 重置 " + formatter.string(from: reset)
            }
            return QuotaResult(remainingPercent: max(0, remaining),
                               used: max(fiveHourUsed, weeklyUsed),
                               total: 100, detail: detail,
                               segments: segments)
        }
        return nil
    }

    /// 将额度窗口时长转成用户可读名称，兼容未来新增窗口。
    private static func windowLabel(minutes: Double?) -> String {
        guard let minutes, minutes.isFinite, minutes > 0 else { return "额度" }
        if minutes >= 10080 {
            let weeks = Int((minutes / 10080).rounded())
            return weeks <= 1 ? "周" : "\(weeks) 周"
        }
        if minutes >= 1440 {
            return "\(Int((minutes / 1440).rounded())) 天"
        }
        if minutes >= 60 {
            return "\(Int((minutes / 60).rounded())) 小时"
        }
        return "\(Int(minutes.rounded())) 分钟"
    }

    // MARK: Antigravity（agy /usage 的 Gemini 模型额度）

    private static let agyLock = NSLock()

    /// 拉一次 agy 用量，缓存 5 分钟。Gemini 应用与 Antigravity 各用各的引擎，
    /// 缓存按可执行文件区分，调用本身不串行——否则两次 CLI 启动会让首屏等半分钟。
    private static func agyGroups(executableOverride: String = "") -> [[String: Any]]? {
        let cacheKey = executableOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        agyLock.lock()
        if let cached = shared.agyGroupsCache[cacheKey],
           Date().timeIntervalSince(cached.date) < 300 {
            let groups = cached.groups
            agyLock.unlock()
            return groups
        }
        agyLock.unlock()

        guard let executable = findExecutable("agy", override: executableOverride) else { return nil }
        let data = runCollect(executable: executable,
                              args: ["-p", "/usage", "--output-format", "json"],
                              timeout: 60) { buffer in
            guard let object = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any],
                  let command = object["command"] as? [String: Any],
                  let info = command["data"] as? [String: Any],
                  info["groups"] != nil else { return false }
            return true
        }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let command = object["command"] as? [String: Any],
              let info = command["data"] as? [String: Any],
              let groups = info["groups"] as? [[String: Any]],
              !groups.isEmpty else { return nil }

        agyLock.lock()
        shared.agyGroupsCache[cacheKey] = (Date(), groups)
        agyLock.unlock()
        return groups
    }

    /// 取指定额度组：`gemini` → Gemini Models（Gemini 3 等自带模型），
    /// `3p` → Claude / GPT 等第三方模型。Antigravity 默认展示前者。
    private static func collectFromAgy(groupID: String, executableOverride: String = "") -> QuotaResult? {
        guard let groups = agyGroups(executableOverride: executableOverride) else { return nil }

        var minimum = 100.0
        var segments: [QuotaSegment] = []
        for group in groups {
            guard let buckets = group["buckets"] as? [[String: Any]] else { continue }
            for bucket in buckets {
                let id = bucket["id"] as? String ?? ""
                // 只取属于当前服务的 bucket；跳过 disabled 的窗口
                guard id.hasPrefix(groupID == "gemini" ? "gemini" : "3p"),
                      bucket["disabled"] as? Bool != true else { continue }
                let fraction = (bucket["remaining_fraction"] as? NSNumber)?.doubleValue ?? 0
                minimum = min(minimum, fraction * 100)
                segments.append(QuotaSegment(
                    name: bucketLabel(bucket),
                    remainingPercent: max(0, min(100, fraction * 100)),
                    resetAt: parseResetTime(bucket["reset_time"] as? String)
                ))
            }
        }
        guard !segments.isEmpty else { return nil }

        // 5 小时窗口排在最前，和悬浮窗/卡片大数字的口径对齐；其余按紧张程度排列。
        segments.sort { lhs, rhs in
            let leftPrimary = isFiveHourWindow(lhs.name)
            let rightPrimary = isFiveHourWindow(rhs.name)
            if leftPrimary != rightPrimary { return leftPrimary }
            return lhs.remainingPercent < rhs.remainingPercent
        }

        return QuotaResult(remainingPercent: minimum,
                           used: 100 - minimum, total: 100,
                           detail: segments.map {
                               "\($0.name) \(Int($0.remainingPercent.rounded()))%"
                           }.joined(separator: " · "),
                           segments: segments)
    }

    /// 额度窗口名称：优先识别常见窗口，其余保留接口原名。
    private static func bucketLabel(_ bucket: [String: Any]) -> String {
        let window = (bucket["window"] as? String ?? "").lowercased()
        let raw = (bucket["name"] as? String ?? "")
            .replacingOccurrences(of: " Limit Remaining", with: "")
            .replacingOccurrences(of: " limit remaining", with: "")
            .trimmingCharacters(in: .whitespaces)
        let text = raw.lowercased()
        if text.contains("five hour") || window == "5h" { return "5 小时" }
        if text.contains("weekly") || window == "weekly" { return "周" }
        if text.contains("daily") || window == "daily" { return "日" }
        if text.contains("monthly") || window == "monthly" { return "月" }
        return raw.isEmpty ? "额度" : raw
    }

    /// 解析接口返回的 ISO8601 重置时间，1970 等无效值直接忽略。
    private static func parseResetTime(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: raw)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: raw)
        }
        guard let date, date.timeIntervalSince1970 > 86_400 else { return nil }
        return date
    }

    // MARK: Gemini 应用（Gemini.app / Gemini CLI 的账号额度）

    /// Gemini 应用「用量限额」里显示的额度（当前用量 + 每周限额）。
    ///
    /// 这份数据和 Antigravity 的模型配额是两套口径，也不能用 agy 的 `/usage` 代替
    /// （实测应用界面 0%/7% 时 agy 报的是 96%/73%）。官方只让应用自己读取，
    /// 读取顺序：网页会话 → 用户自己开着的用量页 → 本地快照，全程不主动弹窗。
    private static func collectGeminiApp() -> QuotaResult? {
        // 网页会话读到过就先用它：不用开窗、不依赖辅助功能，Gemini 应用关掉也能读。
        // 缓存由 main.swift 的网页轮询维护，超过 10 分钟就当作过期，交给下面的实时路径。
        if let usage = GeminiWebSession.shared.cachedUsage(maxAge: 10 * 60) {
            let result = geminiResult(from: usage)
            saveGeminiSnapshot(usage, result: result)
            return result
        }
        // AX 接口本身线程安全，直接调用即可；切主线程会和「主线程等待采集结果」互锁。
        if let usage = GeminiUsageReader.readVisible() {
            let result = geminiResult(from: usage)
            saveGeminiSnapshot(usage, result: result)
            return result
        }
        // 页面没开着就交给网页会话和快照：不再自己点开设置窗，避免打断用户。
        if let snapshot = quotaResult(fromSnapshotAt: snapshotURL("gemini-app-usage.json")) {
            return snapshot
        }
        return nil
    }

    /// 供诊断入口复用：把 AX / 网页读到的原始用量换算成面板使用的额度窗口。
    static func geminiResult(from usage: GeminiUsageReader.Usage) -> QuotaResult {
        let currentRemaining = min(100, max(0, 100 - usage.currentUsed))
        let weeklyRemaining = min(100, max(0, 100 - usage.weeklyUsed))
        var segments: [QuotaSegment] = [
            // 名称统一按「余量」口径，避免和 Gemini 界面里的「已使用」混淆。
            // 应用里的「当前用量」就是一个 5 小时窗口，这里直接标成 5 小时。
            QuotaSegment(name: "5 小时", remainingPercent: currentRemaining,
                         resetAt: parseGeminiReset(usage.currentReset)),
            QuotaSegment(name: "每周", remainingPercent: weeklyRemaining,
                         resetAt: parseGeminiReset(usage.weeklyReset))
        ]
        if let credits = usage.credits {
            segments[1].note = "剩余点数 \(credits)"
        }
        // 外部口径只取 5 小时：周额度放在明细里，不压外面的数字。
        let overall = currentRemaining
        let detail = "5 小时 \(Int(currentRemaining.rounded()))% · 每周 \(Int(weeklyRemaining.rounded()))%"
        // used 必须和 overall 对齐，否则快照回落时会算出偏高的余量。
        return QuotaResult(remainingPercent: overall,
                           used: 100 - overall,
                           total: 100,
                           detail: detail,
                           segments: segments)
    }

    /// 把界面上的重置时间换算成日期。支持 AX 中文（`15:17` / `12月 4日 12:17`，
    /// 偶尔会丢「日」字变成 `12月 412:17`）和网页英文（`Resets at 4:17 PM` /
    /// `Resets Dec 4 at 12:17 PM`）。网页给的是本地时间，统一按 `Calendar.current` 解释。
    private static func parseGeminiReset(_ text: String?) -> Date? {
        guard var raw = text?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        raw = raw.replacingOccurrences(of: "：", with: ":")

        // 英文月份换成「N月」，后面复用同一套日期解析。
        let monthWords: [(String, Int)] = [
            ("JANUARY", 1), ("FEBRUARY", 2), ("MARCH", 3), ("APRIL", 4),
            ("MAY", 5), ("JUNE", 6), ("JULY", 7), ("AUGUST", 8),
            ("SEPTEMBER", 9), ("SEPT", 9), ("OCTOBER", 10),
            ("NOVEMBER", 11), ("DECEMBER", 12),
            ("JAN", 1), ("FEB", 2), ("MAR", 3), ("APR", 4), ("JUN", 6),
            ("JUL", 7), ("AUG", 8), ("OCT", 10), ("NOV", 11), ("DEC", 12)
        ]
        for (word, month) in monthWords {
            let pattern = "\\b\(word)\\.?\\b"
            guard let regex = try? NSRegularExpression(pattern: pattern,
                                                        options: .caseInsensitive) else { continue }
            raw = regex.stringByReplacingMatches(in: raw,
                                                 range: NSRange(raw.startIndex..., in: raw),
                                                 withTemplate: "\(month)月")
        }

        // 12 小时制转 24 小时制：4:17 PM → 16:17，12:17 AM → 0:17，12:17 PM 保持 12:17。
        if let meridiem = try? NSRegularExpression(pattern: "\\b(\\d{1,2}):(\\d{2})\\s*(AM|PM)\\b",
                                                   options: .caseInsensitive),
           let match = meridiem.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
           match.numberOfRanges >= 4 {
            func value(at index: Int) -> Int? {
                let nsRange = match.range(at: index)
                guard nsRange.location != NSNotFound,
                      let swiftRange = Range(nsRange, in: raw) else { return nil }
                return Int(raw[swiftRange])
            }
            let markerRange = match.range(at: 3)
            let marker: String
            if markerRange.location != NSNotFound, let swiftRange = Range(markerRange, in: raw) {
                marker = raw[swiftRange].uppercased()
            } else {
                marker = ""
            }
            if var hour = value(at: 1), let minute = value(at: 2) {
                if marker == "PM", hour < 12 { hour += 12 }
                if marker == "AM", hour == 12 { hour = 0 }
                let whole = match.range(at: 0)
                if let swiftRange = Range(whole, in: raw) {
                    raw = raw.replacingCharacters(in: swiftRange,
                                                  with: "\(hour):\(String(format: "%02d", minute))")
                }
            }
        }

        // 「Dec 4 at 12:17 PM」换月后残留的 at 去掉，让日期正则只需处理数字。
        raw = raw.replacingOccurrences(of: " at ", with: " ", options: .caseInsensitive)

        let calendar = Calendar.current
        let now = Date()
        let year = calendar.component(.year, from: now)

        func makeDate(month: Int, day: Int, hour: Int, minute: Int) -> Date? {
            guard (1...12).contains(month), (1...31).contains(day),
                  (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            var components = DateComponents()
            components.year = year
            components.month = month
            components.day = day
            components.hour = hour
            components.minute = minute
            guard var date = calendar.date(from: components) else { return nil }
            // 明显早于现在的日期属于明年（跨年）。
            if date < now.addingTimeInterval(-86_400) {
                date = calendar.date(byAdding: .year, value: 1, to: date) ?? date
            }
            return date
        }

        func today(hour: Int, minute: Int) -> Date? {
            guard (0...23).contains(hour), (0...59).contains(minute) else { return nil }
            var components = calendar.dateComponents([.year, .month, .day], from: now)
            components.hour = hour
            components.minute = minute
            guard var date = calendar.date(from: components) else { return nil }
            // 5 小时窗口的重置点如果今天已经过了，就是明天。
            if date < now.addingTimeInterval(-60) {
                date = calendar.date(byAdding: .day, value: 1, to: date) ?? date
            }
            return date
        }

        // 优先级：带「日」→ 缺「日」→ 纯时间。
        // 第二个用非贪婪匹配，`12月 412:17` 才能拆成 4 日 12:17 而不是 41 日。
        let patterns: [(pattern: String, timeOnly: Bool)] = [
            ("(\\d{1,2})月\\s*(\\d{1,2})日\\s*(\\d{1,2}):(\\d{2})", false),
            ("(\\d{1,2})月\\s*(\\d{1,2}?)\\s*(\\d{1,2}):(\\d{2})", false),
            ("^(\\d{1,2}):(\\d{2})$", true)
        ]
        for entry in patterns {
            guard let regex = try? NSRegularExpression(pattern: entry.pattern),
                  let match = regex.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw))
            else { continue }
            var numbers: [Int] = []
            for groupIndex in 1..<match.numberOfRanges {
                let nsRange = match.range(at: groupIndex)
                guard nsRange.location != NSNotFound,
                      let swiftRange = Range(nsRange, in: raw),
                      let value = Int(raw[swiftRange]) else { break }
                numbers.append(value)
            }
            if entry.timeOnly {
                if numbers.count == 2, let date = today(hour: numbers[0], minute: numbers[1]) {
                    return date
                }
                continue
            }
            if numbers.count == 4,
               let date = makeDate(month: numbers[0], day: numbers[1],
                                   hour: numbers[2], minute: numbers[3]) {
                return date
            }
        }
        return nil
    }

    /// 把最近一次读数写成快照，应用没开着时也能显示上次的值。
    private static func saveGeminiSnapshot(_ usage: GeminiUsageReader.Usage,
                                           result: QuotaResult) {
        let segments: [[String: Any]] = result.segments.map { segment in
            var item: [String: Any] = ["name": segment.name,
                                       "remaining": segment.remainingPercent]
            if let reset = segment.resetAt {
                item["resetAt"] = ISO8601DateFormatter().string(from: reset)
            }
            if let note = segment.note { item["note"] = note }
            if let balance = segment.balanceText { item["balanceText"] = balance }
            return item
        }
        let payload: [String: Any] = [
            "total": 100,
            "used": result.used,
            "capturedAt": ISO8601DateFormatter().string(from: usage.capturedAt),
            "source": "gemini-app-ui",
            "segments": segments
        ]
        let url = snapshotURL("gemini-app-usage.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: payload,
                                                  options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
    }

    private static func snapshotURL(_ file: String) -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/pulse/\(file)")
    }

    /// Gemini CLI 的 OAuth 凭据（`gemini` 登录后由官方 CLI 维护）。
    private static func geminiCredential() -> (token: String, project: String?)? {
        let url = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".gemini/oauth_creds.json")
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["access_token"] as? String, !token.isEmpty else { return nil }
        // 过期凭证不再硬撑，交给上层显示「未接入」，避免误导。
        if let expiry = (object["expiry_date"] as? NSNumber)?.doubleValue,
           Date(timeIntervalSince1970: expiry / 1000) < Date() {
            return nil
        }
        return (token, object["project_id"] as? String)
    }

    /// Code Assist 配额接口：按模型返回剩余比例，即 Gemini 应用里看到的账号额度。
    private static func fetchGeminiQuota() -> QuotaResult? {
        guard let credential = geminiCredential() else { return nil }
        let project = credential.project ?? loadGeminiProject(token: credential.token)

        guard var request = geminiRequest(path: "v1internal:retrieveUserQuota",
                                          token: credential.token) else { return nil }
        var body: [String: Any] = [:]
        if let project { body["project"] = project }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)

        guard let object = sendSync(request),
              let buckets = object["buckets"] as? [[String: Any]] else { return nil }

        var segments: [QuotaSegment] = []
        var minimum = 100.0
        for bucket in buckets {
            guard let fraction = (bucket["remainingFraction"] as? NSNumber)?.doubleValue,
                  fraction.isFinite else { continue }
            let percent = max(0, min(100, fraction * 100))
            minimum = min(minimum, percent)
            let name = geminiModelLabel(bucket["modelId"] as? String)
            segments.append(QuotaSegment(name: name,
                                         remainingPercent: percent,
                                         resetAt: parseResetTime(bucket["resetTime"] as? String)))
        }
        guard !segments.isEmpty else { return nil }

        // 展示时按余量从紧到松排序，最紧张的模型排在最前。
        segments.sort { $0.remainingPercent < $1.remainingPercent }
        return QuotaResult(remainingPercent: minimum,
                           used: 100 - minimum, total: 100,
                           detail: segments.map {
                               "\($0.name) \(Int($0.remainingPercent.rounded()))%"
                           }.joined(separator: " · "),
                           segments: segments)
    }

    private static func loadGeminiProject(token: String) -> String? {
        guard var request = geminiRequest(path: "v1internal:loadCodeAssist", token: token) else {
            return nil
        }
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "metadata": ["pluginType": "GEMINI_CLI", "pluginVersion": "0.1.0"]
        ])
        guard let object = sendSync(request) else { return nil }
        return object["cloudaicompanionProject"] as? String
    }

    private static func geminiRequest(path: String, token: String) -> URLRequest? {
        guard let url = URL(string: "https://cloudcode-pa.googleapis.com/\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 6
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func sendSync(_ request: URLRequest) -> [String: Any]? {
        let semaphore = DispatchSemaphore(value: 0)
        var result: [String: Any]?
        URLSession.shared.dataTask(with: request) { data, response, error in
            defer { semaphore.signal() }
            guard error == nil,
                  let status = (response as? HTTPURLResponse)?.statusCode,
                  (200..<300).contains(status),
                  let data else { return }
            result = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        }.resume()
        if semaphore.wait(timeout: .now() + 8) == .timedOut { return nil }
        return result
    }

    /// `gemini-3-pro-preview` → `Gemini 3 Pro`，保持可读且不臆造模型名。
    private static func geminiModelLabel(_ raw: String?) -> String {
        guard var id = raw?.trimmingCharacters(in: .whitespaces), !id.isEmpty else { return "Gemini" }
        if let slash = id.lastIndex(of: "/") { id = String(id[id.index(after: slash)...]) }
        for suffix in ["-preview", "-latest", "-exp", "-experimental"] where id.hasSuffix(suffix) {
            id = String(id.dropLast(suffix.count))
        }
        let parts = id.split(separator: "-").map { part -> String in
            let text = String(part)
            if text.allSatisfy(\.isNumber) { return text }
            return text.prefix(1).uppercased() + text.dropFirst()
        }
        let label = parts.joined(separator: " ")
        return label.lowercased().hasPrefix("gemini") ? label : "Gemini \(label)"
    }

    // MARK: 本地额度快照（WorkBuddy / Gemini 应用共用格式）

    /// 快照格式：`{ total, used, segments:[{name, remaining, resetAt}] }`。
    private static func quotaResult(fromSnapshotAt url: URL) -> QuotaResult? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        let total = (object["total"] as? NSNumber)?.doubleValue ?? 100
        let used = (object["used"] as? NSNumber)?.doubleValue ?? 0
        var remaining = total > 0 ? max(0, min(100, (total - used) / total * 100)) : 0
        var segments: [QuotaSegment] = []
        if let rawSegments = object["segments"] as? [[String: Any]] {
            for raw in rawSegments {
                var name = (raw["name"] as? String ?? "额度").trimmingCharacters(in: .whitespaces)
                // 旧快照把 Gemini 的 5 小时窗口记成「当前」，统一改成界面同款说法。
                if name == "当前" || name == "当前用量" { name = "5 小时" }
                let percent = (raw["remaining"] as? NSNumber)?.doubleValue ?? 0
                var segment = QuotaSegment(name: name.isEmpty ? "额度" : name,
                                           remainingPercent: max(0, min(100, percent)),
                                           resetAt: parseResetTime(raw["resetAt"] as? String),
                                           note: raw["note"] as? String)
                // 余额快照（WorkBuddy 积分）恢复后仍按绝对数值显示，不回退成百分比。
                // 旧版快照没有 balanceText 字段，只有 note「剩余 X / 总计 Y 积分」，
                // 这里补出余额，避免升级后重新显示成 66% 这类百分比。
                segment.balanceText = raw["balanceText"] as? String
                    ?? Self.workBuddyBalance(from: segment.note)
                segments.append(segment)
            }
        }
        if segments.isEmpty {
            segments = [QuotaSegment(name: "总余量", remainingPercent: remaining)]
        } else if let primary = externalPercent(in: segments) {
            // 与运行时口径一致：优先 5 小时窗口，没有 5 小时窗口时退回最紧张的一项，
            // 避免 used 字段与分项不一致时算出偏高余量。
            remaining = primary
        }
        let detail = segments.map {
            if let balance = $0.balanceText { return "\($0.name) \(balance)" }
            return "\($0.name) \(Int($0.remainingPercent.rounded()))%"
        }.joined(separator: " · ")
        // 不再自动翻页后，快照可能是几小时前的值：把采集时间和过期提示一并带出去，
        // 让面板/配置页明确告知用户数字来自旧快照，而不是当成实时数据。
        let snapshotDate = (try? FileManager.default.attributesOfItem(atPath: url.path))?
            .first(where: { $0.key == .modificationDate })?.value as? Date
        let age = snapshotDate.map { Date().timeIntervalSince($0) } ?? 0
        let stale = age > 30 * 60
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let stamp = snapshotDate.map { " · 快照 " + formatter.string(from: $0) } ?? ""
        let freshness = stale
            ? "数据已过期，请登录网页版或打开用量页刷新" : nil
        return QuotaResult(remainingPercent: remaining, used: used, total: total,
                           detail: detail + stamp, segments: segments,
                           dataDate: snapshotDate, freshnessNote: freshness)
    }

    // MARK: WorkBuddy（网页用量页 / 本地快照）

    /// 从旧快照的 note 里还原积分余额，例如「剩余 2544.24 / 总计 3851 积分」→「2,544.24」。
    private static func workBuddyBalance(from note: String?) -> String? {
        guard let note, note.contains("积分") else { return nil }
        let pattern = "剩余\\s*([\\d,]+(?:\\.\\d+)?)\\s*/"
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: note, range: NSRange(note.startIndex..., in: note)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: note),
              let value = Double(note[range].replacingOccurrences(of: ",", with: "")) else { return nil }
        return WorkBuddyWebSession.credits(value)
    }

    /// 优先用 Pulse 自己保管的网页会话读额度；未登录或过期时回退到本地快照。
    private static func collectWorkBuddy() -> QuotaResult? {
        if let usage = WorkBuddyWebSession.shared.cachedUsage(maxAge: 10 * 60) {
            let result = workBuddyResult(from: usage)
            saveWorkBuddySnapshot(usage, result: result)
            return result
        }
        return quotaResult(fromSnapshotAt: snapshotURL("workbuddy-usage.json"))
    }

    private static func workBuddyResult(from usage: WorkBuddyUsage) -> QuotaResult {
        let overall = externalPercent(in: usage.segments) ?? 0
        return QuotaResult(remainingPercent: overall,
                           used: 100 - overall,
                           total: 100,
                           detail: usage.detail,
                           segments: usage.segments)
    }

    /// 和 Gemini 共用快照格式，网页会话断开时仍能显示上次读数并标出时间。
    private static func saveWorkBuddySnapshot(_ usage: WorkBuddyUsage,
                                              result: QuotaResult) {
        let segments: [[String: Any]] = result.segments.map { segment in
            var item: [String: Any] = ["name": segment.name,
                                       "remaining": segment.remainingPercent]
            if let reset = segment.resetAt {
                item["resetAt"] = ISO8601DateFormatter().string(from: reset)
            }
            if let note = segment.note { item["note"] = note }
            if let balance = segment.balanceText { item["balanceText"] = balance }
            return item
        }
        let payload: [String: Any] = [
            "total": 100,
            "used": result.used,
            "capturedAt": ISO8601DateFormatter().string(from: usage.capturedAt),
            "source": "workbuddy-web",
            "segments": segments
        ]
        let url = snapshotURL("workbuddy-usage.json")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: payload,
                                                  options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url)
        }
    }

    // MARK: 远端 JSON

    private static func fetchRemote(_ provider: AIProvider) -> QuotaResult? {
        guard !provider.remoteURL.isEmpty, let url = URL(string: provider.remoteURL) else { return nil }

        let semaphore = DispatchSemaphore(value: 0)
        var result: QuotaResult?
        URLSession.shared.dataTask(with: url) { data, response, error in
            defer { semaphore.signal() }
            guard error == nil, let data,
                  let status = (response as? HTTPURLResponse)?.statusCode,
                  (200..<300).contains(status),
                  let remote = try? JSONDecoder().decode(AIProvider.self, from: data) else { return }

            let total = remote.total > 0 ? remote.total : provider.total
            let used = remote.used
            let remaining = total > 0 ? max(0, min(100, (total - used) / total * 100)) : 0
            var detail = "远端 \(remote.name.isEmpty ? provider.name : remote.name)"
            if !remote.note.isEmpty { detail += " · \(remote.note)" }
            result = QuotaResult(remainingPercent: remaining, used: used, total: total, detail: detail,
                                 segments: [QuotaSegment(name: "总余量", remainingPercent: remaining)])
        }.resume()

        if semaphore.wait(timeout: .now() + 5) == .timedOut { return nil }
        return result
    }
}
