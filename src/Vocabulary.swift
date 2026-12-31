import Foundation
import Synchronization

// MARK: - Personal Vocabulary & Phonetic Correction Dictionary

struct VocabStore: Sendable {
    struct Rule: Sendable {
        let wrong: String
        let right: String
        let isASCII: Bool
        var builtIn = false
    }

    private static let parsed = Mutex<(String, [TermEdit], VocabStore)?>(nil)
    private var compiled: NSRegularExpression?
    private var personalNames = [String]()
    private var manualKeys = Set<String>()
    private var manualSources = Set<String>()
    func manualConflict(_ pair: TermEdit) -> Bool {
        manualKeys.contains(pair.key) || manualSources.contains(pair.target.lowercased())
    }
    private var protectedKeys = Set<String>()
    private var contexts = [String: CorrectionContext]()
    // Include query strings and email tags where a word need not touch a path separator.
    private static let technicalToken = try! NSRegularExpression(
        pattern: #"(?:^|[\s，。；！？、（）“”])([^\s，。；！？、（）“”]*[/\\@][^\s，。；！？、（）“”]*)"#)
    private var lookup = [String: String]()
    var hotwords: [String] = []
    var replacements: [Rule] = []

    private static let filename = "vocab.txt"
    static var vocabURL: URL { CommunityDirectory.url.appendingPathComponent(filename) }

    @discardableResult
    static func ensureDefaultFile() -> Bool {
        guard let file = try? openVocabulary() else { return false }
        try? file.close()
        return true
    }

    private static func openVocabulary() throws -> FileHandle {
        try CommunityDirectory.withDirectory { dir in
            let flags = O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK
            var fd = openat(dir, filename, flags)
            if fd < 0 && errno == ENOENT {
                try createExample(in: dir)
                fd = openat(dir, filename, flags)
            }
            guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
            let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var st = stat()
            guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
                st.st_uid == getuid(), st.st_mode & 0o022 == 0, st.st_size <= 1_048_576
            else { throw CocoaError(.fileReadNoPermission) }
            return file
        }
    }

    private static func createExample(in dir: Int32) throws {
        let sample = """
            # QuickVoice Community · 易错词 => 正确词，对所有识别方式有效。
            # 只写一个词，仅苹果自带识别参考，取前 24 个。
            # 示例（去掉行首的 # 才会生效）
            # 示例项目
            # 快声示列 => 快声示例
            """
        let fd = openat(dir, filename, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        if fd < 0 && errno == EEXIST { return }
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try file.write(contentsOf: Data(sample.utf8))
        try file.close()
    }

    static func load() -> VocabStore { checked() ?? fromText("") }

    // Recognition can still use built-in rules when the file is damaged. A new
    // learned rule needs a successful conflict check, even for an empty file.
    static func checked() -> VocabStore? {
        do {
            let file = try openVocabulary()
            defer { try? file.close() }
            let data = try file.read(upToCount: 1_048_577) ?? Data()
            guard data.count <= 1_048_576, let text = String(data: data, encoding: .utf8) else { return nil }
            return fromText(text)
        } catch { return nil }
    }

    static func confirm(source: String, target: String) -> LearningIssue? {
        guard source.utf16.count <= 24, target.utf16.count <= 24 else { return .rule }
        guard !TermEdit.sensitive(source), !TermEdit.sensitive(target) else { return .privacy }
        let pair = TermEdit(source: source, target: target)
        guard pair.valid else { return .rule }
        return PersonalLexicon.shared.confirm(pair) {
            guard let vocab = checked() else { return .unreadable }
            return vocab.manualConflict(pair) ? .dictionary : nil
        }
    }

    static func fromText(_ text: String, learned: [TermEdit] = PersonalLexicon.shared.active) -> VocabStore {
        if let hit = parsed.withLock({ $0?.0 == text && $0?.1 == learned ? $0?.2 : nil }) { return hit }
        var store = VocabStore()
        var seen = Set<String>()
        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let sep: String? = line.contains("=>") ? "=>" : (line.contains("->") ? "->" : nil)
            if let sep = sep {
                let parts = line.components(separatedBy: sep)
                guard parts.count == 2 else { continue }  // Reject ambiguous multi-arrow lines
                let wrong = parts[0].trimmingCharacters(in: .whitespaces)
                let right = parts[1].trimmingCharacters(in: .whitespaces)
                if !wrong.isEmpty && !right.isEmpty {
                    let ascii = wrong.allSatisfy { $0.isASCII }
                    store.replacements.append(Rule(wrong: wrong, right: right, isASCII: ascii))
                    if seen.insert(right).inserted { store.hotwords.append(right) }
                }
            } else {
                if seen.insert(line).inserted { store.hotwords.append(line) }
            }
        }
        store.personalNames = store.hotwords
        var taken = Set(store.replacements.map { $0.wrong.lowercased() })
        let spelling = Dictionary(store.hotwords.map { ($0.lowercased(), $0) }, uniquingKeysWith: { x, _ in x })
        func add(_ from: String, _ to: String, builtIn: Bool = false) {
            guard taken.insert(from.lowercased()).inserted else { return }
            store.replacements.append(
                Rule(wrong: from, right: to, isASCII: from.allSatisfy(\.isASCII), builtIn: builtIn))
        }
        // Manual corrections win. Learned pairs are applied locally, never serialized as hints.
        store.manualSources = taken
        store.manualKeys = taken.union(spelling.keys)
        for entry in learned where entry.canPromote && !store.manualConflict(entry) {
            add(entry.source, entry.target)
            store.protectedKeys.insert(entry.key)
            store.contexts[entry.key] = entry.context
        }
        for group in AITerms.groups {
            let preferred = spelling[group[0].lowercased()] ?? group[0]
            for item in group { add(item, spelling[item.lowercased()] ?? preferred, builtIn: true) }
        }
        // Longest-first so longer terms always take priority
        store.replacements.sort { $0.wrong.count > $1.wrong.count }
        store.compile()
        parsed.withLock { $0 = (text, learned, store) }
        return store
    }

    private mutating func compile() {
        guard !replacements.isEmpty else { return }
        var patterns: [String] = []
        for rule in replacements {
            let escaped = NSRegularExpression.escapedPattern(for: rule.wrong)
            var pattern = rule.isASCII ? "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_]|\\.[0-9])" : escaped
            if rule.builtIn || protectedKeys.contains(rule.wrong.lowercased()) {
                protectedKeys.insert(rule.wrong.lowercased())
                pattern = #"(?<![./\\@-])"# + pattern + #"(?![/\\@-]|\.[A-Za-z0-9])"#
            }
            patterns.append(pattern)
        }
        let combined = patterns.joined(separator: "|")
        compiled = try? NSRegularExpression(pattern: combined, options: [.caseInsensitive])
        for r in replacements {
            let key = r.wrong.lowercased()
            if lookup[key] == nil { lookup[key] = r.right }
        }
    }

    /// Single pass, including rules whose output matches another rule.
    func applyDirectReplacements(_ text: String) -> String {
        guard let regex = compiled, !text.isEmpty else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        let technical =
            text.contains(where: { "/\\@".contains($0) })
            ? Self.technicalToken.matches(in: text, range: NSRange(location: 0, length: ns.length)) : []
        var next = 0
        var result = ""
        var cursor = 0
        for m in matches {
            if m.range.location > cursor {
                result += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
            }
            let matched = ns.substring(with: m.range)
            let key = matched.lowercased()
            while next < technical.count && NSMaxRange(technical[next].range) <= m.range.location { next += 1 }
            let protected = next < technical.count && technical[next].range(at: 1).location < NSMaxRange(m.range)
            let replacement = lookup[key] ?? matched
            if let context = contexts[key] {
                result +=
                    !protected && context.permits(in: ns, range: m.range, target: replacement) ? replacement : matched
            } else {
                result += protected && protectedKeys.contains(key) ? matched : replacement
            }
            cursor = m.range.location + m.range.length
        }
        if cursor < ns.length {
            result += ns.substring(from: cursor)
        }
        return result
    }

    // Only the local speech module receives promoted terms. Keep this list
    // separate from the cloud prompt and cap its cost on large dictionaries.
    func localHints(learned: [TermEdit]) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        // Context cannot be checked by the system recognizer before there is text.
        let recent = learned.lazy.reversed().filter { $0.context == nil && !manualConflict($0) }
        let user = Array(recent.prefix(8).map(\.target)) + Array(personalNames.prefix(24))
        for word in user + AITerms.hints {
            guard word.count <= 48, !TermEdit.sensitive(word), seen.insert(word.lowercased()).inserted else { continue }
            result.append(word)
            if result.count == 52 { break }
        }
        return result
    }
}
