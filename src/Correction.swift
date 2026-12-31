import CryptoKit
import Darwin
import Foundation
import Synchronization

struct TermEdit: Codable, Hashable, Sendable {
    let source: String
    let target: String
    // Derive the policy once, when loading or learning a pair. Do not serialize it
    // or compute hundreds of phonetic transforms on the first transcription.
    let context: CorrectionContext?
    private enum CodingKeys: CodingKey { case source, target }

    init(source: String, target: String) {
        self.source = source
        self.target = target
        context = CorrectionContext(source: source, target: target)
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            source: try values.decode(String.self, forKey: .source),
            target: try values.decode(String.self, forKey: .target))
    }

    var key: String { source.lowercased() }

    static func latin(_ c: Character) -> Bool { c.isASCII && c.isLetter }
    static func han(_ c: Character) -> Bool {
        c.unicodeScalars.count == 1 && (0x3400...0x9fff).contains(c.unicodeScalars.first!.value)
    }
    static func sensitive(_ t: String) -> Bool {
        let lower = t.lowercased()
        return [
            "密码", "密钥", "口令", "验证码", "银行卡", "身份证", "账号", "私钥", "password", "bearer",
            "secret", "api key", "apikey", "token", "sk-", "pk-", "http:", "https:", "@", "www.", "授权码",
        ].contains { lower.contains($0) }
    }
    static func term(_ s: String) -> Bool {
        guard (2...24).contains(s.count), s.first != " ", s.last != " ", !sensitive(s),
            !s.contains("  "), s.filter({ $0 == " " }).count <= 2,
            s.allSatisfy({ latin($0) || han($0) || $0 == " " })
        else { return false }
        if s.contains(where: han) { return s.count <= 8 && !s.contains(" ") }
        return s.split(separator: " ").allSatisfy { $0.count <= 15 }
    }
    static func reading(_ word: String) -> String? {
        word.applyingTransform(.mandarinToLatin, reverse: false)?
            .folding(options: .diacriticInsensitive, locale: Locale(identifier: "zh_CN"))
    }

    var valid: Bool { source != target && Self.term(source) && Self.term(target) }

    // Keep the legacy veto on single Han homophones, even in an expanded term.
    var canPromote: Bool {
        guard valid else { return false }
        guard source.count == target.count else { return true }
        let changed = zip(source, target).filter { $0 != $1 }
        guard changed.count == 1, let (a, b) = changed.first, Self.han(a), Self.han(b) else { return true }
        guard let lhs = Self.reading(String(a)), let rhs = Self.reading(String(b)) else { return false }
        return lhs != rhs
    }
}

// Infer the guard from a learned pair only. Never save the text around a correction.
enum CorrectionContext: Sendable {
    case military, medical, sameReading, familyFragment

    init?(source: String, target word: String) {
        guard (2...8).contains(word.utf16.count), word.allSatisfy(TermEdit.han) else { return nil }
        if ["军", "兵", "军团", "舰队", "将领"].contains(where: word.hasSuffix) {
            self = .military
        } else if source.hasSuffix("家"), word.hasSuffix("家"), word.count <= 3 {
            // Previous versions sometimes learned the prefix of a longer compound.
            self = .familyFragment
        } else if ["菌", "病毒", "病原体"].contains(where: word.hasSuffix) {
            self = .medical
        } else if word.utf16.count == 2, source.utf16.count == 2,
            source.first != word.first, source.last != word.last, source.allSatisfy(TermEdit.han),
            let pronunciation = TermEdit.reading(source), pronunciation == TermEdit.reading(word)
        {
            self = .sameReading
        } else {
            return nil
        }
    }

