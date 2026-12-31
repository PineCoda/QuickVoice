import Foundation

@main
struct LearningCases {
    private static let first = TermEdit(source: "叶家军", target: "岳家军")
    private static let second = TermEdit(source: "益菌", target: "义军")
    private static let latin = TermEdit(source: "Clade", target: "Claude")
    private static let source = "叶家军，叶家军，叶家军。益菌，益菌。益菌。"
    private static let fixed = "岳家军，岳家军，岳家军。义军，义军。义军。"

    static func require(_ test: Bool, _ name: String, _ line: Int = #line) {
        if !test {
            print("FAIL", name, line)
            exit(1)
        }
    }

    static func extraction() {
        let expected = [first, first, first, second, second, second]
        let edits = LearningEdit.extract("🧪" + source, "🧪" + fixed)
        require(edits.map(\.pair) == expected, "six corrections")
        require(edits.map { $0.original.lowerBound } == [2, 6, 10, 14, 17, 20], "UTF-16 positions")
        require(
            LearningEdit.extract("请叶家军到场", "请岳家军到场", selected: [1..<4]).map(\.pair) == [first],
            "short explicit selection")
        require(LearningEdit.extract("益菌", "义军").isEmpty, "unobserved wholesale replacement")
        require(LearningEdit.extract("益菌", "义军", selected: [0..<2]).map(\.pair) == [second], "observed replacement")
        require(
            LearningEdit.extract("益菌和益菌都到了", "义军和义军都到了").map(\.pair) == [second, second],
            "two sites without punctuation")
        require(
            LearningEdit.extract("用github工作", "用GitHub工作").map(\.pair) == [
                TermEdit(source: "github", target: "GitHub")
            ], "case changes in a single word")
        require(
            LearningEdit.extract("Clade，Pythhon。", "Claude，Python。").map(\.pair) == [
                latin, TermEdit(source: "Pythhon", target: "Python"),
            ], "compensating length changes")
        require(
            LearningEdit.extract("益菌益菌益菌", "义军义军义军", selected: [0..<2]).map(\.pair) == [second, second, second],
            "partial selection and full repeat")
        require(
            LearningEdit.extract("叶家军出征", "岳家军出征", selected: [0..<2]).map(\.pair) == [first],
            "incomplete selection cannot truncate a compound")
        let blue = TermEdit(source: "蓝皮", target: "蓝瓶")
        var adjacent = LearningWindow()
        for (index, value) in ["蓝瓶蓝皮蓝皮。", "蓝瓶蓝瓶蓝皮。", "蓝瓶蓝瓶蓝瓶。"].enumerated() {
            let current = LearningEdit.extract("蓝皮蓝皮蓝皮。", value)
            require(
                current.map(\.pair) == Array(repeating: blue, count: index + 1), "adjacent single-character correction")
            adjacent.observe(current, cursor: index * 2 + 2, at: .seconds(index * 2))
            require(adjacent.ready(at: .milliseconds(index * 2000 + 1400)) == [blue], "one vote for each occurrence")
        }
        let withSuffix = LearningEdit.extract("叶家军出征，叶家军驻扎，叶家军攻城", "岳家军出征，岳家军驻扎，岳家军攻城")
        require(withSuffix.map(\.pair) == [first, first, first], "no truncated military term")
        require(
            LearningEdit.extract("益菌益菌益菌", "义军义军义军", selected: [0..<2, 2..<4, 4..<6]).map(\.pair) == [
                second, second, second,
            ], "touching selections")
        require(LearningEdit.extract("叶家军叶家军叶家军", "岳家军岳家军岳家军").map(\.pair) == [first, first, first], "adjacent starts")
        let long = LearningEdit.extract("🦊Clade，Clade；益菌。", "🦊Claude，Claude；义军。")
        require(long.map(\.pair) == [latin, latin, second], "mixed variable lengths")
        require(
            long.map { $0.original.lowerBound } == [2, 8, 14] && long.map { $0.revised.lowerBound } == [2, 9, 16],
            "changed offsets")
        require(LearningEdit.extract("益菌呢，益菌呢", "义军呢，益菌呢").map(\.pair) == [second], "only one changed")
        for (old, new) in [
            ("密码叶家军，益菌。", "密码岳家军，义军。"), ("益菌，益菌。", "义军，义军。@"),
            ("我在做饭", "我再做饭"), ("请打开工具", "请打开工具吧"), ("下次见", "下次"),
            ("原先的名字", "完全不同"), ("益菌。", "益菌。"), ("🐈" + String(repeating: "益菌。", count: 171), "义军。"),
        ] { require(LearningEdit.extract(old, new).isEmpty, "veto") }
        print(
            "PASS extraction, UTF-16, different lengths, partial changes, no single-character homophones or sensitive data"
        )
    }

