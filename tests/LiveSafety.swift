import Foundation
import Synchronization

final class SpeechPass: Sendable {
    static let stall = Mutex(false)
    static let opens = Mutex(0)
    static let failures = Mutex(0)
    private let buffer = Mutex<[Int16]>([])
    static func installed() async -> Bool { true }
    static func open(hints: [String], preview: @escaping @Sendable (String) -> Void) async throws -> SpeechPass {
        _ = opens.withLock {
            $0 += 1
            return $0
        }
        if stall.withLock({ $0 }) {
            await withCheckedContinuation { done in
                DispatchQueue.global().asyncAfter(deadline: .now() + 1.4) { done.resume() }
            }
        }
        try Task.checkCancellation()
        return SpeechPass()
    }
    func write(_ pcm: [Int16]) throws { buffer.withLock { $0.append(contentsOf: pcm) } }
    func finish() async throws -> Hypothesis {
        let raw = buffer.withLock { $0 }
        return Hypothesis(text: "\(raw.count)-\(raw.last ?? 0)", first: nil)
    }
    func cancel() async {}
}

@main struct LiveSafety {
    static func main() async throws {
        for flags in 0..<64 {
            let report = MicrophoneStop(
                stopStatus: flags & 1 == 0 ? 0 : -1, disposeStatus: flags & 2 == 0 ? 0 : -2,
                failed: flags & 4 != 0, queueLost: flags & 8 != 0, packetCount: 1,
                acceptedPackets: flags & 16 == 0 ? 1 : 0,
                gap: flags & 32 != 0, disconnected: false)
            precondition(report.hasAudio == (flags & 16 == 0))
            precondition(report.incomplete == (flags != 0))
        }
        let empty = MicrophoneStop(
            stopStatus: 0, disposeStatus: 0, failed: false, queueLost: false, packetCount: 0, acceptedPackets: 0,
            gap: false, disconnected: false)
        precondition(!empty.hasAudio)
        let limited = CloudClip(maximumSamples: 80000)
        precondition(
            limited.push(Array(repeating: 1, count: 80000)) && !limited.push([1]) && limited.samples.count == 80000)
        print("PASS stop/dispose failure matrix, empty, rejected and retained packets")
        var clock = PacketContinuity()
        precondition(clock.stalled(at: 2_000_000_000))
        var active = PacketContinuity()
        active.observe(at: 100, frame: nil, samples: 160)
        precondition(!active.stalled(at: 99) && !active.stalled(at: 2_000_000_099))
        precondition(active.stalled(at: 2_000_000_100))
        active.observe(at: 2_000_000_101, frame: nil, samples: 160)
        precondition(!active.stalled(at: 2_000_000_102) && active.incomplete)
        print("PASS no packets, last packet deadline, clock ordering and recovered gap")
        let clip = CloudClip()
        for (i, stamp) in [0, 350_000_000, 700_000_001].enumerated() {
            clock.observe(at: UInt64(stamp), frame: Double(i), samples: 1)
            precondition(clock.incomplete == (i == 2))
            precondition(clip.push([Int16(i)]))
        }
        precondition(clip.samples == [0, 1, 2])
        var tail = PacketContinuity()
        tail.observe(at: 0, frame: nil, samples: 10)
        tail.checkTail(at: 350_000_001)
        precondition(tail.incomplete)
        print("PASS simulated packet gap and stale tail keep PCM and mark incomplete")
        var detector = PauseDetector()
        let speech = [Int16](repeating: 3000, count: 2400)
        let silence = [Int16](repeating: 0, count: 960)
        let soft = [Int16](repeating: 18, count: 320)
        _ = detector.observe(speech)
        _ = detector.observe(soft)
        precondition(!detector.atFloor && !detector.mayFinish)
        _ = detector.observe(silence)
        precondition(detector.mayFinish)
        let s = LocalSession()
        for x in [speech, silence, silence, soft] { precondition(s.push(x)) }
        let result = try await s.end()
        precondition(
            result.text == "4640-18" && result.attempts == 1 && result.frames == 4640 && result.replayFrames == 4320)
        do {
            _ = try await s.end()
            fatalError("double submit")
        } catch LocalFailure.interrupted {}
        let idle = LocalSession()
        precondition(idle.push(silence))
        do {
            _ = try await idle.end()
            fatalError("silence")
        } catch LocalFailure.empty {}
        let many = LocalSession()
        for _ in 0..<10 {
            many.push(speech)
            many.push(silence)
        }
        many.push(soft)
        let complete = try await many.end()
        precondition(complete.text == "33920-18" && complete.attempts <= 4)
        let long = LocalSession()
        for _ in 0..<140 { long.push(speech) }
        long.push(silence)
        long.push(soft)
        let whole = try await long.end()
        precondition(whole.text == "337280-18" && whole.attempts == 0)
        SpeechPass.stall.withLock { $0 = true }
        let slow = LocalSession()
        slow.push(speech)
        let start = ContinuousClock.now
        do {
            _ = try await slow.end(deadline: .milliseconds(85))
            fatalError("timeout bypassed")
        } catch LocalFailure.expired {}
        let duration = start.duration(to: .now)
        precondition(duration < .milliseconds(500))
        let c = LocalSession()
        c.push(speech)
        c.cancel()
        do {
            _ = try await c.end()
            fatalError("cancel ignored")
        } catch is CancellationError {}
        let overloaded = LocalSession()
        var dropped = false
        for _ in 0..<540 {
            if !overloaded.push(soft) {
                dropped = true
                break
            }
        }
        precondition(dropped)
        let retained = try await overloaded.end()
        precondition(retained.frames == 512 * soft.count)
        print("PASS stalled local reader retains all 512 accepted packets")
        overloaded.cancel()
        try await Task.sleep(for: .milliseconds(1550))
        print(
            "PASS real timeout delivery despite blocked initialization", duration,
            "+ low tail, full replay, silence, duplicate submit, long audio, bounded backpressure, cancellation")
    }
}
