import Foundation

extension Check {
    @MainActor
    static func recovery(_ monitor: CorrectionMonitor, _ key: String) async {
        let a = TermEdit(source: "叶家军", target: "岳家军")
        let b = TermEdit(source: "益菌", target: "义军")
        let db = PersonalLexicon.shared
        let before = "🧪"
        let base = before.utf16.count
        var events = [PersonalLexicon.Event]()
        var issues = [LearningIssue]()
        monitor.enabled = true
        monitor.onChange = { events.append($0) }
        monitor.onIssue = { issues.append($0) }
        func set(_ text: String, _ cursor: Int, _ length: Int = 0) {
            fixture.withLock {
                $0.value = before + text
                $0.location = base + cursor
                $0.length = length
            }
        }
        func begin(_ text: String, preselected: String = "") async {
            fixture.withLock {
                $0 = Input(value: before + preselected, location: base, length: preselected.utf16.count)
            }
            monitor.arm(pid: 999999)
            let ok = await monitor.stillFocused()
            precondition(ok)
            if !preselected.isEmpty {
                monitor.pasted(text, restore: false)
                await nap(240)
                return
            }
            set(text, text.utf16.count)
            if key == "transient" { fixture.withLock { $0.skipRange = 1 } }
            if key == "unsupported" { fixture.withLock { $0.skipRange = 32 } }
            monitor.pasted(text, restore: false)
        }
        let raw = "北宋的益菌"
        let done = "北宋的义军"
        let n = raw.utf16.count
        let noRead: Set<String> = ["sameSelection", "unknown", "sensitive"]
        let negative: Set<String> = [
            "lost", "barrier", "newCopy", "reverted", "unsupported", "undo", "append", "foreign", "outside",
        ]
        switch key {
        case "sameSelection", "latePaste":
            await begin(raw, preselected: key == "sameSelection" ? raw : "请保留原字")
            if key == "latePaste" {
                set(raw, n)
                await nap(260)
                set(done, n)
            } else {
                await nap(950)
            }
        case "unknown":
            monitor.unavailable(.unavailable)
        case "sensitive":
            await begin("访问密码")
        case "fastSix":
            var text = "叶家军，叶家军，叶家军。益菌，益菌，益菌"
            await begin(text)
            for (offset, length, word) in [
                (0, 3, a.target), (4, 3, a.target), (8, 3, a.target), (12, 2, b.target), (15, 2, b.target),
                (18, 2, b.target),
            ] {
                set(text, offset, length)
                await nap(212)
                text = (text as NSString).replacingCharacters(in: NSRange(location: offset, length: length), with: word)
                set(text, offset + length)
                await nap(206)
            }
        case "inside":
            await begin("Clade。")
            set("Clade。", 0, 5)
            await nap(340)
            set("Claude。", 6)
        case "marked":
            await begin(raw)
            set(raw, 3, 2)
            await nap(320)
            let reads = fixture.withLock {
                $0.marked = true
                return $0.reads
            }
            set("北宋的yi", n)
            await nap(1880)
            precondition(events.isEmpty && fixture.withLock { $0.reads == reads })
            set(done, n)
            fixture.withLock { $0.marked = false }
        case "ime":
            await begin(raw)
            set(raw, 3, 2)
            await nap(305)
            for value in ["y", "yi", "yij", "yijun"] {
                let marked = "北宋的" + value
                set(marked, marked.utf16.count)
                await nap(240)
            }
            set(done, n)
        default:
            await begin(raw)
            await nap(348)
            if key == "transient" {
                fixture.withLock { $0.skipCount = 1 }
                await nap(240)
            }
            if key == "foreign" {
                set("账户密码呀", n)
            } else if key == "append" {
                set(raw + "附加", n + 2)
            } else if key == "outside" {
                fixture.withLock { $0.location = 0 }
            } else {
                if ["race", "lost", "newCopy", "moved", "reverted"].contains(key) {
                    fixture.withLock { $0.atCommit = key }
                }
                set(done, n)
                if key == "undo" {
                    await nap(490)
                    set(raw, n)
                }
                if key == "barrier" {
                    await nap(510)
                    monitor.barrier = { .privacy }
                }
                if key == "moved" || key == "reverted" {
                    for _ in 0..<70 {
                        if fixture.withLock({ $0.interrupted }) { break }
                        await nap(35)
                    }
                    await nap(465)
                    precondition(events.isEmpty && db.progress.message.isEmpty, "no commit while selecting")
                    set(key == "moved" ? done : raw, n)
                }
            }
        }
        if !noRead.contains(key) { await nap(key == "cursor" ? 2050 : 2230) }
        if key == "cursor" {
            set(done, 3)
            await nap(1690)
        }
        monitor.stop()
        guard db.reload() else { preconditionFailure("bad fixture") }
        let input = fixture.withLock { $0 }
        var ok = true
        if noRead.contains(key) || negative.contains(key) {
            ok = events.isEmpty && db.active.isEmpty && db.progress.message.isEmpty
            if noRead.contains(key) { ok = ok && input.reads == 0 }
            if key != "undo" && key != "reverted" { ok = ok && !issues.isEmpty }
            if key == "unsupported" { ok = ok && issues == [.unsupported] && input.reads <= 16 }
            if key == "append" || key == "sameSelection" { ok = ok && input.highMark <= n }
        } else if key == "fastSix" {
            ok = Set(db.active) == Set([a, b]) && db.progress.message.isEmpty && issues.isEmpty
        } else {
            ok = events == [.counted] && db.progress.first == 1 && db.active.isEmpty && issues.isEmpty
            if key == "ime" { ok = ok && input.highMark <= n }
        }
        if ["race", "lost", "newCopy", "moved", "reverted"].contains(key) { ok = ok && input.interrupted }
        print(
            ok ? "PASS" : "FAIL", "recovery", key, "events", events.count, "issues", issues.count, "slices", input.reads
        )
        if !ok { exit(2) }
    }
}