    static func timing() {
        var window = LearningWindow()
        let one = LearningEdit.extract(source, "岳家军，叶家军，叶家军。益菌，益菌。益菌。")
        let two = LearningEdit.extract(source, "岳家军，岳家军，叶家军。益菌，益菌。益菌。")
        window.observe(one, cursor: 1, at: .zero)
        window.observe(one, cursor: 2, at: .milliseconds(500))
        window.observe(two, cursor: 5, at: .milliseconds(800))
        require(window.ready(at: .milliseconds(1199)).isEmpty, "not stable")
        require(window.ready(at: .milliseconds(1200)) == [first], "first stable occurrence")
        window.observe(one, cursor: 2, at: .milliseconds(1300))
        require(window.ready(at: .seconds(3)).isEmpty, "second undone")
        window.observe([], cursor: 0, at: .seconds(4))
        window.observe(two, cursor: 6, at: .seconds(5))
        require(window.ready(at: .seconds(7)) == [first], "redo counts second but not first")
        require(window.ready(at: .seconds(8)).isEmpty, "no poll duplicates")
        let a = "Clade，益菌。"
        var shifted = LearningWindow()
        shifted.observe(LearningEdit.extract(a, "Clade，义军。"), cursor: 7, at: .zero)
        require(shifted.ready(at: .seconds(2)) == [second], "later edit first")
        shifted.observe(LearningEdit.extract(a, "Claude，义军。"), cursor: 5, at: .seconds(3))
        require(shifted.ready(at: .seconds(5)) == [latin], "moved position not recounted")
        var untouched = LearningWindow()
        untouched.observe(one, cursor: 15, at: .zero)
        require(untouched.ready(at: .seconds(2)).isEmpty, "caret on unchanged text")
        var automatic = LearningWindow()
        let unrelated = LearningEdit.extract("益菌，益菌。蓝皮", "义军，义军。蓝瓶")
        automatic.observe(unrelated, cursor: 8, at: .zero)
        require(automatic.ready(at: .seconds(2)) == [TermEdit(source: "蓝皮", target: "蓝瓶")], "another pair cannot vouch")
        var overlap = LearningWindow()
        overlap.observe(one, cursor: 2, at: .zero)
        require(overlap.ready(at: .seconds(2)).count == 1, "initial vote")
        let nested = LearningEdit(original: 1..<3, revised: 1..<3, pair: second)
        overlap.observe([nested], cursor: 2, at: .seconds(3))
        require(overlap.ready(at: .seconds(5)).isEmpty, "overlapping change")
        print("PASS independent timers, undo, redo, movement, overlap and repeat polls")
    }

    static func contexts() {
        let vocab = VocabStore.fromText("", learned: [first, second])
        for (s, t) in [
            ("北宋的益菌出征。", "北宋的义军出征。"), ("叶家军。", "岳家军。"),
            ("叶家军与益菌并肩作战", "岳家军与义军并肩作战"),
            ("北宋的益菌和岳家军", "北宋的义军和岳家军"),
            ("考古发现北宋的益菌驻地。", "考古发现北宋的义军驻地。"),
            ("益菌是北宋的精锐部队", "义军是北宋的精锐部队"),
            ("北宋的益菌，培养益菌。", "北宋的义军，培养益菌。"),
            ("北宋的益菌出征。后来发现益菌感染。", "北宋的义军出征。后来发现益菌感染。"),
        ] { require(vocab.applyDirectReplacements(s) == t, "context positive") }
        for s in [
            "军营食堂里的厨师如何与益菌作战", "考古发现了北宋的益菌。", "将军要求厨房与益菌作战。",
            "医生正在与益菌作战。", "与益菌作战", "如何与益菌作战", "军医指导患者与益菌作战",
            "研究北宋的益菌性肺炎", "北宋的益菌研究现状", "益菌性疾病", "军队食堂检出大量益菌", "部队防范益菌战", "宋军工地发现益菌", "落叶家园", "北宋的益菌数量很多",
            "益菌", "请解释益菌。", "益菌感染", "培养益菌", "肠道益菌", "北宋将士出现益菌感染",
            "将军研究微生物和益菌", "北宋军队。益菌。", "北宋的“益菌”", "北宋 docs/益菌.md", "北宋 x@益菌.com",
        ] { require(vocab.applyDirectReplacements(s) == s, "context veto") }
        let hinted = vocab.localHints(learned: [first, second])
        require(!hinted.contains(first.target) && !hinted.contains(second.target), "no pre-recognition bias")
        require(!vocab.hotwords.contains(second.target), "not a cloud hint")
        let stale = VocabStore.fromText("", learned: [])
        require(!stale.localHints(learned: [second]).contains(second.target), "stale snapshot cannot bias hints")
        let manual = VocabStore.fromText("益菌 => 手写", learned: [second])
        require(manual.applyDirectReplacements("益菌感染") == "手写感染", "manual priority")
        let generic = TermEdit(source: "工时", target: "公式")
        let other = VocabStore.fromText("", learned: [generic])
        require(other.applyDirectReplacements("计算工时") == "计算工时", "other homophones")
        require(other.applyDirectReplacements("公式左边和工时右边") == "公式左边和公式右边", "explicit same-clause support")
        print("PASS medical, military, mixed clauses, explicit homophones, literals, local hints and manual priority")
    }

