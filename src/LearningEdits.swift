import Foundation

// Ranges are UTF-16 offsets inside the verified insertion, never document offsets.
struct LearningEdit: Equatable, Sendable {
    let original: Range<Int>
    let revised: Range<Int>
    let pair: TermEdit
    var selected = false

    static func extract(_ source: String, _ result: String, selected: [Range<Int>] = []) -> [Self] {
        guard source != result, source.utf16.count <= 512, result.utf16.count <= 536,
            !TermEdit.sensitive(source), !TermEdit.sensitive(result),
            !source.hasPrefix(result), !result.hasPrefix(source)
        else { return [] }
        let a = Array(source)
        let b = Array(result)
        let old = offsets(a)
        let new = offsets(b)
        var edits = [Self]()
        let changes = differences(a, b).flatMap { split($0, source: a, target: b, offsets: old, selected: selected) }
        for (i, change) in changes.enumerated() {
            var (x, y) = change
            let before = i > 0 ? changes[i - 1].0.upperBound : 0
            let after = i + 1 < changes.count ? changes[i + 1].0.lowerBound : a.count
            let lhs = x.lowerBound - before
            let rhs = after - x.upperBound
            let latin = TermEdit.latin
            let han = TermEdit.han
            // Only a missing/extra letter inside a word is a safe one-sided change.
            if x.isEmpty || y.isEmpty {
                guard lhs > 0, rhs > 0, latin(a[x.lowerBound - 1]), latin(a[x.upperBound]),
                    a[x].allSatisfy(latin), b[y].allSatisfy(latin)
                else { continue }
            }
            var left = 0
            var right = 0
            if a[x].contains(where: latin) || b[y].contains(where: latin) {
                while left < lhs && latin(a[x.lowerBound - left - 1]) { left += 1 }
                while right < rhs && latin(a[x.upperBound + right]) { right += 1 }
            } else if min(x.count, y.count) == 1 {
                // Preserve a bounded repeated word or compound before considering
                // a partial selection. Never infer a phrase across the next edit.
                let from = old[x.lowerBound]
                let to = old[x.upperBound]
                if x.count == 1, y.count == 1, let word = repeatedWord(in: a, at: x.lowerBound),
                    word.lowerBound >= before, word.upperBound <= after
                {
                    left = x.lowerBound - word.lowerBound
                    right = word.upperBound - x.upperBound
                } else if x.count == 1, y.count == 1, rhs >= 2,
                    CorrectionContext.compoundEndings.contains(String(a[x.upperBound..<(x.upperBound + 2)]))
                {
                    right = 2
                } else if let selection = selected.last(where: {
                    $0.lowerBound <= from && to <= $0.upperBound && (2...3).contains($0.count)
                }), let lo = old.firstIndex(of: selection.lowerBound),
                    let hi = old.firstIndex(of: selection.upperBound),
                    lo >= before, hi <= after, a[lo..<hi].allSatisfy(han)
                {
                    left = x.lowerBound - lo
                    right = hi - x.upperBound
                } else {
                    while left < min(lhs, 3) && han(a[x.lowerBound - left - 1]) { left += 1 }
                    while right < min(rhs, 3) && han(a[x.upperBound + right]) { right += 1 }
                    if left + x.count + right > 3 {
                        left = min(left, 1)
                        right = min(right, 1)
                    }
                }
            }
            x = (x.lowerBound - left)..<(x.upperBound + right)
            y = (y.lowerBound - left)..<(y.upperBound + right)
            let original = old[x.lowerBound]..<old[x.upperBound]
            let revised = new[y.lowerBound]..<new[y.upperBound]
            guard x.count >= 2, y.count >= 2, original.count <= 24, revised.count <= 24,
                change.0.count < a.count || change.1.count < b.count || selected.contains(original)
            else { continue }
            let pair = TermEdit(source: String(a[x]), target: String(b[y]))
            guard pair.canPromote else { continue }
            if let previous = edits.last, previous.original.overlaps(original) {
                if previous.original != original { edits.removeLast() }
                continue
            }
            let witnessed = selected.contains {
                $0.lowerBound >= original.lowerBound && $0.upperBound <= original.upperBound
            }
            edits.append(Self(original: original, revised: revised, pair: pair, selected: witnessed))
        }
        return edits
    }

    // Use the *original* run so the first and last edits have the same boundary,
    // including when only one character per occurrence has changed so far.
    private static func repeatedWord(in text: [Character], at index: Int) -> Range<Int>? {
        var start = index
        var end = index + 1
        while start > 0 && TermEdit.han(text[start - 1]) { start -= 1 }
        while end < text.count && TermEdit.han(text[end]) { end += 1 }
        let length = end - start
        guard length >= 4 else { return nil }
        for size in 2...min(8, length / 2) where length % size == 0 {
            if (size..<length).allSatisfy({ text[start + $0] == text[start + $0 % size] }) {
                let lower = index - (index - start) % size
                return lower..<(lower + size)
            }
        }
        return nil
    }

