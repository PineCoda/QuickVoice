import Foundation
import Synchronization

enum LocalFailure: Error, LocalizedError, Equatable {
    case missing, overload, empty, interrupted, capture, expired, unsupported, device, noFrames
    var errorDescription: String? {
        switch self {
        case .missing: "本机缺少简体中文语音资源。可在菜单手动选择云端。"
        case .overload: "本机识别积压，已停止以免漏字。"
        case .empty: "未识别到语音"
        case .interrupted: "录音中断，未粘贴不完整的内容"
        case .capture: "录音失败，请检查麦克风与权限"
        case .expired: "本机识别超时，请重试"
        case .unsupported: "本机不支持当前音频格式"
        case .device: "未找到选择的麦克风，请重新选择"
        case .noFrames: "没有收到音频，请检查麦克风"
        }
    }
}

struct NativeResult: Sendable {
    let original: String
    let text: String
    let frames: Int
    let firstMs: Double?
    let replayFrames: Int
    let attempts: Int
    let recognizedAt: UInt64
    let readyAt: UInt64
    let omittedFloorFrames: Int
}

struct Hypothesis: Sendable {
    let text: String
    let first: UInt64?
}

// A pause is an opportunity to *compute* a final result, never a submit event.
// If sound resumes, invalidate the candidate and replay all captured samples,
// including the pause. Stop speculating for long recordings or many pauses.
struct PauseDetector {
    private(set) var quietFrames = 0
    private(set) var peak = 0
    private(set) var activeFrames = 0
    private(set) var atFloor = false
    private var floorFrames = 0
    private var suppressed = false

    mutating func waitForSpeech() { suppressed = true }

    mutating func observe(_ pcm: [Int16]) -> Bool {
        var loudest = 0
        var total = 0
        for x in pcm {
            let a = abs(Int(x))
            loudest = max(loudest, a)
            total += a
        }
        peak = max(peak, loudest)
        let limit = min(36, max(16, peak / 280))
        let quiet = loudest <= limit && total * 2 <= limit * pcm.count
        // A speculative result may only survive samples at the digital noise floor.
        // Never reuse the much higher pause threshold to discard subsequent audio.
        atFloor = loudest <= 8 && total <= 2 * pcm.count
        floorFrames = atFloor ? floorFrames + pcm.count : 0
        if quiet {
            quietFrames += pcm.count
        } else {
            quietFrames = 0
            activeFrames += pcm.count
            suppressed = false
        }
        return quiet
    }

    var mayFinish: Bool { !suppressed && floorFrames >= 800 && activeFrames >= 1920 && peak >= 120 }
}

final class LocalSession: Sendable {
    typealias Preview = @Sendable (String) -> Void
    typealias Hints = @Sendable () async -> [String]
    typealias Clean = @Sendable (String) async -> String
    private let feed: AsyncThrowingStream<[Int16], Error>.Continuation
    private let task: Task<Void, Never>
    private let results: AsyncThrowingStream<NativeResult, Error>
    private let resultSink: AsyncThrowingStream<NativeResult, Error>.Continuation
    private let meter = Mutex<Double>(0)
    private let completed = Mutex(false)

    static func installed() async -> Bool { await SpeechPass.installed() }

    init(
        speculate: Bool = true, hints: @escaping Hints = { [] }, clean: @escaping Clean = { $0 },
        preview: @escaping Preview = { _ in },
        onFailure: @escaping @Sendable (LocalFailure) -> Void = { _ in }
    ) {
        let (stream, sink) = AsyncThrowingStream<[Int16], Error>.makeStream(bufferingPolicy: .bufferingOldest(512))
        feed = sink
        let (output, delivery) = AsyncThrowingStream<NativeResult, Error>.makeStream(
            bufferingPolicy: .bufferingOldest(1))
        results = output
        resultSink = delivery
        let start = DispatchTime.now().uptimeNanoseconds
        task = Task.detached(priority: .userInitiated) {
            do {
                let answer = try await Self.recognize(
                    stream, start: start, speculate: speculate, hints: hints, clean: clean, preview: preview)
                try Task.checkCancellation()
                delivery.yield(answer)
                delivery.finish()
            } catch {
                sink.finish()
                delivery.finish(throwing: error)
                if !Task.isCancelled { onFailure((error as? LocalFailure) ?? .interrupted) }
            }
        }
    }

    @discardableResult
    func push(_ pcm: [Int16]) -> Bool {
        guard !pcm.isEmpty else { return true }
        var peak = 0
        for x in pcm { peak = max(peak, abs(Int(x))) }
        meter.withLock { $0 = max($0 * 0.83, min(1, Double(peak) / 8500)) }
        switch feed.yield(pcm) {
        case .enqueued: return true
        case .dropped:
            // Drain the accepted prefix. The microphone marks the rejected packet as incomplete.
            feed.finish()
            return false
        default: return false
        }
    }

