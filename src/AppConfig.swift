import Darwin
import Foundation

// MARK: - Resilient Config

enum InputMode: String, CaseIterable, Codable, Sendable {
    case adaptive, fast, polish, verbatim
    var label: String {
        switch self {
        case .adaptive: "智能"
        case .fast: "极速"
        case .polish: "精修"
        case .verbatim: "原文"
        }
    }
    var detail: String {
        switch self {
        case .adaptive: "长句、口吃或改口时整理"
        case .fast: "本机整理，不另发润色请求"
        case .polish: "沿用旧版逐句润色"
        case .verbatim: "不整理口述，仍应用词库"
        }
    }
    // A signal only requests review. It never deletes words locally.
    static let adaptiveLength = 40
    private static let disfluency = try! NSRegularExpression(
        pattern:
            #"呃|嗯|额[，,。…]|那个[，,、…]|就是说[，,、…]|不对[，,。…]|算了[，,、\s]*还是|说错了|应该是说|啊不是|哦不是|我是说|重新说|([\p{Han}]{2,8})[，,、\s…]*\1|([我你他她它这那在是有不就要给和])[，,、\s…]*\2"#
    )
    func needsPolish(_ text: String, url: URL) -> Bool {
        guard text.count >= 4, Transcriber.isSiliconFlowHost(url) else { return false }
        switch self {
        case .fast, .verbatim: return false
        case .polish: return true
        case .adaptive:
            return text.count >= Self.adaptiveLength
                || Self.disfluency.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }
}

struct AppConfig: Codable, Sendable {
    var apiProvider: String = "openai"  // "openai" (SiliconFlow/Groq) or "gemini"
    var apiKey: String = ""  // Legacy single key (kept for backward compatibility)
    var openaiApiKey: String = ""  // SiliconFlow / OpenAI-compatible key
    var geminiApiKey: String = ""  // Google Gemini key
    var geminiModel: String = "gemini-3.5-flash-lite"
    var openaiBaseURL: String = "https://api.siliconflow.cn/v1"
    var openaiModel: String = "Qwen/Qwen3-ASR-1.7B"
    static let defaultPolishModel = "Qwen/Qwen3-8B"
    static let adaptiveRange = 300...5000
    static let polishCharacterLimit = 1984
    func polishBudget(characters n: Int) -> (tokens: Int, milliseconds: Int)? {
        guard n > 0, n <= Self.polishCharacterLimit else { return nil }
        let extra = max(0, n - 128) * 5
        let base = mode == .adaptive ? adaptiveTimeoutMs : 5000
        return (max(512, 128 + 2 * n), min(15000, base + extra))
    }
    static func validPolishModel(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 128
            && id.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                    || [45, 46, 47, 58, 95].contains($0)
            }
    }
    var polishModel = Self.defaultPolishModel
    var adaptiveTimeoutMs = 1200
    var removeFillers: Bool = true  // also written for 1.2.x compatibility
    private var inputMode: InputMode = .adaptive
    var mode: InputMode {
        get { removeFillers ? inputMode : .verbatim }
        set {
            inputMode = newValue
            removeFillers = newValue != .verbatim
        }
    }
    var triggerKeyCode: Int = 61  // Right Option
    var inputDeviceUID: String = ""
    var inputDeviceName: String = ""  // empty = system default
    var restoreClipboard: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiProvider = try c.decodeIfPresent(String.self, forKey: .apiProvider) ?? "openai"
        guard apiProvider == "openai" || apiProvider == "gemini" else {
            throw DecodingError.dataCorruptedError(
                forKey: .apiProvider, in: c, debugDescription: "Unknown API provider")
        }
        apiKey = try c.decodeIfPresent(String.self, forKey: .apiKey) ?? ""
        openaiApiKey = try c.decodeIfPresent(String.self, forKey: .openaiApiKey) ?? ""
        geminiApiKey = try c.decodeIfPresent(String.self, forKey: .geminiApiKey) ?? ""
        geminiModel = try c.decodeIfPresent(String.self, forKey: .geminiModel) ?? "gemini-3.5-flash-lite"
        openaiBaseURL = try c.decodeIfPresent(String.self, forKey: .openaiBaseURL) ?? "https://api.siliconflow.cn/v1"
        openaiModel = try c.decodeIfPresent(String.self, forKey: .openaiModel) ?? "Qwen/Qwen3-ASR-1.7B"
        let model = try c.decodeIfPresent(String.self, forKey: .polishModel) ?? Self.defaultPolishModel
        polishModel = Self.validPolishModel(model) ? model : Self.defaultPolishModel
        let timeout = try c.decodeIfPresent(Int.self, forKey: .adaptiveTimeoutMs) ?? 1200
        adaptiveTimeoutMs = Self.adaptiveRange.contains(timeout) ? timeout : 1200
        removeFillers = try c.decodeIfPresent(Bool.self, forKey: .removeFillers) ?? true
        inputMode = (try? c.decode(InputMode.self, forKey: .inputMode)) ?? .adaptive
        if inputMode == .verbatim { removeFillers = false }
        triggerKeyCode = try c.decodeIfPresent(Int.self, forKey: .triggerKeyCode) ?? 61
        inputDeviceUID = try c.decodeIfPresent(String.self, forKey: .inputDeviceUID) ?? ""
        inputDeviceName = try c.decodeIfPresent(String.self, forKey: .inputDeviceName) ?? ""
        restoreClipboard = try c.decodeIfPresent(Bool.self, forKey: .restoreClipboard) ?? false

