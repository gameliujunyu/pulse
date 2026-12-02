import AppKit

// MARK: - 进度展示形态与动画

/// 进度组件的呈现形态：圆环 / 进度条。原始调用默认圆环，保证向后兼容。
enum ProgressShape: String, Codable, CaseIterable {
    case ring
    case bar

    var title: String {
        switch self {
        case .ring: return "圆环"
        case .bar: return "进度条"
        }
    }
}

/// 进度变化时的动画方式。
enum ProgressAnimation: String, Codable, CaseIterable {
    case none
    case linear
    case easeInOut

    var title: String {
        switch self {
        case .none: return "无"
        case .linear: return "线性"
        case .easeInOut: return "缓入缓出"
        }
    }
}

// MARK: - 样式配置

/// 一份完整的进度展示样式。所有字段都有默认值，缺省即等价于原有圆环组件。
struct ProgressStyle: Codable, Equatable {
    var shape: ProgressShape = .ring
    /// 进度百分比 0–100，绘制前统一夹紧；支持任意有限数值。
    var value: Double = 0
    /// 主色（填充 / 进度弧），支持 #RGB / #RRGGBB / #RRGGBBAA。
    var primaryColor: String = "#32D74B"
    /// 背景色（轨道 / 圆环底），同样支持十六进制写法。
    var backgroundColor: String = "#FFFFFF24"
    /// 进度文本颜色；默认白色，适配深色面板 / 悬浮窗。
    var textColor: String = "#FFFFFF"
    /// 圆环直径或进度条高度外的整体尺寸（点）。
    var size: CGFloat = 96
    /// 圆环线宽（shape=ring）或进度条高度（shape=bar）。
    var thickness: CGFloat = 6
    /// 进度条圆角；圆环形态下忽略。负数按 0 处理，超过厚度一半自动夹紧。
    var cornerRadius: CGFloat = 3
    /// 是否显示文本。
    var showsText: Bool = true
    /// 自定义文本；为空时按 value 生成「N%」。
    var text: String = ""
    /// 动画效果。
    var animation: ProgressAnimation = .easeInOut
    /// 动画时长（秒），0 表示瞬间完成。
    var animationDuration: Double = 0.3

    static let `default` = ProgressStyle()

    /// 默认无参构造：所有字段取上述默认值。
    init() {}

    private enum CodingKeys: String, CodingKey {
        case shape, value, primaryColor, backgroundColor, textColor
        case size, thickness, cornerRadius, showsText, text, animation, animationDuration
    }

