import Foundation

extension Check {
    @MainActor
    static func verifySequence(_ monitor: CorrectionMonitor) async throws {
        let prefix = "🧪"
        let base = prefix.utf16.count
        let names = TermEdit(source: "叶家军", target: "岳家军")
        let group = TermEdit(source: "益菌", target: "义军")
        let db = PersonalLexicon.shared
        var updates = [String]()
        monitor.onChange = { event in
            precondition(event == .counted || event == .promoted)
            updates.append(monitor.progress.hud)
        }
        defer {
            monitor.stop()
            monitor.onChange = nil
        }
        monitor.enabled = true
        func set(_ text: String, _ cursor: Int, selection: Int = 0) {
            fixture.withLock {
                $0.value = prefix + text
                $0.location = base + cursor
                $0.length = selection
            }
        }
        func begin(_ raw: String, direct: Bool) async {
            monitor.stop()
            fixture.withLock { $0 = Input(value: prefix, location: base) }
            monitor.arm(pid: 999999)
            let ready = await monitor.stillFocused()
            precondition(ready)
            if direct {
                precondition(monitor.direct?.write(raw) == true)
            } else {
                set(raw, raw.utf16.count)
            }
            monitor.pasted(raw, restore: false)
            monitor.pasted(raw, restore: false)  // duplicate delivery callback
            await nap(260)
        }
        var text = "叶家军，叶家军，叶家军。"
        let encoded = text
        await begin(text, direct: true)
        for i in [8, 0, 4] {
            set(text, i, selection: 1)
            await nap(260)
            text = (text as NSString).replacingCharacters(in: NSRange(location: i, length: 1), with: "岳")
            set(text, i + 1)
            await nap(1750)
            if i == 8 {
                precondition(updates == ["学习进度 1/3"])
                set(encoded, 9)
                await nap(320)
                set(text, 9)
                await nap(1650)
                precondition(updates.count == 1)
            }
        }
        precondition(updates == ["学习进度 1/3", "学习进度 2/3", "已学会 1 条纠错"])
        precondition(db.reload() && db.active == [names])
        monitor.stop()
        print("PASS direct, out-of-order edits in one utterance, undo/redo after settlement, 1/3 -> 2/3 -> promoted")
        updates.removeAll()
        text = "益菌益菌益菌。"
        await begin(text, direct: false)
        for i in [0, 2, 4] {
            set(text, i, selection: 2)
            await nap(225)
            text = (text as NSString).replacingCharacters(in: NSRange(location: i, length: 2), with: "义军")
            set(text, i + 2)
            await nap(220)
        }
        await nap(1690)
        monitor.stop()
        precondition(db.reload() && Set(db.active) == Set([names, group]) && db.progress.message.isEmpty)
        let next = VocabStore.load()
        precondition(next.applyDirectReplacements("北宋的益菌出征。益菌感染。") == "北宋的义军出征。益菌感染。")
        precondition(!next.localHints(learned: db.active).contains("义军"))
        precondition(db.remove(names) && db.remove(group))
        print("PASS rapid adjacent corrections, verified paste, reload, contextual next sentence, hints and removal")
        updates.removeAll()
        let raw = "叶家军，叶家军，叶家军。益菌，益菌。益菌。"
        let done = "岳家军，岳家军，岳家军。义军，义军。义军。"
        await begin(raw, direct: false)
        set(raw, 0, selection: 3)
        await nap(295)
        set(done, done.utf16.count - 1)
        await nap(1770)
        monitor.stop()
        precondition(updates == ["已学会 2 条纠错"] && db.reload() && Set(db.active) == Set([names, group]))
        precondition(db.remove(names) && db.remove(group))
        print("PASS both witnessed groups settled together in one storage update")
        updates.removeAll()
        await begin(raw, direct: true)
        set(raw, 0, selection: 3)
        await nap(225)
        set("岳家军，叶家军，叶家军。益菌，益菌。益菌。", 1)
        await nap(1750)
        precondition(updates == ["学习进度 1/3"])
        fixture.withLock { $0.generation += 1 }
        set(done, done.utf16.count - 1)
        await nap(1650)
        precondition(updates.count == 1 && db.reload() && db.active.isEmpty && db.progress.first == 1)
        print("PASS new copy after the first count stops further learning")
    }
}
