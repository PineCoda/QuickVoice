import CryptoKit
import Darwin
import Foundation
import Synchronization

struct TermEdit: Codable, Hashable, Sendable {
    let source: String
    let target: String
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
    var valid: Bool { source != target && Self.term(source) && Self.term(target) }

    // A single Han substitution is contextual. Never turn it into a global rule,
    // including old entries whose source was expanded with neighbouring characters.
    var canPromote: Bool {
        guard valid else { return false }
        guard source.count == target.count else { return true }
        let changed = zip(source, target).filter { $0 != $1 }
        guard changed.count == 1, let (a, b) = changed.first, Self.han(a), Self.han(b) else { return true }
        func reading(_ ch: Character) -> String? {
            String(ch).applyingTransform(.mandarinToLatin, reverse: false)?
                .folding(options: .diacriticInsensitive, locale: Locale(identifier: "zh_CN"))
        }
        guard let lhs = reading(a), let rhs = reading(b) else { return false }
        return lhs != rhs
    }

    static func between(_ original: String, _ changed: String, selectedWhole: Bool) -> TermEdit? {
        guard original != changed, !sensitive(original), !sensitive(changed),
            original.utf16.count <= 512, changed.utf16.count <= 536
        else { return nil }
        let a = Array(original)
        let b = Array(changed)
        var left = 0
        var right = 0
        while left < min(a.count, b.count) && a[left] == b[left] { left += 1 }
        while right < min(a.count, b.count) - left && a[a.count - 1 - right] == b[b.count - 1 - right] { right += 1 }
        // Reject appending, removing a suffix and simple inserted/deleted phrases.
        guard left < a.count, left < b.count else { return nil }
        let oldPart = Array(a[left..<(a.count - right)])
        let newPart = Array(b[left..<(b.count - right)])
        if oldPart.isEmpty || newPart.isEmpty {
            guard left > 0, right > 0, latin(a[left - 1]), latin(a[a.count - right]),
                (oldPart + newPart).allSatisfy(latin)
            else { return nil }
        }
        if left == 0 && right == 0 && !selectedWhole { return nil }
        if (oldPart + newPart).contains(where: latin) {
            while left > 0 && latin(a[left - 1]) { left -= 1 }
            while right > 0 && latin(a[a.count - right]) { right -= 1 }
        } else if min(oldPart.count, newPart.count) == 1 {
            if left > 0 && han(a[left - 1]) { left -= 1 }
            if right > 0 && han(a[a.count - right]) { right -= 1 }
        }
        let pair = TermEdit(source: String(a[left..<(a.count - right)]), target: String(b[left..<(b.count - right)]))
        guard pair.canPromote else { return nil }
        // A common interior phrase generally means two disjoint edits.
        if oldPart.count >= 4 && newPart.count >= 4 && oldPart.contains(where: han) {
            for i in 1..<(oldPart.count - 2) {
                if String(newPart).contains(String(oldPart[i...i + 1])) { return nil }
            }
        }
        return pair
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
    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    mutating func record(_ pair: TermEdit, at date: Date) -> Bool {
        guard pair.canPromote, active.count < 250,
            !active.contains(where: {
                $0.key == pair.key || $0.target.lowercased() == pair.key || $0.key == pair.target.lowercased()
            })
        else { return false }
        pending = pending.filter { date.timeIntervalSince($0.value.updated) < 30 * 86400 }
        let id = Self.digest(pair.key)
        let value = Self.digest(pair.key + "\n" + pair.target)
        var p = pending[id] ?? Pending(pairDigest: value, count: 0, updated: date)
        if p.pairDigest != value { p = Pending(pairDigest: value, count: 0, updated: date) }
        p.count += 1
        p.updated = date
        if p.count >= 3 {
            active.append(pair)
            pending[id] = nil
            return true
        }
        pending[id] = p
        if pending.count > 500, let oldest = pending.min(by: { $0.value.updated < $1.value.updated })?.key {
            pending[oldest] = nil
        }
        return false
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
    private let name = "personal-corrections-v1.json"
    private let last = Mutex<UUID?>(nil)
    enum Event: Equatable { case counted, promoted, ignored, failed }
    var active: [TermEdit] { state.withLock { $0.active } }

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
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return LearningData() }
        guard fd >= 0 else { throw CocoaError(.fileReadUnknown) }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == getuid(),
            st.st_nlink == 1, st.st_size > 0, st.st_size < 512_000
        else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd() ?? Data()
        var data = try JSONDecoder().decode(LearningData.self, from: bytes)
        guard data.active.count <= 250, data.active.allSatisfy(\.valid), data.pending.count <= 500,
            data.pending.values.allSatisfy({ (1...2).contains($0.count) })
        else { throw CocoaError(.fileReadCorruptFile) }
        data.active.removeAll { !$0.canPromote }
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
            guard fsync(fd) == 0, renameat(dir, temp, dir, name) == 0 else { throw CocoaError(.fileWriteUnknown) }
            state.withLock { $0 = data }
            return event
        } catch {
            unlinkat(dir, temp, 0)
            return .failed
        }
    }
    func record(_ pair: TermEdit, session: UUID) -> Event {
        guard pair.canPromote,
            last.withLock({
                if $0 == session { return false }
                $0 = session
                return true
            })
        else { return .ignored }
        return update { $0.record(pair, at: Date()) ? .promoted : .counted }
    }
    func remove(_ pair: TermEdit) -> Bool {
        update {
            $0.remove(pair)
            return .counted
        } != .failed
    }
}