    // Two neighbouring substitutions can look like a single wholesale rewrite.
    // Split only at verified selection boundaries, or when both sides repeat exactly.
    private static func split(
        _ change: (Range<Int>, Range<Int>), source: [Character], target: [Character],
        offsets: [Int], selected: [Range<Int>]
    ) -> [(Range<Int>, Range<Int>)] {
        let (x, y) = change
        guard x.count >= 4, x.count == y.count, source[x].allSatisfy(TermEdit.han),
            target[y].allSatisfy(TermEdit.han)
        else { return [change] }
        func partition(_ starts: [Int]) -> [(Range<Int>, Range<Int>)] {
            zip(starts, starts.dropFirst()).map { i, j in
                ((x.lowerBound + i)..<(x.lowerBound + j), (y.lowerBound + i)..<(y.lowerBound + j))
            }
        }
        for size in 2...min(8, x.count / 2) where x.count % size == 0 {
            if (size..<x.count).allSatisfy({ i in
                source[x.lowerBound + i] == source[x.lowerBound + i % size]
                    && target[y.lowerBound + i] == target[y.lowerBound + i % size]
            }) {
                return partition(Array(stride(from: 0, through: x.count, by: size)))
            }
        }
        var boundaries = [0]
        for i in 2...(x.count - 2) where i - boundaries.last! >= 2 {
            let at = offsets[x.lowerBound + i]
            if selected.contains(where: { $0.count >= 2 && ($0.lowerBound == at || $0.upperBound == at) }) {
                boundaries.append(i)
            }
        }
        if boundaries.count > 1 { return partition(boundaries + [x.count]) }
        return [change]
    }

    private static func offsets(_ characters: [Character]) -> [Int] {
        var result = [0]
        for c in characters { result.append(result.last! + c.utf16.count) }
        return result
    }

    // Positional matches preserve identical repeated words. For unequal lengths align
    // the unchanged characters once, then group adjacent removals/insertions.
    private static func differences(_ a: [Character], _ b: [Character]) -> [(Range<Int>, Range<Int>)] {
        var removed = IndexSet()
        var inserted = IndexSet()
        // A longer word and a shorter word can cancel each other out. A shifted
        // separator or script boundary still needs alignment in that case.
        if a.count == b.count
            && a.indices.allSatisfy({ i in
                a[i] == b[i] || (TermEdit.latin(a[i]) && TermEdit.latin(b[i]))
                    || (TermEdit.han(a[i]) && TermEdit.han(b[i]))
            })
        {
            for i in a.indices where a[i] != b[i] { removed.insert(i) }
            inserted = removed
        } else {
            for change in b.difference(from: a) {
                switch change {
                case .remove(let i, _, _): removed.insert(i)
                case .insert(let i, _, _): inserted.insert(i)
                }
            }
        }
        var changes = [(Range<Int>, Range<Int>)]()
        var i = 0
        var j = 0
        while i < a.count || j < b.count {
            if !removed.contains(i) && !inserted.contains(j) {
                i += 1
                j += 1
                continue
            }
            let start = i
            let target = j
            while removed.contains(i) { i += 1 }
            while inserted.contains(j) { j += 1 }
            // A word can have several internal differences (e.g. case changes).
            // Rejoin them before expanding to the full Latin word.
            if let (previous, revised) = changes.last,
                a[previous.lowerBound..<i].allSatisfy(TermEdit.latin),
                b[revised.lowerBound..<j].allSatisfy(TermEdit.latin)
            {
                changes[changes.count - 1] = (previous.lowerBound..<i, revised.lowerBound..<j)
            } else {
                changes.append((start..<i, target..<j))
            }
        }
        return changes
    }
}

// A timer belongs to a position in the original utterance. Earlier length edits can
// move the caret in the new text without creating another vote for that position.
struct LearningWindow {
    private struct Candidate {
        let pair: TermEdit
        let since: Duration
    }
    private var candidates = [Range<Int>: Candidate]()
    private var counted = IndexSet()
    private var edits = [LearningEdit]()
    var hasPending: Bool { !candidates.isEmpty }

    mutating func observe(_ current: [LearningEdit], cursor: Int, at now: Duration) {
        let prior = Dictionary(edits.map { ($0.original, $0.pair) }, uniquingKeysWith: { first, _ in first })
        let fresh = current.filter { prior[$0.original] != $0.pair }
        let witnessed = Set(
            fresh.compactMap { edit in
                edit.selected || (edit.revised.lowerBound <= cursor && cursor <= edit.revised.upperBound)
                    ? edit.pair : nil
            })
        let conflicts = Dictionary(grouping: current, by: { $0.pair.key }).filter { _, items in
            Set(items.map { $0.pair.target }).count > 1
        }
        var next = [Range<Int>: Candidate]()
        for edit in current where !counted.intersects(integersIn: edit.original) {
            guard conflicts[edit.pair.key] == nil else { continue }
            if let old = candidates[edit.original], old.pair == edit.pair {
                next[edit.original] = old
            } else if prior[edit.original] != edit.pair && witnessed.contains(edit.pair) {
                next[edit.original] = Candidate(pair: edit.pair, since: now)
            }
        }
        candidates = next
        edits = current
    }

    mutating func ready(at now: Duration) -> [TermEdit] {
        var result = [TermEdit]()
        for edit in edits {
            guard let candidate = candidates[edit.original], now - candidate.since >= .milliseconds(1200),
                !counted.intersects(integersIn: edit.original)
            else { continue }
            counted.insert(integersIn: edit.original)
            candidates[edit.original] = nil
            result.append(edit.pair)
        }
        return result
    }
}
