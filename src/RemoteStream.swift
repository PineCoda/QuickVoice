import Foundation

// A remote release stops the hardware. Only drain notifications already in
// transit for the same session. No post-release MIC_OPEN or host microphone.
@MainActor
final class RemoteStream {
    // Only extend a cloud turn if packets are still arriving. Deadlines are half-open.
    static let drainNanos: UInt64 = 60_000_000
    private static let quietNanos: UInt64 = 48_000_000
    private static let maximumDrain: UInt64 = 180_000_000
    private var drainLimit = drainNanos
    var extendCloudTail = false
    private var firstPacket: UInt64?
    private(set) var firstLateMs: Int?
    private(set) var delayed = false
    var audioMs: Int { frameCount / 16 }
    private let now: () -> UInt64
    private var decoder = ADPCMDecoder.StreamDecoder()
    private var pcm = [Int16]()
    private var stoppedAt: UInt64?
    private var elapsed: Elapsed?
    private var deadline: DispatchSourceTimer?
    private var watchdog: Task<Void, Never>?
    private(set) var generation: UInt64 = 0
    private(set) var isStreaming = false
    private(set) var latePackets = 0
    private(set) var packets = 0
    private var frameCount = 0
    private var hasSignal = false
    private(set) var livePower: CGFloat = 0
    var isDraining: Bool { stoppedAt != nil }
    var onChunk: (([Int16]) -> Bool)?
    var onFinish: (([Int16], Bool, Elapsed, Int) -> Void)?
    var onTimeout: (() -> Void)?

    init(now: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }) {
        self.now = now
    }

    // A duplicate/bouncing start during drain must never cancel
    // the previous submission or redirect tail packets to a new decoder.
    func begin() {
        guard !isStreaming else { return }
        generation &+= 1
        pcm.removeAll(keepingCapacity: false)
        decoder.reset()
        latePackets = 0
        packets = 0
        drainLimit = Self.drainNanos
        firstPacket = nil
        firstLateMs = nil
        delayed = false
        extendCloudTail = false
        frameCount = 0
        hasSignal = false
        livePower = 0
        stoppedAt = nil
        elapsed = nil
        isStreaming = true
        let ticket = generation
        watchdog = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(45)) } catch { return }
            guard let self, self.isStreaming, !self.isDraining, self.generation == ticket else { return }
            self.onTimeout?()
            if self.isStreaming && self.generation == ticket { self.finish(interrupted: true) }
        }
    }

    func receive(_ data: Data) {
        guard isStreaming, !data.isEmpty else { return }
        if let start = stoppedAt {
            let t = now()
            guard t >= start && t - start < drainLimit else {
                finish(interrupted: false)
                return
            }
            if latePackets == 0 { firstLateMs = Int((t - start) / 1_000_000) }
            latePackets += 1
            if extendCloudTail {
                drainLimit = min(Self.maximumDrain, max(drainLimit, t - start + Self.quietNanos))
            }
        }
        if firstPacket == nil && stoppedAt == nil { firstPacket = now() }
        packets += 1
        let samples = decoder.decode(data)
        frameCount += samples.count
        if !hasSignal { hasSignal = samples.contains { $0 != 0 } }
        if onChunk?(samples) != true { pcm.append(contentsOf: samples) }
        let energy = samples.reduce(0.0) { sum, x in
            let v = Double(x) / 32768
            return sum + v * v
        }
        livePower = CGFloat(min(1, sqrt(energy / Double(samples.count)) * 5))
    }

    func released() {
        guard isStreaming, !isDraining else { return }
        // Count the drain in user-visible stop-to-paste latency.
        elapsed = Elapsed()
        let release = now()
        stoppedAt = release
        // At 16 kHz each decoded frame accounts for 62,500 ns. Include the entire
        // first packet in the credit, so ordinary scheduling jitter gets a margin.
        if extendCloudTail, let firstPacket, release >= firstPacket,
            release - firstPacket >= UInt64(frameCount) * 62_500 + 32_000_000
        {
            drainLimit = 120_000_000
            delayed = true
        }
        watchdog?.cancel()
        let ticket = generation
        // Reuse one timer, including when a late burst moves its deadline.
        let due = DispatchTime.now() + .nanoseconds(Int(drainLimit))
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.expire(ticket: ticket) }
        }
        timer.schedule(deadline: due, leeway: .nanoseconds(0))
        deadline = timer
        timer.activate()
    }

    func expire(ticket: UInt64) {
        guard ticket == generation, isStreaming, let start = stoppedAt else { return }
        if extendCloudTail {
            let instant = now()
            let spent = instant >= start ? instant - start : 0
            if spent < drainLimit {
                deadline?.schedule(deadline: .now() + .nanoseconds(Int(drainLimit - spent)), leeway: .nanoseconds(0))
                return
            }
        }
        finish(interrupted: false)
    }

    func finish(interrupted: Bool) {
        guard isStreaming else { return }
        isStreaming = false
        deadline?.cancel()
        deadline = nil
        watchdog?.cancel()
        watchdog = nil
        stoppedAt = nil
        livePower = 0
        let timer = elapsed ?? Elapsed()
        elapsed = nil
        let invalid = interrupted || frameCount < RemoteAudio.minimumFrames || !hasSignal
        let audio = invalid ? [] : pcm
        pcm.removeAll(keepingCapacity: false)
        onFinish?(audio, invalid, timer, latePackets)
    }
}

enum RemoteAudio {
    static let minimumFrames = 512  // Require real input before padding, 32 ms at 16 kHz.
    // Drop only exact digital silence beyond the padding budget. No nonzero
    // sample at either end is discarded, even ±1 after a much louder phrase.
    static func protected(_ samples: [Int16]) -> [Int16] {
        guard samples.count >= minimumFrames, let first = samples.firstIndex(where: { $0 != 0 }),
            let last = samples.lastIndex(where: { $0 != 0 })
        else { return samples }
        let lo = max(0, first - 4800)
        let hi = min(samples.count, last + 1 + 4000)
        let padding = max(0, 3840 - (hi - last - 1))
        if lo == 0 && hi == samples.count && padding == 0 { return samples }
        var result = Array(samples[lo..<hi])
        if padding > 0 { result.append(contentsOf: repeatElement(Int16(0), count: padding)) }
        return result
    }
}
