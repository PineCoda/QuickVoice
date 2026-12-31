import Foundation

struct Elapsed: Sendable {
    private let start = DispatchTime.now().uptimeNanoseconds
    var milliseconds: Double { Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 }
    var ms: Int { Int(milliseconds) }

    func ms(at instant: UInt64) -> Int {
        instant <= start ? 0 : Int((instant - start) / 1_000_000)
    }
}

// All boundaries use the same monotonic release clock. Earlier Apple predictions cost
// zero post-release milliseconds. A paste request is not a receipt from the editor.
struct TurnPhases {
    let capture: Int
    var original: Int?
    var finished: Int?
    var chat = false

    func sample(sent: Int) -> PhaseTimes? {
        guard let original, let finished, capture >= 0, sent >= capture else { return nil }
        let raw = min(sent, max(capture, original))
        let ready = min(sent, max(raw, finished))
        return PhaseTimes(capture: capture, recognition: raw - capture, editing: ready - raw, dispatch: sent - ready)
    }
}

struct PhaseTimes: Equatable {
    var capture = 0
    var recognition = 0
    var editing = 0
    var dispatch = 0

    func description(divisor: Int = 1) -> String {
        "\(capture / divisor) / \(recognition / divisor) / \(editing / divisor) / \(dispatch / divisor)"
    }
}

struct PhaseStats {
    enum Route: String {
        case local = "本机"
        case cloud = "联网"
        case chat = "联网尝试润色"
        case fallback = "回退本机"
    }
    private var sums = PhaseTimes()
    private(set) var last: (PhaseTimes, Route)?
    private(set) var count = 0

    mutating func add(_ sample: PhaseTimes, route: Route) {
        count += 1
        sums.capture += sample.capture
        sums.recognition += sample.recognition
        sums.editing += sample.editing
        sums.dispatch += sample.dispatch
        last = (sample, route)
    }

    var summary: String {
        guard let (values, route) = last else { return "暂无已派发的分段耗时" }
        return """
            收尾 / 识别 / 整理 / 派发（毫秒）
            最近一次（\(route.rawValue)） \(values.description())
            本次运行 \(count) 句平均 \(sums.description(divisor: count))
            """
    }
}

struct LatencyHistory {
    private(set) var samples = [Double]()
    mutating func add(_ ms: Double) {
        samples.append(ms)
        if samples.count > 30 { samples.removeFirst() }
    }
    static func label(_ ms: Double) -> String {
        if ms < 1 { return "<1 ms" }
        if ms < 10 { return String(format: "%.1f ms", ms) }
        if ms < 1000 { return "\(Int(ms.rounded())) ms" }
        return String(format: "%.2f 秒", ms / 1000)
    }
    var summary: String {
        let v = samples.sorted()
        if v.isEmpty { return "暂无数据" }
        let median = (v[(v.count - 1) / 2] + v[v.count / 2]) / 2
        let p95 = v[Int(ceil(Double(v.count) * 0.95)) - 1]
        return "\(v.count) 句 · 中位 \(Self.label(median)) · P95 \(Self.label(p95))"
    }
}

enum PolishOutcome: Sendable { case accepted, rejected, timeout }

/// Volatile aggregates only. No identifiers, timestamps, text, or per-utterance history.
struct InputDiagnostics {
    var phases = PhaseStats()
    enum Outcome { case sent, focus, editing, metadata, changed, board, empty, failed }
    private(set) var counts: [Outcome: Int] = [:]
    enum RemoteBlock: String, CaseIterable {
        case matched = "已匹配松键"
        case unverified = "未确认遥控器接口"
        case deviceMismatch = "遥控器与系统计数不符"
        case keys = "按键差异"
        case modifiers = "修饰键"
        case pointer = "点击或滚动"
        case app = "前台变化"
        case target = "目标不可用"
        case focus = "焦点校验"
        case commit = "提交时变化"
    }
    private(set) var remoteBlocks: [RemoteBlock: Int] = [:]

    mutating func note(_ cause: RemoteBlock) {
        remoteBlocks[cause, default: 0] += 1
    }

    private var shortAttempts = 0
    private var longAttempts = 0
    private var shortSent = 0
    private var longSent = 0

    mutating func remoteDelivery(audioMs: Int, sent: Bool) {
        if audioMs < 5000 {
            shortAttempts += 1
            if sent { shortSent += 1 }
        } else {
            longAttempts += 1
            if sent { longSent += 1 }
        }
    }

    var polish: [PolishOutcome: Int] = [:]
    var recovered = 0
    var responded = 0
    var unconfirmed = 0
    var prepared = 0
    var preparationPending = 0
    var preparationFailed = 0
    private var originalUnits = 0
    private var finalUnits = 0
    private var compared = 0
    private var remoteCount = 0
    private var delayedCount = 0
    private var packets = 0
    private var tailPackets = 0
    private var audioMs = 0
    private var drainMs = 0
    private var latestFirstMs: Int?

    mutating func record(_ outcome: Outcome, original: Int? = nil, final: Int = 0, retried: Bool = false) {
        if outcome == .sent && retried { recovered += 1 }
        counts[outcome, default: 0] += 1
        if let original {
            originalUnits += original
            finalUnits += final
            compared += 1
        }
    }

    mutating func remote(total: Int, tail: Int, first: Int?, audio: Int, drain: Int, delayed: Bool) {
        remoteCount += 1
        if delayed { delayedCount += 1 }
        packets += total
        tailPackets += tail
        audioMs += audio
        drainMs += drain
        if let first { latestFirstMs = max(latestFirstMs ?? 0, first) }
    }

    var summary: String {
        let detail = RemoteBlock.allCases.compactMap { cause in
            remoteBlocks[cause].map { "\(cause.rawValue) \($0)" }
        }.joined(separator: "，")
        let timing =
            remoteCount == 0
            ? "暂无遥控器数据"
            : """
            遥控器 \(remoteCount) 次，疑似积压 \(delayedCount) 次
            遥控器请求输入/尝试：不足 5 秒 \(shortSent)/\(shortAttempts)，至少 5 秒 \(longSent)/\(longAttempts)
            共 \(packets) 包，其中尾包 \(tailPackets) 个
            平均录音 \(audioMs / remoteCount) ms，平均收尾 \(drainMs / remoteCount) ms
            首个尾包最晚到达 \(latestFirstMs.map { "\($0) ms" } ?? "暂无")
            """
        return """
            兼容请求回读开启 \(prepared)，待确认 \(preparationPending)，出错 \(preparationFailed)
            请求输入 \(counts[.sent, default:0])，控件响应 \(responded)，未确认 \(unconfirmed)
            编辑能力未确认 \(counts[.editing, default:0])，选区或字数异常 \(counts[.metadata, default:0])
            输入框未就绪 \(counts[.focus, default:0])，目标变化 \(counts[.changed, default:0])
            补查后发送 \(recovered)，剪贴板或发送受阻 \(counts[.board, default:0])
            空结果 \(counts[.empty, default:0])，转写失败 \(counts[.failed, default:0])
            润色采用 \(polish[.accepted,default:0])，退回 \(polish[.rejected,default:0])，超时 \(polish[.timeout,default:0])
            可对照 \(compared) 句，原文 \(originalUnits) → 成稿 \(finalUnits)（UTF-16 单位）

            \(timing)\(detail.isEmpty ? "" : "\n遥控器拦截分项（可重叠）：" + detail)

            \(phases.summary)
            只在内存汇总，锁屏、休眠或退出后清零。
            控件响应不能证明文字完整，字数变化也可能来自整理。
            """
    }
}
