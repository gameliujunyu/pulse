import Foundation

/// 一种 AI 的静态规格：支持的数据来源、默认参数与校验边界。
struct AIProviderSpec {
    let id: String
    let name: String
    let defaultSource: String
    let defaultTotal: Double
    let defaultUnit: String
    let note: String
    let allowedSources: [String]
    /// 自动采集所用 CLI 的默认可执行文件名；空表示不支持自动采集。
    let defaultExecutable: String
}

/// 四种可配置 / 可切换的 AI 注册表。
enum AIProviderRegistry {
    static let specs: [AIProviderSpec] = [
        AIProviderSpec(id: "codex", name: "Codex", defaultSource: "auto",
                       defaultTotal: 100, defaultUnit: "%",
                       note: "5 小时 / 周额度",
                       allowedSources: ["auto", "manual", "remote"],
                       defaultExecutable: "codex"),
        AIProviderSpec(id: "workbuddy", name: "WorkBuddy", defaultSource: "auto",
                       defaultTotal: 100, defaultUnit: "%",
                       note: "网页会话 / 额度页同步",
                       allowedSources: ["auto"],
                       defaultExecutable: ""),
        AIProviderSpec(id: "gemini", name: "Gemini", defaultSource: "auto",
                       defaultTotal: 100, defaultUnit: "%",
                       note: "网页会话 / 用量页同步",
                       allowedSources: ["auto"],
                       defaultExecutable: ""),
        AIProviderSpec(id: "antigravity", name: "Antigravity", defaultSource: "auto",
                       defaultTotal: 100, defaultUnit: "%",
                       note: "Gemini 模型额度 · 5 小时 / 周",
                       allowedSources: ["auto"],
                       defaultExecutable: "agy")
    ]

    static let defaultActiveID = "codex"
    static var ids: [String] { specs.map(\.id) }

    static func spec(for id: String) -> AIProviderSpec? {
        specs.first { $0.id == id }
    }

    static func displayName(for id: String) -> String {
        spec(for: id)?.name ?? id
    }

    /// 按规格生成一份全新的默认配置。
    static func defaultProvider(id: String) -> AIProvider? {
        guard let spec = spec(for: id) else { return nil }
        return AIProvider(id: spec.id,
                          name: spec.name,
                          source: spec.defaultSource,
                          total: spec.defaultTotal,
                          used: 0,
                          unit: spec.defaultUnit,
                          resetDate: "",
                          note: spec.note,
                          remoteURL: "",
                          executablePath: "",
                          enabled: true)
    }
}

/// AI 配置字段的校验与清洗，集中处理空值、非法数值、超长文本与参数组合。
enum AIProviderValidator {
    static let maxNameLength = 24
    static let maxUnitLength = 8
    static let maxNoteLength = 80
    static let maxTotal: Double = 1_000_000

    /// 旧版本写进配置里的说明文案，加载时自动升级为当前说法。
    private static let legacyNotes: Set<String> = [
        "WorkBuddy 额度",
        "WorkBuddy 额度手动填写或远端 JSON",
        "手动填写额度",
        "手动 / 远端 JSON",
        // 采集来源修正前的说法，升级时统一换成新文案。
        "Gemini 模型额度",
        "Gemini 应用 · 账号额度",
        "Gemini 应用 · 5 小时 / 周额度",
        "读取应用「用量限额」页",
        "Claude / GPT 额度"
    ]