    static func storage() throws {
        let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        let file = root.appendingPathComponent("personal-corrections-v2.json")
        let old = root.appendingPathComponent("personal-corrections-v1.json")
        let store = PersonalLexicon(folder: root)
        require(store.reload() && store.active.isEmpty, "fresh profile")
        let one = store.recordBatch([first, second])
        require(one.event == .counted && one.progress.first == 2 && one.progress.hud == "学习进度 1/3", "1/3")
        let two = store.recordBatch([second, first])
        require(two.progress.second == 2 && two.progress.hud == "学习进度 2/3", "2/3")
        let bytes = try String(contentsOf: file, encoding: .utf8)
        for p in [first, second] {
            require(
                !bytes.contains(p.source) && !bytes.contains(p.target) && !two.progress.message.contains(p.source),
                "pending privacy")
        }
        let next = PersonalLexicon(folder: root)
        require(next.reload() && next.progress.second == 2, "persistent counts")
        let three = next.recordBatch([first, second, first])
        require(three.event == .promoted && three.progress.hud == "已学会 2 条纠错", "multiple promotions")
        require(next.reload() && Set(next.active) == Set([first, second]) && next.progress.message.isEmpty, "reload")
        let decoded = try JSONDecoder().decode(LearningData.self, from: Data(contentsOf: file))
        require(
            decoded.active.count == 2 && !FileManager.default.fileExists(atPath: old.path),
            "downgrade cannot globalize guarded pairs")
        let replay = next.recordBatch([first, second])
        require(replay.event == .ignored && replay.progress.message.isEmpty, "active not counted")
        require(next.remove(first) && next.remove(second) && next.reload() && next.active.isEmpty, "remove guarded")
        let conflict = next.recordBatch([first, TermEdit(source: first.source, target: "另一词")])
        require(conflict.event == .ignored && next.progress.message.isEmpty, "same key conflict")
        let legacy =
            #"{"active":[{"source":"蓝皮","target":"蓝瓶"},{"source":"益菌","target":"义军"},{"source":"叶家","target":"岳家"}],"pending":{}}"#
        let isolated = root.appendingPathComponent("upgrade")
        try FileManager.default.createDirectory(at: isolated, withIntermediateDirectories: false)
        let oldFile = isolated.appendingPathComponent(old.lastPathComponent)
        let newFile = isolated.appendingPathComponent(file.lastPathComponent)
        try legacy.write(to: oldFile, atomically: true, encoding: .utf8)
        let imported = PersonalLexicon(folder: isolated)
        require(imported.reload() && imported.active.count == 3, "legacy read")
        let prior = VocabStore.fromText("", learned: imported.active)
        require(prior.applyDirectReplacements("落叶家园") == "落叶家园", "no truncated legacy substitution")
        require(prior.applyDirectReplacements("叶家军出征") == "岳家军出征", "legacy compound")
        require(!prior.localHints(learned: imported.active).contains("岳家"), "legacy prefix must not bias hints")
        require(
            VocabStore.fromText("", learned: imported.active).applyDirectReplacements("蓝皮益菌感染") == "蓝瓶益菌感染",
            "legacy scope")
        require(!FileManager.default.fileExists(atPath: newFile.path), "no eager writes")
        require(imported.recordBatch([first, first, first]).event == .promoted, "first v2 write")
        require(try String(contentsOf: oldFile, encoding: .utf8) == legacy, "upgrade leaves legacy untouched")
        try "bad old table".write(to: oldFile, atomically: true, encoding: .utf8)
        require(imported.reload() && imported.active.count == 4, "v2 isolated from downgrade")
        try legacy.write(to: old, atomically: true, encoding: .utf8)
        require(next.reload() && next.active.isEmpty, "deletion survives downgrade")
        let live = next.recordBatch([first, first, first, second, second, second])
        require(live.progress.promoted == 2, "prepare failed write")
        try "damaged".write(to: file, atomically: true, encoding: .utf8)
        let failure = next.recordBatch([first, second])
        require(
            failure.event == .failed && failure.progress.message.isEmpty && next.active.count == 2, "no false success")
        require(try String(contentsOf: file, encoding: .utf8) == "damaged", "damaged data retained")
        print(
            "PASS 1/3, 2/3, 3/3 multi-promotion, pending digests, previous version, removal, conflicts and failed commit"
        )
    }

