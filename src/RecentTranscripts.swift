import Foundation

/// A short-lived record of the current turn and its immediate predecessor.
/// Only the current turn may initiate a paste. Menu actions capture IDs, never text.
@MainActor
final class RecentTranscripts {
    struct Option {
        let id: Int
        let kind: Kind
        let label: String
    }
    enum Kind: String {
        case original
        case unsent
    }
    private struct Entry {
        let id: Int
        var raw: String?
        var unsent: String?
        var sent = false
        var finished = false
        var manual = false
        var deadline: ContinuousClock.Instant?
        var expiry: Task<Void, Never>?
    }

    private var entries: [Entry] = []
    private let now: () -> ContinuousClock.Instant
    private let lifetime: Duration
    private var currentID: Int?
    var didExpire: (() -> Void)?

    init(lifetime: Duration = .seconds(60), now: @escaping () -> ContinuousClock.Instant = { .now }) {
        self.lifetime = lifetime
        self.now = now
    }

    func begin(_ id: Int) {
        reap()
        precondition(entries.allSatisfy { $0.id != id })
        let old = entries.last(where: { $0.raw != nil || ($0.sent && !$0.finished) })
        for entry in entries where entry.id != old?.id { entry.expiry?.cancel() }
        entries = old.map { [$0] } ?? []
        entries.append(Entry(id: id))
        currentID = id
    }

    private func reap() {
        let value = now()
        entries.removeAll { entry in
            guard let until = entry.deadline, value >= until else { return false }
            entry.expiry?.cancel()
            return true
        }
    }

    private func index(_ id: Int) -> Int? {
        reap()
        return entries.firstIndex { $0.id == id }
    }

    /// Once a request has actually begun, a later turn may only let it finish for recovery.
    func startRequest(_ id: Int) -> Bool {
        guard currentID == id, let i = index(id), !entries[i].finished, !entries[i].sent else { return false }
        entries[i].sent = true
        return true
    }

    func needsResult(_ id: Int) -> Bool {
        guard let i = index(id) else { return false }
        return entries[i].sent && !entries[i].finished && entries[i].raw == nil
    }

    /// Keep the first final recognition, never a partial or a later rewrite.
    /// Return true only when the current session can still do extra processing.
    @discardableResult
    func capture(_ raw: String, for id: Int) -> Bool {
        guard let i = index(id), !entries[i].finished, !entries[i].manual else { return false }
        if entries[i].raw == nil {
            guard !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let expiry = now().advanced(by: lifetime)
            entries[i].raw = raw
            entries[i].deadline = expiry
            entries[i].expiry = Task { [weak self] in
                do { try await Task.sleep(until: expiry, clock: .continuous) } catch { return }
                guard let self else { return }
                self.reap()
                self.didExpire?()
            }
        }
        if currentID != id {
            entries[i].finished = true
            return false
        }
        return true
    }

    /// Synchronously consume paste eligibility immediately before the side effect.
    func finish(_ id: Int) -> Bool {
        guard let i = index(id), !entries[i].finished else { return false }
        entries[i].finished = true
        return currentID == id && !entries[i].manual
    }

    func keepUnsent(_ text: String, for id: Int) {
        guard let i = index(id), entries[i].raw != nil, !entries[i].manual else { return }
        entries[i].unsent = text
    }

    var unsent: String? {
        reap()
        return entries.reversed().compactMap(\.unsent).first
    }

    var options: [Option] {
        reap()
        var options: [Option] = []
        for entry in entries.reversed() where entry.raw != nil {
            let name = entry.id == currentID ? "最近一句" : "上一句"
            if entry.unsent != nil {
                options.append(Option(id: entry.id, kind: .unsent, label: "复制未粘贴的转写 · \(name)"))
            }
            if entry.raw != entry.unsent {
                options.append(Option(id: entry.id, kind: .original, label: "复制\(name)原文"))
            }
        }
        return options
    }

    /// A deliberate copy suppresses any still-pending auto-paste for this turn only.
    @discardableResult
    func copy(_ id: Int, kind: Kind, using writer: (String) -> Bool) -> Bool {
        guard let i = index(id), let text = kind == .original ? entries[i].raw : entries[i].unsent else { return false }
        guard writer(text) else { return false }
        if let j = index(id) {
            entries[j].manual = true
            entries[j].finished = true
            if kind == .unsent { entries[j].unsent = nil }
        }
        return true
    }

    func removePrevious() {
        let id = currentID
        entries.removeAll { entry in
            if entry.id == id { return false }
            entry.expiry?.cancel()
            return true
        }
    }

    func clear() {
        for entry in entries { entry.expiry?.cancel() }
        entries.removeAll()
        currentID = nil
    }
}