    /// 自定义解码：每个字段都允许缺失并回退默认值，兼容手写或不完整的配置。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let base = ProgressStyle.default
        shape = (try? c.decodeIfPresent(ProgressShape.self, forKey: .shape)) ?? base.shape
        value = (try? c.decodeIfPresent(Double.self, forKey: .value)) ?? base.value
        primaryColor = (try? c.decodeIfPresent(String.self, forKey: .primaryColor)) ?? base.primaryColor
        backgroundColor = (try? c.decodeIfPresent(String.self, forKey: .backgroundColor)) ?? base.backgroundColor
        textColor = (try? c.decodeIfPresent(String.self, forKey: .textColor)) ?? base.textColor
        size = (try? c.decodeIfPresent(CGFloat.self, forKey: .size)) ?? base.size
        thickness = (try? c.decodeIfPresent(CGFloat.self, forKey: .thickness)) ?? base.thickness
        cornerRadius = (try? c.decodeIfPresent(CGFloat.self, forKey: .cornerRadius)) ?? base.cornerRadius
        showsText = (try? c.decodeIfPresent(Bool.self, forKey: .showsText)) ?? base.showsText
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? base.text
        animation = (try? c.decodeIfPresent(ProgressAnimation.self, forKey: .animation)) ?? base.animation
        animationDuration = (try? c.decodeIfPresent(Double.self, forKey: .animationDuration))
            ?? base.animationDuration
    }

    // 边界常量
    static let minValue: Double = 0
    static let maxValue: Double = 100
    static let minSize: CGFloat = 20
    static let maxSize: CGFloat = 600
    static let minThickness: CGFloat = 1
    static let maxThickness: CGFloat = 200
    static let maxCornerRadius: CGFloat = 100
    static let maxTextLength = 40
    static let maxAnimationDuration: Double = 5

    /// 校验问题清单：用于设置界面提示，空数组表示配置合法。
    func validationErrors() -> [String] {
        var errors: [String] = []
        if !value.isFinite {
            errors.append("进度值必须是有限数字")
        }
        if primaryColor.parseHexColor() == nil {
            errors.append("主色不是有效的十六进制颜色")
        }
        if backgroundColor.parseHexColor() == nil {
            errors.append("背景色不是有效的十六进制颜色")
        }
        if textColor.parseHexColor() == nil {
            errors.append("文本颜色不是有效的十六进制颜色")
        }
        if size < Self.minSize || size > Self.maxSize || !size.isFinite {
            errors.append("尺寸需在 \(Int(Self.minSize))–\(Int(Self.maxSize)) 之间")
        }
        if thickness < Self.minThickness || thickness > Self.maxThickness || !thickness.isFinite {
            errors.append("线宽 / 高度需在 \(Int(Self.minThickness))–\(Int(Self.maxThickness)) 之间")
        }
        if cornerRadius < 0 || cornerRadius > Self.maxCornerRadius || !cornerRadius.isFinite {
            errors.append("圆角需在 0–\(Int(Self.maxCornerRadius)) 之间")
        }
        if text.count > Self.maxTextLength {
            errors.append("文本不能超过 \(Self.maxTextLength) 个字符")
        }
        if animationDuration < 0 || animationDuration > Self.maxAnimationDuration || !animationDuration.isFinite {
            errors.append("动画时长需在 0–\(Int(Self.maxAnimationDuration)) 秒之间")
        }
        return errors
    }

    /// 清洗后的配置：夹紧数值、修正非法颜色与超长文本，绝不返回崩溃性数据。
    func sanitized() -> ProgressStyle {
        var result = self
        result.value = Self.clamp(value.isFinite ? value : 0, Self.minValue, Self.maxValue)
        result.primaryColor = primaryColor.parseHexColor() == nil
            ? Self.default.primaryColor : normalizedHex(primaryColor)
        result.backgroundColor = backgroundColor.parseHexColor() == nil
            ? Self.default.backgroundColor : normalizedHex(backgroundColor)
        result.textColor = textColor.parseHexColor() == nil
            ? Self.default.textColor : normalizedHex(textColor)
        result.size = Self.clamp(size.isFinite ? size : Self.default.size, Self.minSize, Self.maxSize)
        result.thickness = Self.clamp(thickness.isFinite ? thickness : Self.default.thickness,
                                      Self.minThickness, Self.maxThickness)
        result.cornerRadius = Self.clamp(cornerRadius.isFinite ? cornerRadius : 0,
                                         0, Self.maxCornerRadius)
        if shape == .bar {
            result.cornerRadius = min(result.cornerRadius, result.thickness / 2)
        }
        result.text = String(text.prefix(Self.maxTextLength))
        result.animationDuration = Self.clamp(
            animationDuration.isFinite ? animationDuration : Self.default.animationDuration,
            0, Self.maxAnimationDuration)
        return result
    }

    /// 最终绘制的进度比例 0–1，NaN / inf / 越界一律安全处理。
    var ratio: CGFloat {
        let safe = value.isFinite ? Self.clamp(value, Self.minValue, Self.maxValue) : 0
        return CGFloat(safe / Self.maxValue)
    }

    /// 最终显示的文本；未自定义时用百分比。
    var displayText: String {
        guard showsText else { return "" }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "\(Int((value.isFinite ? Self.clamp(value, 0, 100) : 0).rounded()))%" : trimmed
    }

    private func normalizedHex(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.hasPrefix("#") ? trimmed : "#" + trimmed
    }

    private static func clamp<T: Comparable>(_ value: T, _ lower: T, _ upper: T) -> T {
        min(max(value, lower), upper)
    }
}

// MARK: - 十六进制颜色解析

extension String {
    /// 解析 #RGB / #RRGGBB / #RRGGBBAA（允许省略 #），失败返回 nil。
    func parseHexColor() -> NSColor? {
        var hex = trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard !hex.isEmpty, hex.count == 3 || hex.count == 6 || hex.count == 8,
              hex.allSatisfy({ $0.isHexDigit }) else { return nil }

        if hex.count == 3 {
            hex = hex.map { "\($0)\($0)" }.joined()
        }
        var numbers: [UInt32] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            guard let byte = UInt32(hex[index..<next], radix: 16) else { return nil }
            numbers.append(byte)
            index = next
        }
        guard numbers.count == 3 || numbers.count == 4 else { return nil }
        let r = CGFloat(numbers[0]) / 255
        let g = CGFloat(numbers[1]) / 255
        let b = CGFloat(numbers[2]) / 255
        let a = numbers.count == 4 ? CGFloat(numbers[3]) / 255 : 1
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: a)
    }
}