        // Seamless migration from legacy single apiKey
        let legacy = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !legacy.isEmpty {
            if legacy.hasPrefix("AIza") || legacy.hasPrefix("AQ.") {
                if geminiApiKey.isEmpty { geminiApiKey = legacy }
            } else {
                if openaiApiKey.isEmpty { openaiApiKey = legacy }
            }
        }
    }

    var knownProvider: Bool { apiProvider == "openai" || apiProvider == "gemini" }

    func activeApiKey() -> String {
        guard knownProvider else { return "" }
        if apiProvider == "gemini" {
            let g = geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !g.isEmpty { return g }
            let legacy = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            return (legacy.hasPrefix("AIza") || legacy.hasPrefix("AQ.")) ? legacy : ""
        } else {
            let o = openaiApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !o.isEmpty { return o }
            let legacy = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            return (legacy.hasPrefix("AIza") || legacy.hasPrefix("AQ.")) ? "" : legacy
        }
    }

    static func load(fallback: AppConfig? = nil) -> (config: AppConfig, error: String?) {
        do {
            let config = try CommunityDirectory.withDirectory { dir -> AppConfig? in
                guard let data = try ConfigFile.read(dir) else { return nil }
                return try JSONDecoder().decode(AppConfig.self, from: data)
            }
            return (config ?? fallback ?? AppConfig(), nil)
        } catch {
            QVLogger.log("Config load failed")
            return (fallback ?? AppConfig(), "设置文件无法读取，已保留原来的设置")
        }
    }

    enum SaveError: Error { case busy }

    @discardableResult
    func save() -> Bool {
        (try? updating { $0 = self }) != nil
    }

    /// Read and merge under the same configuration lock so edits to unrelated
    /// fields cannot clobber one another between load and replacement.
    func updating(_ change: (inout AppConfig) -> Void) throws -> AppConfig {
        try CommunityDirectory.withDirectory { dir in
            var next = self
            try ConfigFile.write(to: dir) {
                if let data = try ConfigFile.read(dir) {
                    next = try JSONDecoder().decode(AppConfig.self, from: data)
                }
                change(&next)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                return try encoder.encode(next)
            }
            return next
        }
    }
}

/// Resolve both path components relative to an open directory. Never follow a
/// redirected settings path or publish a file with wider permissions.
private enum ConfigFile {
    private static let name = "config.json"
    private static let maxSize = 1_048_576
    private static func valid(_ st: stat) -> Bool {
        st.st_mode & S_IFMT == S_IFREG && st.st_uid == getuid() && st.st_nlink == 1
            && st.st_size > 0 && st.st_size <= maxSize
    }

    static func read(_ dir: Int32) throws -> Data? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, valid(st),
            let data = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: maxSize + 1),
            data.count == st.st_size
        else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    private static func identity(_ dir: Int32) throws -> ino_t? {
        var st = stat()
        if fstatat(dir, name, &st, AT_SYMLINK_NOFOLLOW) == 0 {
            guard valid(st) else { throw CocoaError(.fileWriteNoPermission) }
            return st.st_ino
        }
        guard errno == ENOENT else { throw CocoaError(.fileWriteUnknown) }
        return nil
    }

    // Keep a stable inode across atomic config replacements. The learning table
    // uses the directory lock and can commit independently of this transaction.
    private static let lockName = ".config.lock"

    private static func lockIsCurrent(_ fd: Int32, in dir: Int32) -> Bool {
        var held = stat()
        var named = stat()
        return fstat(fd, &held) == 0 && held.st_mode & S_IFMT == S_IFREG
            && held.st_uid == getuid() && held.st_nlink == 1 && held.st_size == 0
            && held.st_mode & 0o7777 == 0o600
            && fstatat(dir, lockName, &named, AT_SYMLINK_NOFOLLOW) == 0
            && named.st_dev == held.st_dev && named.st_ino == held.st_ino
    }

    static func write(to dir: Int32, encode: () throws -> Data) throws {
        let lock = openat(dir, lockName, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard lock >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(lock) }
        guard lockIsCurrent(lock, in: dir) else { throw CocoaError(.fileWriteNoPermission) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw AppConfig.SaveError.busy }
            throw CocoaError(.fileWriteUnknown)
        }
        guard lockIsCurrent(lock, in: dir) else { throw CocoaError(.fileWriteNoPermission) }
        let original = try identity(dir)
        let data = try encode()
        guard data.count <= maxSize else { throw CocoaError(.fileWriteUnknown) }
        // Only the app's own directory may be tightened on a successful write path.
        guard fchmod(dir, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        let temp = ".config-\(UUID().uuidString)"
        let fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteUnknown) }
        defer { close(fd) }
        do {
            guard fchmod(fd, 0o600) == 0 else { throw CocoaError(.fileWriteNoPermission) }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: data)
            guard fsync(fd) == 0, lockIsCurrent(lock, in: dir), try identity(dir) == original,
                renameat(dir, temp, dir, name) == 0
            else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlinkat(dir, temp, 0)
            throw error
        }
    }
}