    var power: CGFloat { CGFloat(meter.withLock { $0 }) }

    func cancel() {
        task.cancel()
        feed.finish(throwing: CancellationError())
        resultSink.finish(throwing: CancellationError())
    }

    func end(deadline: Duration = .seconds(8)) async throws -> NativeResult {
        guard
            completed.withLock({
                if $0 { return false }
                $0 = true
                return true
            })
        else { throw LocalFailure.interrupted }
        feed.finish()
        // Finish the caller's stream independently of the framework worker.
        // An XPC request can ignore Task cancellation during initialization.
        let timer = Task.detached { [resultSink, task] in
            do { try await Task.sleep(for: deadline) } catch { return }
            resultSink.finish(throwing: LocalFailure.expired)
            task.cancel()
        }
        defer { timer.cancel() }
        return try await withTaskCancellationHandler {
            for try await value in results {
                try Task.checkCancellation()
                return value
            }
            try Task.checkCancellation()
            throw LocalFailure.interrupted
        } onCancel: {
            self.cancel()
        }
    }

    private static func recognize(
        _ input: AsyncThrowingStream<[Int16], Error>, start: UInt64,
        speculate: Bool, hints: @escaping Hints, clean: @escaping Clean, preview: @escaping Preview
    ) async throws -> NativeResult {
        guard await installed() else { throw LocalFailure.missing }
        let hints = await hints()
        var pass: SpeechPass? = try await SpeechPass.open(hints: hints, preview: preview)
        var detector = PauseDetector()
        var retained = [Int16]()
        var frames = 0
        var replayFrames = 0
        var attempts = 0
        var omitted = 0
        var first: UInt64?
        var ready: (text: String, time: UInt64, raw: String, recognized: UInt64)?
        var canSpeculate = speculate
        do {
            for try await pcm in input {
                try Task.checkCancellation()
                frames += pcm.count
                let quiet = detector.observe(pcm)
                if canSpeculate {
                    retained.append(contentsOf: pcm)
                    if ready != nil {
                        if detector.atFloor && frames <= 320_000 {
                            omitted += pcm.count
                            continue
                        }
                        if quiet { detector.waitForSpeech() }
                        omitted = 0
                        ready = nil
                        // New speech (including a faint syllable) supersedes the previous final.
                        let replacement = try await SpeechPass.open(hints: hints, preview: preview)
                        pass = replacement
                        try replacement.write(retained)
                        replayFrames += frames - pcm.count
                        if attempts >= 4 || replayFrames >= 384_000 || frames >= 320_000 {
                            canSpeculate = false
                            retained = []
                        }
                        continue
                    }
                    if frames > 320_000 {
                        canSpeculate = false
                        retained = []
                    }
                }
                guard let current = pass else { throw LocalFailure.interrupted }
                try current.write(pcm)
                if canSpeculate && detector.mayFinish {
                    let h = try await current.finish()
                    first = first ?? h.first
                    attempts += 1
                    let recognized = DispatchTime.now().uptimeNanoseconds
                    let text = await clean(h.text).trimmingCharacters(in: .whitespacesAndNewlines)
                    ready = (text, DispatchTime.now().uptimeNanoseconds, h.text, recognized)
                    pass = nil
                }
            }
            try Task.checkCancellation()
            guard frames >= 480, detector.peak > 0 else { throw LocalFailure.empty }
            if let current = pass {
                let h = try await current.finish()
                first = first ?? h.first
                let recognized = DispatchTime.now().uptimeNanoseconds
                let text = await clean(h.text).trimmingCharacters(in: .whitespacesAndNewlines)
                ready = (text, DispatchTime.now().uptimeNanoseconds, h.text, recognized)
                pass = nil
            }
            guard let ready, !ready.text.isEmpty else { throw LocalFailure.empty }
            try Task.checkCancellation()
            return NativeResult(
                original: ready.raw, text: ready.text, frames: frames,
                firstMs: first.map { Double($0 - start) / 1_000_000 },
                replayFrames: replayFrames, attempts: attempts, recognizedAt: ready.recognized,
                readyAt: ready.time, omittedFloorFrames: omitted)
        } catch {
            await pass?.cancel()
            throw error
        }
    }
}

// Normalize spaces before Chinese punctuation without changing English phrases.
enum LocalTypography {
    private static let gaps = try! NSRegularExpression(pattern: #"[ \t]+(?=[，。！？、；：…）】》])"#)
    static func normalize(_ text: String) -> String {
        gaps.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }
}
