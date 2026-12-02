import Foundation

/// 单个 AI 下的一条自定义额度展示项。
/// value 为 -1 表示输入框中出现了非法数值，保存前会被校验拦截。
struct QuotaDisplayItem: Codable, Equatable {
    var id: String
    var name: String
    var value: Double
    var unit: String
    var note: String
    var order: Int

    init(id: String = UUID().uuidString,
         name: String = "",
         value: Double = 0,
         unit: String = "%",
         note: String = "",
         order: Int = 0) {
        self.id = id
        self.name = name
        self.value = value
        self.unit = unit
        self.note = note
        self.order = order
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id)) ?? nil
        id = rawID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? UUID().uuidString
        name = (try? c.decodeIfPresent(String.self, forKey: .name)) ?? ""
        if let number = try? c.decodeIfPresent(Double.self, forKey: .value) {
            value = number
        } else if let string = try? c.decodeIfPresent(String.self, forKey: .value),
                  let number = Double(string.trimmingCharacters(in: .whitespacesAndNewlines)) {
            value = number
        } else {
            value = -1
        }
        unit = (try? c.decodeIfPresent(String.self, forKey: .unit)) ?? "%"
        note = (try? c.decodeIfPresent(String.self, forKey: .note)) ?? ""
        order = (try? c.decodeIfPresent(Int.self, forKey: .order)) ?? 0
    }

    // MARK: 限制

    static let maxNameLength = 24
    static let maxUnitLength = 8
    static let maxNoteLength = 60
    static let maxValue: Double = 1_000_000
    static let maxOrder = 99
    static let maxItemsPerAI = 6

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedUnit: String { unit.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// 面板中展示的额度名称，空值回退为通用名称。
    var displayName: String { trimmedName.isEmpty ? "额度" : trimmedName }
    var displayUnit: String { trimmedUnit.isEmpty ? "%" : trimmedUnit }

    var valueText: String {
        let rounded = value.rounded()
        return rounded == value ? String(format: "%.0f", value) : String(format: "%.1f", value)
    }

    // MARK: 校验与清洗

    /// 返回阻止保存的错误。label 用于定位是哪个 AI 的哪一条配置。
    func validationErrors(label: String) -> [String] {
        var errors: [String] = []
        if trimmedName.isEmpty {
            errors.append("\(label) 的额度名称不能为空")
        }
        if value < 0 || value > Self.maxValue || !value.isFinite {
            errors.append("\(label) 的数值需在 0–\(Int(Self.maxValue)) 之间")
        }
        if order < 0 {
            errors.append("\(label) 的显示顺序需为 0 或正整数")
        }
        return errors
    }

    /// 对合法配置做边界清洗：超长文本截断、顺序夹紧、单位默认值。
    /// 非法数值不在此处修正，由 validate 拦截。
    func sanitized() -> QuotaDisplayItem {
        var result = self
        result.name = String(trimmedName.prefix(Self.maxNameLength))
        let unit = String(trimmedUnit.prefix(Self.maxUnitLength))
        result.unit = unit.isEmpty ? "%" : unit
        let note = String(trimmedNote.prefix(Self.maxNoteLength))
        result.note = note
        result.order = min(max(order, 0), Self.maxOrder)
        if result.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.id = UUID().uuidString
        }
        return result
    }

    /// 按显示顺序排序；相同顺序保持稳定，并按 id 去重（避免重复条目）。
    static func normalized(_ items: [QuotaDisplayItem]) -> [QuotaDisplayItem] {
        var seen = Set<String>()
        let unique = items.compactMap { item -> QuotaDisplayItem? in
            guard !seen.contains(item.id) else { return nil }
            seen.insert(item.id)
            return item.sanitized()
        }
        return unique.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.order != rhs.element.order { return lhs.element.order < rhs.element.order }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }
}

/// 额度展示配置的校验助手，集中处理空值、非法数值、超长文本等边界。
enum QuotaDisplayValidator {
    /// 校验全部 AI 的展示配置，返回阻止保存的错误文案。
    static func errors(in itemsByAI: [String: [QuotaDisplayItem]], names: [String: String]) -> [String] {
        var errors: [String] = []
        for (id, items) in itemsByAI {
            if items.count > QuotaDisplayItem.maxItemsPerAI {
                errors.append("\(names[id] ?? id) 最多配置 \(QuotaDisplayItem.maxItemsPerAI) 条额度")
            }
            for (index, item) in items.enumerated() {
                errors.append(contentsOf: item.validationErrors(
                    label: "\(names[id] ?? id) 第 \(index + 1) 条"))
            }
        }
        return errors
    }

    /// 清洗并丢弃无效项：文件读取与面板渲染时兜底，保证 UI 不会出现空值或非法数值。
    static func usable(_ items: [QuotaDisplayItem]) -> [QuotaDisplayItem] {
        QuotaDisplayItem.normalized(items).filter { item in
            !item.trimmedName.isEmpty && item.value >= 0 && item.value.isFinite
        }
    }
}
