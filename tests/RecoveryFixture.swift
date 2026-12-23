import Foundation

@MainActor
private final class TestClock {
    var time = ContinuousClock.now
}

@main
struct RecoveryFixture {
    @MainActor
    static func main() async throws {
        let clock = TestClock()
        let memory = RecentTranscripts(now: { clock.time })
        memory.begin(1)
        precondition(memory.startRequest(1) && !memory.startRequest(1))
        precondition(memory.needsResult(1))
        memory.begin(2)
        precondition(!memory.startRequest(1))
        precondition(memory.startRequest(2))
        precondition(memory.capture("新一句", for: 2))
        precondition(!memory.capture("上一句", for: 1))
        precondition(!memory.finish(1))
        precondition(memory.options.map(\.id) == [2, 1])
        precondition(!memory.options.map(\.label).joined().contains("新一句"))
        precondition(!memory.copy(2, kind: .original) { _ in false })
        precondition(memory.finish(2) && !memory.finish(2))
        memory.keepUnsent("未发送的成稿", for: 2)
        precondition(memory.options.count == 3)
        precondition(memory.copy(2, kind: .unsent) { $0 == "未发送的成稿" })
        precondition(memory.unsent == nil)
        memory.begin(3)
        precondition(!memory.capture("不能复活", for: 1))
        precondition(!memory.copy(1, kind: .original) { _ in true })
        precondition(!memory.capture("  \n ", for: 3))
        precondition(memory.capture("原文", for: 3))
        clock.time += .seconds(59)
        precondition(memory.capture("润色", for: 3))
        precondition(memory.copy(3, kind: .original) { $0 == "原文" })
        precondition(!memory.finish(3))
        clock.time += .seconds(1)
        precondition(memory.options.isEmpty && !memory.capture("迟到", for: 3))
        precondition(!memory.copy(3, kind: .original) { _ in true })
        memory.begin(4)
        _ = memory.startRequest(4)
        memory.begin(5)
        memory.removePrevious()
        precondition(!memory.capture("取消后到达", for: 4))
        precondition(memory.startRequest(5))
        memory.clear()
        precondition(!memory.capture("清除后到达", for: 5) && !memory.finish(5))
        for id in 6...1005 {
            memory.begin(id)
            precondition(memory.capture("第 \(id) 句", for: id))
            precondition(memory.finish(id))
            precondition(memory.options.count <= 2)
        }
        memory.clear()
        let brief = RecentTranscripts(lifetime: .milliseconds(20))
        var expired = 0
        brief.didExpire = { expired += 1 }
        brief.begin(1)
        precondition(brief.capture("过期", for: 1))
        try await Task.sleep(for: .milliseconds(130))
        precondition(expired == 1 && brief.options.isEmpty)
        print("PASS two slots, order, manual veto, first raw, no TTL extension, clear, 1000 turns and timer")
    }
}
