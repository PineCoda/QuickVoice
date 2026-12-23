import Cocoa
import Foundation

enum ProductInfo {
    static let bundleID = "org.quickvoice.community"
    static let install = URL(fileURLWithPath: "/Applications/QuickVoice Community.app", isDirectory: true)
    static func version(at root: URL) -> String? {
        guard let bytes = try? Data(contentsOf: root.appendingPathComponent("Contents/Info.plist")),
            let info = try? PropertyListSerialization.propertyList(from: bytes, format: nil) as? [String: Any],
            info["CFBundleIdentifier"] as? String == bundleID,
            let version = info["CFBundleShortVersionString"] as? String,
            let build = info["CFBundleVersion"] as? String
        else { return nil }
        return "\(version)（构建 \(build)）"
    }
    // Capture on launch. A later bundle swap must not relabel this running process.
    static let running = version(at: Bundle.main.bundleURL) ?? "开发构建"
    static var displayVersion: String { running.components(separatedBy: "（").first ?? running }
    static var displayInstalled: String { installed.components(separatedBy: "（").first ?? installed }
    static var headline: String { "QuickVoice Community \(displayVersion) · 运行中" }
    static var installed: String { version(at: install) ?? "未找到可核对的版本" }
    static var installedLine: String { version(at: install).map { "应用程序目录  \($0)" } ?? "未检测到已安装的社区版，不影响当前副本运行" }
    /// True only when a newer build was installed over the running copy.
    static var needsRelaunch: Bool {
        Bundle.main.bundleURL.standardizedFileURL == install.standardizedFileURL && running != installed
    }
    static var location: String {
        let same = Bundle.main.bundleURL.standardizedFileURL == install.standardizedFileURL
        if same && running != installed { return "安装包已经更新，退出后重开才能使用新版本。" }
        return same ? "正在运行已安装的版本。" : "正在运行独立副本，应用程序目录中的版本单独列出。"
    }
}

/// Generic public spellings. Local vocabulary and corrections always take priority.
enum AITerms {
    static let groups: [[String]] = [
        ["QuickVoice", "Quick Voice", "Quick-Voice"], ["GitHub", "Git Hub"],
        ["ChatGPT", "Chat GPT"], ["Claude Code", "ClaudeCode"], ["Codex", "Code X"],
        ["Gemini"], ["OpenAI", "Open AI"], ["DeepSeek", "Deep Seek"],
        ["Qwen3-ASR", "Qwen 3 ASR"], ["SenseVoiceSmall", "Sense Voice Small"],
        ["SenseVoice", "Sense Voice"], ["Swift"], ["Xcode", "X Code"],
        ["macOS", "Mac OS"], ["JSON"], ["API", "A P I"], ["ASR", "A S R"],
        ["MCP", "M C P"], ["Python"], ["Docker"],
    ]
    static let hints = groups.map { $0[0] }
}
