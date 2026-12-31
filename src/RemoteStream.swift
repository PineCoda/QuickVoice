import Foundation

// A remote release stops the hardware. Only drain notifications already in
// transit for the same session. No post-release MIC_OPEN or host microphone.
@MainActor
final class RemoteStream {
    // Only cloud turns with a backlog or late packets get extra drain time.
    // Deadlines are always measured from release and are half-open.
    static let drainNanos: UInt64 = 60_000_000
    private static let quietNanos: UInt64 = 48_000_000
    private static let maximumDrain: UInt64 = 180_000_000
    private static let frameNanos: UInt64 = 62_500  // 16 kHz
    private static let stallMargin: UInt64 = 16_000_000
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
    private static let idle: UInt64 = 45_000_000_000
    private static let ceiling: UInt64 = 300_000_000_000
    private static let maxFrames = 300 * 16_000
    private var began: UInt64 = 0
    private var lastPacket: UInt64 = 0
    private var frozenAt: UInt64?
    private var warned = false
    enum Notice { case nearLimit, incomplete }
    var onNotice: ((Notice) -> Void)?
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
        began = now()
        lastPacket = began
        frozenAt = nil
        warned = false
        let ticket = generation
        // One sleeper per turn. Receiving audio only advances the idle deadline.
        watchdog = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.checkDeadline(ticket: ticket) {
                do { try await Task.sleep(nanoseconds: delay) } catch { return }
            }
        }
    }

    private var valid: Bool { frameCount >= RemoteAudio.minimumFrames && hasSignal }

    // Holding the accepted prefix never synthesizes a release or starts transcription.
    func holdPrefix(at instant: UInt64? = nil) {
        guard isStreaming, frozenAt == nil else { return }
        frozenAt = instant ?? now()
        livePower = 0
        onNotice?(.incomplete)
    }

    private var cutoff: UInt64 { min(lastPacket + Self.idle, began + Self.ceiling) }

    func checkDeadline(ticket: UInt64) -> UInt64? {
        guard isStreaming, !isDraining, generation == ticket else { return nil }
        let t = now()
        let limit = began + Self.ceiling
        if frozenAt == nil {
            let due = cutoff
            if t < due {
                let warning = limit - 10_000_000_000
                if !warned && t >= warning {
                    warned = true
                    onNotice?(.nearLimit)
                }
                return (warned ? due : min(due, warning)) - t
            }
            if valid { holdPrefix(at: due) }
        }
        if let frozenAt, valid, t < frozenAt + Self.idle { return frozenAt + Self.idle - t }
        onTimeout?()
        if isStreaming && generation == ticket { finish(interrupted: true) }
        return nil
    }

    func receive(_ data: Data) {
        guard isStreaming, frozenAt == nil, !data.isEmpty else { return }
        let arrival = now()
        if let start = stoppedAt {
            let t = arrival
            guard t >= start && t - start < drainLimit else {
                finish(interrupted: false)
                return
            }
            if latePackets == 0 { firstLateMs = Int((t - start) / 1_000_000) }
            latePackets += 1
            if extendCloudTail {
                // A delayed full-sized notification may be followed by another burst.
                // Allow two packet periods, capped at 64 ms, never beyond the absolute cap.
                let duration = UInt64(min(data.count, 256)) * 2 * Self.frameNanos
                let quiet = t - start >= Self.quietNanos ? max(Self.quietNanos, 2 * duration) : Self.quietNanos
                drainLimit = min(Self.maximumDrain, max(drainLimit, t - start + quiet))
            }
        } else if arrival >= cutoff {
            _ = checkDeadline(ticket: generation)
            return
        }
        if data.count > (Self.maxFrames - frameCount) / 2 {
            holdPrefix()
            return
        }
        lastPacket = arrival
        if firstPacket == nil && stoppedAt == nil { firstPacket = arrival }
        packets += 1
        let samples = decoder.decode(data)
        frameCount += samples.count
        if !hasSignal { hasSignal = samples.contains { $0 != 0 } }
        if onChunk?(samples) != true { pcm.append(contentsOf: samples) }
        let energy = samples.reduce(0.0) { sum, x in
            let v = Double(x) / 32768
            return sum + v * v
        }
        if frozenAt == nil { livePower = CGFloat(min(1, sqrt(energy / Double(samples.count)) * 5)) }
    }

    private func cloudDrain(at release: UInt64) -> UInt64 {
        guard extendCloudTail, frozenAt == nil, let firstPacket, release >= firstPacket,
            release >= lastPacket, packets > 0
        else { return Self.drainNanos }
        let audio = UInt64(frameCount) * Self.frameNanos
        let interval = release - firstPacket
        guard interval > audio else { return Self.drainNanos }
        let deficit = interval - audio
        let initial: UInt64 = deficit >= 32_000_000 ? 120_000_000 : Self.drainNanos
        // A gap earlier in a long recording need not mean anything is pending now.
        // Require a recent stall as well as an established packet cadence.
        guard packets >= 8, audio >= 250_000_000, deficit >= Self.stallMargin,
            release - lastPacket >= audio / UInt64(packets) + Self.stallMargin
        else { return initial }
        return min(Self.maximumDrain, max(initial, Self.drainNanos + deficit))
    }

    func released() {
        guard isStreaming, !isDraining else { return }
        // Count the drain in user-visible stop-to-paste latency.
        elapsed = Elapsed()
        let release = now()
        // Use the same half-open confirmation window whichever callback runs first.
        if release >= (frozenAt ?? cutoff) + Self.idle {
            finish(interrupted: true)
            return
        }
        if release >= cutoff && frozenAt == nil { holdPrefix(at: cutoff) }
        stoppedAt = release
        drainLimit = cloudDrain(at: release)
        delayed = drainLimit > Self.drainNanos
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
        let invalid = interrupted || !isDraining || !valid
        isStreaming = false
        deadline?.cancel()
        deadline = nil
        watchdog?.cancel()
        watchdog = nil
        stoppedAt = nil
        livePower = 0
        let timer = elapsed ?? Elapsed()
        elapsed = nil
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