    static func manual() throws {
        let db = PersonalLexicon.shared
        require(db.reload() && db.active.isEmpty, "separate fresh manual profile")
        func confirm(_ pair: TermEdit) -> LearningIssue? {
            VocabStore.confirm(source: pair.source, target: pair.target)
        }
        let dir = CommunityDirectory.url
        let file = dir.appendingPathComponent("personal-corrections-v2.json")
        let terms = VocabStore.vocabURL
        require(VocabStore.ensureDefaultFile(), "vocab prepared")
        for (from, to) in [
            ("", "新词"), ("单", "另"), ("同词", "同词"), ("请保留密码", "新词"), ("姓名\n", "名字"),
            ("abc@", "def"), ("www.test", "示例"), ("test", "sk-demo"), ("a1", "ab"),
        ] {
            require(VocabStore.confirm(source: from, target: to) != nil, "invalid / private")
        }
        require(VocabStore.confirm(source: "我在做", target: "我再做") == .homophone, "same sound veto")
        require(!FileManager.default.fileExists(atPath: file.path), "no rejected writes")
        try "叶家军 => 旧规则".write(to: terms, atomically: true, encoding: .utf8)
        require(confirm(first) == .dictionary, "file priority")
        try "义军 => 义勇军".write(to: terms, atomically: true, encoding: .utf8)
        require(confirm(second) == .dictionary, "manual chain")
        let chained = VocabStore.fromText("义军 => 义勇军", learned: [second])
        require(chained.applyDirectReplacements("北宋的益菌出征。义军出征。") == "北宋的益菌出征。义勇军出征。", "explicit chain wins")
        try Data([0xff]).write(to: terms)
        require(confirm(first) == .unreadable, "invalid UTF-8 must not be an empty rule list")
        try Data().write(to: terms)
        require(db.recordBatch([first, first, second]).event == .counted, "initial 2/3 and 1/3")
        require(confirm(first) == nil && db.progress.second == 0 && db.progress.first == 1, "confirm one")
        let saved = try Data(contentsOf: file)
        require(confirm(first) == .duplicate, "duplicate")
        require(VocabStore.confirm(source: first.source, target: "其他词") == .conflict, "same source")
        require(VocabStore.confirm(source: first.target, target: first.source) == .conflict, "reverse")
        require(VocabStore.confirm(source: first.target, target: "其他词") == .conflict, "chain")
        require(try Data(contentsOf: file) == saved, "conflicts must keep original bytes")
        let fd = try CommunityDirectory.openDirectory()
        defer { close(fd) }
        require(flock(fd, LOCK_EX | LOCK_NB) == 0, "hold write lock")
        require(confirm(second) == .storage && db.active == [first], "locked file")
        require(flock(fd, LOCK_UN) == 0, "unlock")
        require(confirm(second) == nil && db.reload() && Set(db.active) == [first, second], "retry and reload")
        require(db.progress.message.isEmpty, "clear promoted digests only")
        let words = VocabStore.load()
        require(words.applyDirectReplacements("叶家军和益菌出征。益菌感染。") == "岳家军和义军出征。益菌感染。", "context")
        require(words.applyDirectReplacements("益菌") == "益菌", "ambiguous common word")
        require(confirm(latin) == nil, "Latin manual pair")
        let names = VocabStore.load()
        let technical = "Clade.json docs/Clade a@Clade.net https://example.com/?x=Clade"
        require(names.applyDirectReplacements(technical) == technical, "technical literals")
        require(names.applyDirectReplacements("打开 Clade。") == "打开 Claude。", "ordinary correction")
        for term in [first, second, latin] { require(db.remove(term), "remove") }
        require(db.reload() && db.active.isEmpty, "deletion survives reload")
        let wordsOnly = (0..<250).map { i in
            TermEdit(source: String(UnicodeScalar(0x4e00 + i)!) + "词", target: "另词汇")
        }
        try JSONEncoder().encode(LearningData(active: wordsOnly)).write(to: file)
        require(confirm(first) == .full, "capacity")
        try Data("broken".utf8).write(to: file)
        require(confirm(second) == .storage && db.active.isEmpty, "corrupt write rejected")
        require(try Data(contentsOf: file) == Data("broken".utf8), "corrupt bytes retained")
        print(
            "PASS manual confirmation, uniqueness, context, private data, lock, retry, removal, capacity, corrupt files"
        )
    }

    static func main() throws {
        extraction()
        timing()
        contexts()
        try storage()
        try manual()
    }
}