    // Keep short surname-led terms together even when a predicate follows.
    static let compoundEndings = ["家军", "家将", "家兵", "将军", "元帅", "军团", "舰队"]
    private static func any(_ words: [String]) -> NSRegularExpression {
        try! NSRegularExpression(pattern: words.joined(separator: "|"))
    }
    private static let militaryWords = any([
        "北宋", "南宋", "宋朝", "宋代", "宋军", "西夏", "金军", "辽军", "家军", "军队", "军团", "部队",
        "兵马", "兵力", "将士", "将领", "将军", "统帅", "驻军", "边防", "战场", "朝廷", "皇帝", "军制",
        "出征", "参战", "攻城", "出兵", "平叛", "抗金", "征讨", "驻扎", "调兵", "军史", "军营", "战史",
    ])
    private static let commands = ["统领", "率领", "调动", "派遣", "征调", "驻扎", "指挥", "统帅", "增援", "组建", "统率"]
    private static let campaigns = [
        "出征", "参战", "凯旋", "迎战", "抗金", "作战", "出战", "攻城", "驻扎", "出兵", "平叛", "征讨", "进军",
        "攻打", "驻守", "进攻", "撤军", "军制", "将帅", "并肩作战", "主力", "将领", "兵力", "将士", "大营", "军营", "驻地", "统帅", "编制", "战力", "战斗力",
        "战史", "名将", "军史",
    ]
    private static let medicalWords = any([
        "感染", "培养", "微生物", "病原", "病毒", "真菌", "抗生素", "消毒", "灭菌", "杀菌", "肠道",
        "繁殖", "菌落", "菌群", "发酵", "显微镜", "免疫", "细胞", "传染", "样本", "检测", "滋生",
        "污染", "耐药", "药物", "炎症", "有害", "有益", "致病", "清洁", "生物", "数量", "食物", "食品", "检出", "防疫",
        "化验", "超标", "滋长", "种类", "形态", "结构", "疾病", "检验", "医生", "军医", "患者", "病人", "医院", "基因",
    ])
    // With only a dynasty or a metaphorical fight as evidence, keep the
    // literal meaning when the same clause describes archaeology or hygiene.
    private static let literalTopics = any([
        "考古", "发掘", "出土", "化石", "遗骸", "样品", "食堂", "厨师", "厨房", "卫生", "洗手", "餐具", "餐饮",
    ])
    private static let boundary = CharacterSet(charactersIn: "，。！？；、：,.;!?:\n\r")
    private static let literal = CharacterSet(charactersIn: "\"'“”‘’「」『』《》\u{0060}/\\@_-")

    func permits(in text: NSString, range: NSRange, target: String) -> Bool {
        let end = NSMaxRange(range)
        let start = max(0, range.location - 18)
        let prefix = text.substring(with: NSRange(location: start, length: range.location - start))
        let suffix = text.substring(with: NSRange(location: end, length: min(18, text.length - end)))
        if let c = prefix.unicodeScalars.last, Self.literal.contains(c) { return false }
        if let c = suffix.unicodeScalars.first, Self.literal.contains(c) { return false }
        let left = prefix.components(separatedBy: Self.boundary).last ?? ""
        let right = suffix.components(separatedBy: Self.boundary).first ?? ""
        let clause = left + " " + right
        func nearby(_ words: NSRegularExpression) -> Bool {
            words.firstMatch(in: clause, range: NSRange(location: 0, length: clause.utf16.count)) != nil
        }
        switch self {
        case .familyFragment:
            guard let next = right.first else { return false }
            return Self.compoundEndings.contains("家" + String(next)) && !nearby(Self.medicalWords)
        case .military:
            guard !nearby(Self.medicalWords), !right.hasPrefix("性") else { return false }
            if right.hasPrefix("战") && !Self.campaigns.contains(where: right.hasPrefix) { return false }
            if target.count >= 3 && Self.compoundEndings.contains(where: target.hasSuffix) { return true }
            // "Fight" and other metaphors alone give no evidence of an army.
            guard nearby(Self.militaryWords) else { return false }
            if Self.commands.contains(where: left.hasSuffix) { return true }
            let action = right.hasPrefix("的") ? String(right.dropFirst()) : right
            if (right.isEmpty || action.hasPrefix("作战")) && nearby(Self.literalTopics) { return false }
            if Self.campaigns.contains(where: action.hasPrefix) { return true }
            if ["和", "与", "及", "跟", "是", "曾是", "属于", "隶属"].contains(where: right.hasPrefix),
                ["家军", "军团", "精锐", "部队", "主力"].contains(where: right.contains)
            {
                return true
            }
            return
                (right.isEmpty && ["北宋", "南宋", "宋朝", "宋代"].contains { left.hasSuffix($0) || left.hasSuffix($0 + "的") })
                || ["军与", "军和", "军及", "将领", "兵马"].contains(where: left.hasSuffix)
        case .medical: return nearby(Self.medicalWords) && !nearby(Self.militaryWords)
        case .sameReading: return left.contains(target) || right.contains(target)
        }
    }
}

