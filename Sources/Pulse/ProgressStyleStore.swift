import Foundation

/// 进度展示样式的持久化：一份全局配置，同时作用于菜单栏面板与悬浮窗。
/// 文件损坏或字段非法时回退默认值，绝不影响应用启动。
final class ProgressStyleStore {
    static let shared = ProgressStyleStore()

    let fileURL: URL
    private(set) var style: ProgressStyle

    init(fileURL: URL? = nil) {
        let resolved = fileURL ?? URL(fileURLWithPath: NSHomeDirectory() + "/.config/pulse/progress.json")
        self.fileURL = resolved
        self.style = Self.read(from: resolved) ?? .default
    }

    private static func read(from url: URL) -> ProgressStyle? {
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(ProgressStyle.self, from: data)
        else { return nil }
        return decoded.sanitized()
    }

    @discardableResult
    func save(_ style: ProgressStyle) -> ProgressStyle {
        let clean = style.sanitized()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(clean) {
            try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? data.write(to: fileURL, options: .atomic)
        }
        self.style = clean
        return clean
    }
}