    static func errors(_ provider: AIProvider) -> [String] {
        let name = provider.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let source = provider.source.trimmingCharacters(in: .whitespacesAndNewlines)
        let unit = provider.unit.trimmingCharacters(in: .whitespacesAndNewlines)
        let remote = provider.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let executable = provider.executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let spec = AIProviderRegistry.spec(for: provider.id)
        var result: [String] = []
        let label = name.isEmpty ? AIProviderRegistry.displayName(for: provider.id) : name

        if name.isEmpty { result.append("\(label) 的名称不能为空") }
        if let spec, !spec.allowedSources.contains(source) {
            result.append("\(label) 的来源 \(source) 不受支持（可用：\(spec.allowedSources.joined(separator: "/"))）")
        } else if spec == nil, !["auto", "manual", "remote"].contains(source) {
            result.append("\(label) 的数据来源无效")
        }

        if provider.total <= 0 || provider.total > maxTotal || !provider.total.isFinite {
            result.append("\(label) 的总额度需在 0–\(Int(maxTotal)) 之间")
        }
        if provider.used < 0 || !provider.used.isFinite {
            result.append("\(label) 的已用额度不能为负数")
        } else if provider.total > 0, provider.used > provider.total {
            result.append("\(label) 的已用额度不能超过总额度")
        }

        if !unit.isEmpty && unit.count > maxUnitLength {
            result.append("\(label) 的单位不能超过 \(maxUnitLength) 个字符")
        }
        if !provider.resetDate.isEmpty, !isValidDate(provider.resetDate) {
            result.append("\(label) 的重置日期需为 YYYY-MM-DD")
        }
        if source == "remote" {
            if remote.isEmpty {
                result.append("\(label) 使用远端来源时必须填写 URL")
            } else if !isValidURL(remote) {
                result.append("\(label) 的远端 URL 需以 http:// 或 https:// 开头")
            }
        }
        if !executable.isEmpty && !(executable.hasPrefix("/") || executable.hasPrefix("~")) {
            result.append("\(label) 的 CLI 路径需为绝对路径")
        }
        return result
    }

    /// 清洗后配置：文本裁剪、单位缺省、数值夹紧、旧配置补齐规格默认值。
    static func sanitized(_ provider: AIProvider) -> AIProvider {
        var result = provider
        result.id = provider.id.trimmingCharacters(in: .whitespacesAndNewlines)
        result.name = String(result.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxNameLength))
        if result.name.isEmpty {
            result.name = AIProviderRegistry.displayName(for: result.id)
        }
        let spec = AIProviderRegistry.spec(for: result.id)
        result.source = ["auto", "manual", "remote"].contains(result.source)
            ? result.source : (spec?.defaultSource ?? "manual")
        if let spec, !spec.allowedSources.contains(result.source) {
            result.source = spec.defaultSource
        }
        result.total = min(max(result.total, 1), maxTotal)
        result.used = min(max(result.used, 0), result.total)
        let unit = String(result.unit.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxUnitLength))
        result.unit = unit.isEmpty ? (spec?.defaultUnit ?? "%") : unit
        result.resetDate = result.resetDate.trimmingCharacters(in: .whitespacesAndNewlines)
        if !result.resetDate.isEmpty, !isValidDate(result.resetDate) { result.resetDate = "" }
        result.note = String(result.note.trimmingCharacters(in: .whitespacesAndNewlines)
            .prefix(maxNoteLength))
        // 旧版本遗留的说明文案（含「手动填写」「自动采集」等旧说法），统一换成当前规格说明。
        if let spec, result.note.isEmpty || legacyNotes.contains(result.note)
            || result.note.hasSuffix("自动采集") {
            result.note = spec.note
        }
        result.remoteURL = result.remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        result.executablePath = result.executablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        return result
    }

    /// 以四种 AI 为骨架合并已有配置：去重、补齐新增服务、清洗字段。
    static func normalized(_ providers: [AIProvider]) -> [AIProvider] {
        var result: [AIProvider] = []
        var seen = Set<String>()
        for item in providers {
            let id = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !id.isEmpty, !seen.contains(id) else { continue }
            seen.insert(id)
            result.append(sanitized(item))
        }
        for spec in AIProviderRegistry.specs where !seen.contains(spec.id) {
            if let def = AIProviderRegistry.defaultProvider(id: spec.id) { result.append(def) }
        }
        return result.isEmpty
            ? AIProviderRegistry.specs.compactMap { AIProviderRegistry.defaultProvider(id: $0.id) }
            : result
    }

    private static func isValidDate(_ text: String) -> Bool {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard let date = formatter.date(from: text) else { return false }
        return formatter.string(from: date) == text
    }

    private static func isValidURL(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "http" || scheme == "https") && url.host != nil
    }
}
