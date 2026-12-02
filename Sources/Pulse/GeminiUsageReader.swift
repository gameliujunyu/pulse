import AppKit
import ApplicationServices

/// 读取 Gemini 应用「用量限额」页面里的真实额度。
///
/// Google 把这份数据放在只有应用自身才能访问的通道里（私有 OAuth 配置 + DPoP），
/// 本机没有明文接口：`auth` 只存 refresh token、日志只记方法名、本地库是加密 blob。
/// 唯一可读的入口是应用界面，因此这里通过辅助功能（Accessibility）读取页面文本。
///
/// 为了不打扰用户，只在「用量限额」页面已经打开时读取：不主动开窗、不抢焦点。
enum GeminiUsageReader {
    struct Usage {
        /// 「当前用量」已使用百分比（0...100）。
        var currentUsed: Double
        var currentReset: String?
        /// 「每周限额」已使用百分比（0...100）。
        var weeklyUsed: Double
        var weeklyReset: String?
        /// 「使用 AI 点数」里的剩余点数。
        var credits: Int?
        var capturedAt = Date()
    }

    static let bundleID = "com.google.GeminiMacOS"

    /// 是否已获得辅助功能权限。没有权限时只是读不到页面，不影响其他采集，也不弹窗。
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func geminiProcess() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == bundleID }
    }

    /// 只读取已经打开在屏幕上的「用量限额」页；没有就返回 nil。
    static func readVisible() -> Usage? {
        guard isTrusted, let app = geminiProcess() else { return nil }
        let element = AXUIElementCreateApplication(app.processIdentifier)
        // 目标应用无响应时 AX 默认会等很久，这里限制在 1 秒内返回，避免拖住刷新。
        AXUIElementSetMessagingTimeout(element, 1.0)
        return readUsageWindow(in: element)
    }

    /// 读取窗口标题里带「用量」的那一页。
    private static func readUsageWindow(in element: AXUIElement) -> Usage? {
        for window in windows(of: element) {
            let title = string(window, kAXTitleAttribute) ?? ""
            guard title.contains("用量") else { continue }
            if let usage = parse(staticTexts(in: window)) { return usage }
        }
        return nil
    }

    // MARK: - 文本解析

    /// 锚点中英文都认：Gemini.app 中文界面用「当前用量 / 每周限额」，
    /// 网页版用量页是英文「Current usage / Weekly limit」（系统语言或地区会变）。
    private static let currentAnchors = ["当前用量", "Current usage"]
    private static let weeklyAnchors = ["每周限额", "Weekly limit"]

    static func parse(_ lines: [String]) -> Usage? {
        let current = percent(in: lines, after: currentAnchors)
        let weekly = percent(in: lines, after: weeklyAnchors)
        guard let current, let weekly else { return nil }
        return Usage(currentUsed: current,
                     currentReset: reset(in: lines, after: currentAnchors),
                     weeklyUsed: weekly,
                     weeklyReset: reset(in: lines, after: weeklyAnchors),
                     credits: credits(in: lines))
    }

    /// 取锚点后最近一个带 % 的数值。必须这一行真的有 % 才算，
    /// 否则「Resets Dec 4 at 12:17 PM」里的 4 会被误当成 4%。
    private static func percent(in lines: [String], after anchors: [String]) -> Double? {
        guard let index = lines.firstIndex(where: { line in
            anchors.contains { line.contains($0) }
        }) else { return nil }
        for line in lines[index...].prefix(6) {
            if let value = numberBeforePercent(in: line) { return min(100, max(0, value)) }
        }
        return nil
    }

    /// 只取 % 号正前面紧挨着的数字，例如「8% used」→ 8。
    private static func numberBeforePercent(in text: String) -> Double? {
        guard let percentIndex = text.firstIndex(of: "%") else { return nil }
        var digits = ""
        for character in text[text.startIndex..<percentIndex].reversed() {
            if character.isNumber || character == "." {
                digits.append(character)
            } else if !digits.isEmpty {
                break
            }
        }
        guard !digits.isEmpty else { return nil }
        return Double(String(digits.reversed()))
    }

    /// 重置时间：中文「重置时间：…」、英文「Resets at … / Resets Dec 4 at …」。
    private static func reset(in lines: [String], after anchors: [String]) -> String? {
        guard let index = lines.firstIndex(where: { line in
            anchors.contains { line.contains($0) }
        }) else { return nil }
        for line in lines[index...].prefix(6) {
            if line.contains("重置时间") {
                let value = line
                    .replacingOccurrences(of: "重置时间：", with: "")
                    .replacingOccurrences(of: "重置时间:", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return value.isEmpty ? nil : value
            }
            if line.hasPrefix("Resets") {
                var value = String(line.dropFirst("Resets".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("at ") { value = String(value.dropFirst(3)) }
                return value.isEmpty ? nil : value
            }
        }
        return nil
    }

    private static func credits(in lines: [String]) -> Int? {
        guard let index = lines.firstIndex(where: { $0.contains("剩余点数") }) else { return nil }
        for line in lines[index...].prefix(3) {
            if let value = firstNumber(in: line, before: nil) { return Int(value) }
        }
        return nil
    }

    private static func firstNumber(in text: String, before suffix: String?) -> Double? {
        var digits = ""
        var seenDigit = false
        for character in text {
            if character.isNumber || character == "." {
                digits.append(character)
                seenDigit = true
            } else if seenDigit {
                if let marker = suffix, character == Character(marker) { break }
                if digits.isEmpty { continue }
                break
            }
        }
        return digits.isEmpty ? nil : Double(digits)
    }

    // MARK: - AX 辅助

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }

    private static func string(_ element: AXUIElement, _ name: String) -> String? {
        attribute(element, name) as? String
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    private static func windows(of element: AXUIElement) -> [AXUIElement] {
        (attribute(element, kAXWindowsAttribute) as? [AXUIElement]) ?? []
    }

    private static func staticTexts(in root: AXUIElement) -> [String] {
        var collected: [String] = []
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 20 else { return }
            if (string(element, kAXRoleAttribute) ?? "") == "AXStaticText",
               let value = string(element, kAXValueAttribute) {
                let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { collected.append(text) }
            }
            for child in children(of: element) { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return collected
    }
}
