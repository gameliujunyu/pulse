import Foundation

/// 用户可见的软件名称。内部标识（bundle id、配置目录、target 名）保持 Pulse 不变，
/// 以免破坏已有配置与会话的兼容性。
enum AppBrand {
    static let displayName = "用量监控"
}

// MARK: - Models

struct Snapshot {
    var date: Date = Date()
    var aiProviders: [AIProviderState] = []
    /// 当前激活的 AI id，面板中会排在最前。
    var activeProviderID: String = AIProviderRegistry.defaultActiveID
    /// 按 AI id 分组的自定义额度展示项；为空时对应 AI 使用自动采集的默认展示。
    var displayItems: [String: [QuotaDisplayItem]] = [:]
}