// Fixed labels only. No text, selection, application or error descriptions from a client.
enum LearningIssue: String, Sendable {
    case unavailable = "输入框未确认，无法自动学习。可用「手动学习」。"
    case unverified = "未能核实刚输入的原文。可用「手动学习」。"
    case unsupported = "输入框未提供选区、字数或局部文字。可用「手动学习」。"
    case focus = "焦点已变或输入框不可用，已停止学习。"
    case privacy = "此处受保护，已停止学习。"
    case terminal = "终端不自动学习。可用「手动学习」。"
    case length = "本次文字太短或太长，无法自动学习。"
    case outside = "光标或改动超出本次输入范围，已停止学习。"
    case copied = "剪贴板已变化，已停止学习。"
    case expired = "已超过 24 秒，未确认的订正没有计入。"
    case unsuitable = "未找到可确认的短词订正。可用「手动学习」。"
    case rule = "请填两个不同的短词。中文 2–8 字，英文 2–24 个字符。"
    case homophone = "只改了一个同音字，为避免误改没有学习。"
    case dictionary = "我的词库已有相关规则，请先检查词库。"
    case conflict = "与其他订正冲突，请先检查已学条目。"
    case duplicate = "这条纠错已经学会。"
    case full = "已学满 250 条，请先删除不用的条目。"
    case storage = "学习表未能保存，原文件已保留。请稍后重试。"
    case unreadable = "无法读取我的词库，未保存订正。"
}

struct LearningProgress: Sendable, Equatable {
    var issue: LearningIssue?
    var first = 0
    var second = 0
    var promoted = 0
    var hud: String {
        if promoted > 0 { return "已学会 \(promoted) 条纠错" }
        if first > 0 && second > 0 { return "学习进度已更新" }
        if second > 0 { return "学习进度 2/3" }
        return first > 0 ? "学习进度 1/3" : ""
    }
    var message: String {
        var parts = [String]()
        if promoted > 0 { parts.append("已学会 \(promoted) 条纠错") }
        if first > 0 { parts.append("\(first) 条 1/3") }
        if second > 0 { parts.append("\(second) 条 2/3") }
        return parts.joined(separator: " · ")
    }
}

struct LearningData: Codable, Sendable {
    struct Pending: Codable, Sendable {
        let pairDigest: String
        var count: Int
        var updated: Date
    }
    var pending: [String: Pending] = [:]
    var active: [TermEdit] = []
    mutating func validateRules() throws {
        guard active.count <= 250, active.allSatisfy(\.valid), pending.count <= 500,
            pending.values.allSatisfy({ (1...2).contains($0.count) })
        else { throw CocoaError(.fileReadCorruptFile) }
        active.removeAll { !$0.canPromote }
    }

    var progress: LearningProgress {
        var result = LearningProgress()
        let now = Date()
        for entry in pending.values where now.timeIntervalSince(entry.updated) < 30 * 86400 {
            if entry.count == 1 { result.first += 1 } else { result.second += 1 }
        }
        return result
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func rejection(of pair: TermEdit) -> LearningIssue? {
        guard pair.valid else { return .rule }
        guard pair.canPromote else { return .homophone }
        if active.contains(pair) { return .duplicate }
        guard
            !active.contains(where: {
                $0.key == pair.key || $0.target.lowercased() == pair.key || $0.key == pair.target.lowercased()
            })
        else { return .conflict }
        return active.count < 250 ? nil : .full
    }

    // User confirmation is one explicit decision, not three synthetic observations.
    mutating func accept(_ pair: TermEdit) {
        pending[Self.digest(pair.key)] = nil
        active.append(pair)
    }

    mutating func record(_ pair: TermEdit, at date: Date) -> Int? {
        guard rejection(of: pair) == nil else { return nil }
        pending = pending.filter { date.timeIntervalSince($0.value.updated) < 30 * 86400 }
        let id = Self.digest(pair.key)
        let value = Self.digest(pair.key + "\n" + pair.target)
        var p = pending[id] ?? Pending(pairDigest: value, count: 0, updated: date)
        if p.pairDigest != value { p = Pending(pairDigest: value, count: 0, updated: date) }
        p.count += 1
        p.updated = date
        if p.count >= 3 {
            accept(pair)
            return 3
        }
        pending[id] = p
        if pending.count > 500, let oldest = pending.min(by: { $0.value.updated < $1.value.updated })?.key {
            pending[oldest] = nil
        }
        return p.count
    }
    mutating func remove(_ pair: TermEdit) {
        active.removeAll { $0 == pair }
        pending[Self.digest(pair.key)] = nil
    }
}

// Only promotion counts (digests) and accepted short word pairs persist.
// No field contents, audio, bundle identifiers, surrounding text or URLs are stored.
final class PersonalLexicon: Sendable {
    static let shared = PersonalLexicon()
    private let folder: URL?
    private let state = Mutex(LearningData())
    private let serial = NSLock()
    // Snapshot v1 lazily on the first successful change. An older app must never
    // promote or apply a conditional pair using its unconditional replacement logic.
    private let name = "personal-corrections-v2.json"
    private let last = Mutex<UUID?>(nil)
    enum Event: Equatable { case counted, promoted, ignored, failed }
    var active: [TermEdit] { state.withLock { $0.active } }
    var progress: LearningProgress {
        let snapshot = state.withLock { $0 }
        return snapshot.progress
    }

