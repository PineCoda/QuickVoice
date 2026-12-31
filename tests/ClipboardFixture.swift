import Foundation

// Only in-process value fixtures. No AppKit board, system events, UI or accessibility permissions.
@MainActor
private final class Board {
    struct PasteboardType: Hashable {
        let name: String
        init(_ name: String) { self.name = name }
        static let string = Self("public.utf8-plain-text")
    }
    static let general = Board()
    var pasteboardItems: [BoardItem]? = []
    var types: [PasteboardType]? { pasteboardItems?.flatMap(\.types) }
    var changeCount = 0
    // As on a private AppKit board, the first write fills a cleared generation.
    private var filling = false
    var failNext = false
    var failAll = false
    var afterWrite: (() -> Void)?
    var onFailure: (() -> Void)?
    @discardableResult
    func clearContents() -> Int {
        pasteboardItems = []
        filling = true
        changeCount += 1
        return changeCount
    }
    func writeObjects(_ items: [BoardItem]) -> Bool {
        defer { failNext = false }
        if failNext || failAll {
            onFailure?()
            return false
        }
        pasteboardItems = items
        if !filling { changeCount += 1 }
        filling = false
        let hook = afterWrite
        afterWrite = nil
        hook?()
        return true
    }
    func setString(_ value: String, forType type: PasteboardType) -> Bool {
        let item = BoardItem()
        return item.setString(value, forType: type) && writeObjects([item])
    }
    var string: String? {
        guard let data = pasteboardItems?.first?.data(forType: .string) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

@MainActor
private final class BoardItem {
    var parts: [Board.PasteboardType: Data] = [:]
    var types: [Board.PasteboardType] { Array(parts.keys) }
    func data(forType type: Board.PasteboardType) -> Data? { parts[type] }
    func setData(_ value: Data, forType type: Board.PasteboardType) -> Bool {
        parts[type] = value
        return true
    }
    func setString(_ value: String, forType type: Board.PasteboardType) -> Bool {
        setData(Data(value.utf8), forType: type)
    }
}

@MainActor private final class TestPreferences {
    static let standard = TestPreferences()
    var receipt: String?
    func string(forKey key: String) -> String? { receipt }
    func set(_ value: String, forKey key: String) { receipt = value }
    func removeObject(forKey key: String) { receipt = nil }
}

@main
struct ClipboardFixture {
    @MainActor
    static func main() async throws {
        let board = Board.general
        let rich = Board.PasteboardType("public.rtf")
        let image = Board.PasteboardType("public.png")
        let hidden = Board.PasteboardType("org.nspasteboard.ConcealedType")
        let transient = Board.PasteboardType("org.nspasteboard.TransientType")
        let a = BoardItem()
        let b = BoardItem()
        precondition(a.setString("原内容", forType: .string))
        precondition(a.setData(Data([0, 1, 2]), forType: rich))
        precondition(b.setData(Data([255, 0, 7]), forType: image))
        precondition(board.writeObjects([a, b]))
        var counter = 0
        func post(_ text: String) -> Bool {
            PasteHelper.commit(
                text, plan: PasteHelper.prepare(restoreClipboard: true, board: board), board: board, focused: { true },
                post: { counter += 1 }, delay: 0.02)
        }
        func restored() -> Bool {
            let items = board.pasteboardItems!
            return items.count == 2 && items[0].parts == a.parts && items[1].parts == b.parts
        }
        let baseline = board.changeCount
        func fallback(_ start: Int, restore: Bool = false, unlocked: Bool = true) -> Bool {
            PasteHelper.copyUnsent("未送达", since: start, plan: nil, restore: restore, allowed: { unlocked })
        }
        precondition(!fallback(baseline, restore: true) && !fallback(baseline, unlocked: false) && restored())
        precondition(board.setString("新复制", forType: .string))
        precondition(!fallback(baseline) && board.string == "新复制")
        let hiddenItem = BoardItem()
        precondition(hiddenItem.setData(Data(), forType: hidden) && board.writeObjects([a, hiddenItem]))
        precondition(!fallback(board.changeCount))
        precondition(board.writeObjects([a, b]) && fallback(board.changeCount) && board.string == "未送达")
        for interrupted in [false, true] {
            let start = board.changeCount
            let attempt = PasteHelper.prepare(restoreClipboard: false, board: board)
            board.failNext = true
            precondition(
                !PasteHelper.commit("备用", plan: attempt, board: board, focused: { true }, post: { fatalError() }))
            if interrupted { precondition(board.setString("新内容", forType: .string)) }
            let copied = PasteHelper.copyUnsent("备用", since: start, plan: attempt, restore: false, allowed: { true })
            precondition(copied != interrupted && board.string == (interrupted ? "新内容" : "备用"))
        }
        let auto = Board.PasteboardType("org.nspasteboard.AutoGeneratedType")
        for marker in [hidden, transient, auto] {
            let marked = BoardItem()
            precondition(marked.setData(Data(), forType: marker))
            for items in [[marked], [a, marked]] {
                precondition(board.writeObjects(items))
                let before = board.changeCount
                for restore in [false, true] {
                    precondition(PasteHelper.prepare(restoreClipboard: restore, board: board) == nil)
                    precondition(!fallback(before, restore: restore))
                }
                precondition(before == board.changeCount)
            }
        }
        precondition(board.writeObjects([a, b]))
        for _ in 0..<2 {
            let plan = PasteHelper.prepare(restoreClipboard: false, board: board)
            precondition(PasteHelper.commit("续写", plan: plan, board: board, focused: { true }, post: {}))
        }
        precondition(board.types!.contains(transient))
        let switched = PasteHelper.prepare(restoreClipboard: true, board: board)
        precondition(PasteHelper.commit("开启恢复", plan: switched, board: board, focused: { true }, post: {}, delay: 0.01))
        try await Task.sleep(for: .milliseconds(75))
        precondition(board.string == "续写" && board.types!.contains(transient))
        let third = PasteHelper.prepare(restoreClipboard: false, board: board)
        precondition(third != nil)
        precondition(PasteHelper.commit("第三句", plan: third, board: board, focused: { true }, post: {}))
        precondition(board.string == "第三句")
        let savedReceipt = TestPreferences.standard.receipt
        precondition(savedReceipt != nil && !savedReceipt!.contains("第三句"))
        TestPreferences.standard.receipt = nil
        precondition(Relaunched.prepare(restoreClipboard: false, board: board) == nil)
        TestPreferences.standard.receipt = "\(board.changeCount):\(UUID().uuidString)"
        precondition(Relaunched.prepare(restoreClipboard: false, board: board) == nil)
        TestPreferences.standard.receipt = savedReceipt
        let restart = Relaunched.prepare(restoreClipboard: false, board: board)
        precondition(restart != nil)
        precondition(Relaunched.commit("重开首句", plan: restart, board: board, focused: { true }, post: {}))
        precondition(board.string == "重开首句")
        let sameText = board.pasteboardItems!
        precondition(board.writeObjects(sameText))
        precondition(Relaunched.prepare(restoreClipboard: false, board: board) == nil)
        print("PASS first paste after relaunch, missing and wrong receipt, external marker replay")
        precondition(!fallback(board.changeCount))
        precondition(PasteHelper.prepare(restoreClipboard: false, board: board) == nil)
        precondition(board.writeObjects([a, b]))
        print("PASS external markers on any item, own transient, same-content external rewrite")
        let first = board.changeCount
        let partial = PasteHelper.prepare(restoreClipboard: false, board: board)
        var attempts = 0
        precondition(
            !PasteHelper.commit(
                "一次", plan: partial, board: board,
                focused: {
                    attempts += 1
                    return attempts < 3
                }, post: { fatalError() }))
        let last = board.changeCount
        precondition(!PasteHelper.copyUnsent("一次", since: first, plan: partial, restore: false, allowed: { false }))
        precondition(board.changeCount == last && board.string == nil && TestPreferences.standard.receipt == nil)
        precondition(PasteHelper.copyUnsent("一次", since: first, plan: partial, restore: false, allowed: { true }))
        precondition(board.string == "一次")
        precondition(!PasteHelper.copyUnsent("一次", since: first, plan: partial, restore: false, allowed: { true }))
        for restore in [true, false] {
            let plan = PasteHelper.prepare(restoreClipboard: restore, board: board)
            var checks = 0
            precondition(
                !PasteHelper.commit(
                    "取消", plan: plan, board: board,
                    focused: {
                        checks += 1
                        if checks == 3 {
                            precondition(board.setString("用户最新复制", forType: .string))
                            return false
                        }
                        return true
                    }, post: { fatalError() }))
            precondition(board.string == "用户最新复制")
        }
        print("PASS revoked late write, preserves newer copy with and without restore")
        precondition(board.writeObjects([a, b]))
        print("PASS fallback copy, late focus loss, new copy, concealed, lock, restore")
        precondition(post("第一次") && post("第二次"))
        precondition(board.types!.contains(transient) && board.string == "第二次")
        let duringRestore = board.changeCount
        let prepared = PasteHelper.prepare(restoreClipboard: true, board: board)
        precondition(prepared != nil)
        try await Task.sleep(for: .milliseconds(90))
        precondition(PasteHelper.unchanged(since: duringRestore))
        precondition(restored() && PasteHelper.restoredGeneration == board.changeCount)
        var posted = false
        let committed = PasteHelper.commit(
            "测试", plan: prepared, board: board, focused: { true }, post: { posted = true }, delay: 0.02)
        precondition(committed && posted)
        try await Task.sleep(for: .milliseconds(90))
        precondition(restored())
        let priorPlan = PasteHelper.prepare(restoreClipboard: true, board: board)
        precondition(post("第三次"))
        precondition(board.setString("外部新复制", forType: .string))
        try await Task.sleep(for: .milliseconds(90))
        precondition(!PasteHelper.commit("旧", plan: priorPlan, board: board, focused: { true }, post: { fatalError() }))
        precondition(board.string == "外部新复制")
        precondition(!PasteHelper.unchanged(since: duringRestore))
        precondition(post("第四次"))
        precondition(PasteHelper.copy("手动复制"))
        try await Task.sleep(for: .milliseconds(90))
        precondition(board.string == "手动复制" && !board.types!.contains(transient))
        precondition(board.writeObjects([a, b]))
        for failAt in 1...3 {
            var n = 0
            let ok = PasteHelper.commit(
                "焦点丢失", plan: PasteHelper.prepare(restoreClipboard: true, board: board), board: board,
                focused: {
                    n += 1
                    return n < failAt
                },
                post: { fatalError("focus changed") })
            precondition(!ok && restored())
        }
        let stale = PasteHelper.prepare(restoreClipboard: true, board: board)
        precondition(board.setString("焦点检查期间复制", forType: .string))
        precondition(!PasteHelper.commit("过时", plan: stale, board: board, focused: { true }, post: { fatalError() }))
        precondition(board.string == "焦点检查期间复制")
        precondition(board.writeObjects([a, b]))
        board.failNext = true
        precondition(!post("写入失败") && restored())
        for recover in [false, true] {
            for replacement in [[a], [a, hiddenItem]] {
                precondition(board.writeObjects([a, b]))
                let start = board.changeCount
                let plan = PasteHelper.prepare(restoreClipboard: recover, board: board)
                board.afterWrite = { precondition(board.writeObjects(replacement)) }
                let result = PasteHelper.commit(
                    "草稿", plan: plan, board: board, focused: { true },
                    post: { fatalError("external copy") }, delay: 0.01)
                let newer = board.changeCount
                precondition(
                    !result
                        && !PasteHelper.copyUnsent(
                            "草稿", since: start, plan: plan,
                            restore: recover, allowed: { true })
                )
                try await Task.sleep(for: .milliseconds(50))
                precondition(
                    board.changeCount == newer && board.pasteboardItems?.map(\.parts) == replacement.map(\.parts))
            }
        }
        for recover in [false, true] {
            precondition(board.writeObjects([a, b]))
            let plan = PasteHelper.prepare(restoreClipboard: recover, board: board)
            board.afterWrite = {
                let other = BoardItem()
                other.parts = board.pasteboardItems![0].parts
                precondition(other.setString("新内容", forType: .string) && board.writeObjects([other]))
            }
            let sent = PasteHelper.commit(
                "口述内容", plan: plan, board: board, focused: { true },
                post: { fatalError("replayed write ID") }, delay: 0.01)
            try await Task.sleep(for: .milliseconds(55))
            precondition(
                !sent && board.string == "新内容" && PasteHelper.prepare(restoreClipboard: false, board: board) == nil)
        }
        print("PASS copied private marker with different text cannot claim a different generation")
        var warnings = 0
        var sends = 0
        PasteHelper.onRestoreFailure = { warnings += 1 }
        for fault in ["once", "new copy", "twice"] {
            precondition(board.writeObjects([a, b]))
            let plan = PasteHelper.prepare(restoreClipboard: true, board: board)
            precondition(
                PasteHelper.commit(
                    "稿件", plan: plan, board: board, focused: { true },
                    post: { sends += 1 }, delay: 0.01))
            board.failNext = true
            board.failAll = fault == "twice"
            if fault == "new copy" {
                board.onFailure = {
                    board.failNext = false
                    board.onFailure = nil
                    board.clearContents()
                    precondition(board.setString("另一份", forType: .string))
                }
            }
            try await Task.sleep(for: .milliseconds(55))
            board.failAll = false
            if fault == "once" { precondition(restored() && warnings == 0) }
            if fault == "new copy" { precondition(board.string == "另一份" && warnings == 0) }
            if fault == "twice" { precondition(warnings == 1) }
        }
        precondition(sends == 3)
        PasteHelper.onRestoreFailure = nil
        print("PASS foreign writes before claim, bounded restore, interrupted recovery, no duplicate post")
        let secret = BoardItem()
        precondition(secret.setData(Data(), forType: hidden) && board.writeObjects([secret]))
        precondition(!post("跳过") && board.types!.contains(hidden))
        let large = BoardItem()
        precondition(large.setData(Data(count: 4 * 1024 * 1024 + 1), forType: image))
        precondition(board.writeObjects([large]) && !post("过大"))
        precondition(board.writeObjects(Array(repeating: a, count: 9)) && !post("过多"))
        precondition(counter == 4)
        print(
            "PASS rich data, rapid paste, manual and external copy, three focus gates, rollback, hidden and oversized")
    }
}