    init(folder: URL? = nil) { self.folder = folder }

    private func directory() -> Int32 {
        guard let folder else { return (try? CommunityDirectory.openDirectory()) ?? -1 }
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return -1 }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == getuid(), st.st_mode & 0o022 == 0 else {
            close(fd)
            return -1
        }
        return fd
    }
    private func read(_ dir: Int32) throws -> LearningData {
        let flags = O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK
        var fd = openat(dir, name, flags)
        if fd < 0 && errno == ENOENT {
            fd = openat(dir, "personal-corrections-v1.json", flags)
            if fd < 0 && errno == ENOENT { return LearningData() }
        }
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
            st.st_nlink == 1, st.st_size > 0, st.st_size < 512_000
        else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        var data = try JSONDecoder().decode(LearningData.self, from: bytes)
        try data.validateRules()
        return data
    }
    @discardableResult func reload() -> Bool {
        serial.lock()
        defer { serial.unlock() }
        let dir = directory()
        guard dir >= 0 else { return false }
        defer { close(dir) }
        guard let data = try? read(dir) else { return false }
        state.withLock { $0 = data }
        return true
    }
    private func update(_ change: (inout LearningData) -> Event) -> Event {
        serial.lock()
        defer { serial.unlock() }
        let dir = directory()
        guard dir >= 0 else { return .failed }
        defer { close(dir) }
        guard flock(dir, LOCK_EX | LOCK_NB) == 0 else { return .failed }
        defer { flock(dir, LOCK_UN) }
        guard var data = try? read(dir) else { return .failed }
        let event = change(&data)
        guard event != .ignored else { return event }
        let temp = ".qv-\(UUID().uuidString)"
        let fd = openat(dir, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return .failed }
        defer { close(fd) }
        do {
            let body = try JSONEncoder().encode(data)
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(contentsOf: body)
            guard fsync(fd) == 0, !Task.isCancelled, renameat(dir, temp, dir, name) == 0 else {
                throw CocoaError(.fileWriteUnknown)
            }
            state.withLock { $0 = data }
            return event
        } catch {
            unlinkat(dir, temp, 0)
            return .failed
        }
    }
    func confirm(_ pair: TermEdit, checking check: () -> LearningIssue?) -> LearningIssue? {
        var rejected: LearningIssue?
        let result = update { data in
            rejected = data.rejection(of: pair) ?? check()
            guard rejected == nil else { return .ignored }
            data.accept(pair)
            return .promoted
        }
        return result == .failed ? .storage : rejected
    }

    func record(_ pair: TermEdit, session: UUID) -> Event {
        guard pair.canPromote,
            last.withLock({
                if $0 == session { return false }
                $0 = session
                return true
            })
        else { return .ignored }
        return recordBatch([pair]).event
    }

    // The monitor has already deduplicated original positions, not strings.
    // Commit the whole stable snapshot with one lock, fsync and rename.
    func recordBatch(_ pairs: [TermEdit]) -> (event: Event, progress: LearningProgress) {
        let bySource = Dictionary(grouping: pairs, by: \.key)
        let ambiguous = Set(
            bySource.compactMap { key, values in
                Set(values.map(\.target)).count > 1 ? key : nil
            })
        var progress = LearningProgress()
        let event = update { data in
            var counts = [String: Int]()
            let date = Date()
            for pair in pairs where !ambiguous.contains(pair.key) {
                if let count = data.record(pair, at: date) { counts[pair.key] = count }
            }
            guard !counts.isEmpty else {
                progress.issue = ambiguous.isEmpty ? pairs.first.flatMap { data.rejection(of: $0) } : .conflict
                return .ignored
            }
            for count in counts.values {
                switch count {
                case 1: progress.first += 1
                case 2: progress.second += 1
                default: progress.promoted += 1
                }
            }
            return progress.promoted > 0 ? .promoted : .counted
        }
        return (event, event == .failed ? LearningProgress() : progress)
    }
    func remove(_ pair: TermEdit) -> Bool {
        update {
            $0.remove(pair)
            return .counted
        } != .failed
    }
}
