import AudioToolbox
import CoreAudio
import Foundation
import Synchronization

protocol PCMTarget: AnyObject, Sendable {
    @discardableResult func push(_ pcm: [Int16]) -> Bool
    var power: CGFloat { get }
}
extension LocalSession: PCMTarget {}

final class CloudClip: PCMTarget {
    private let buffer = Mutex<[Int16]>([])
    private let level = Mutex<Double>(0)
    var power: CGFloat { CGFloat(level.withLock { $0 }) }
    private let maximumSamples: Int?
    init(maximumSamples: Int? = nil) { self.maximumSamples = maximumSamples }
    var samples: [Int16] { buffer.withLock { $0 } }
    func push(_ pcm: [Int16]) -> Bool {
        let peak = pcm.reduce(0) { max($0, abs(Int($1))) }
        level.withLock { $0 = max($0 * 0.83, min(1, Double(peak) / 8500)) }
        return buffer.withLock { samples in
            if let maximumSamples, pcm.count > maximumSamples - samples.count { return false }
            samples.append(contentsOf: pcm)
            return true
        }
    }
}

// The callback runs on a private serial dispatch queue, never on the main actor.
// Stop keeps the sink open for the final partial packet until the callback fence.
struct PacketContinuity: Sendable {
    private(set) var lastDelivery: UInt64?
    private(set) var incomplete = false
    private var expectedFrame: Double?
    mutating func observe(at now: UInt64, frame: Double?, samples: Int) {
        checkTail(at: now)
        if let frame, let expectedFrame, abs(expectedFrame - frame) > 1 { incomplete = true }
        expectedFrame = frame.map { $0 + Double(samples) }
        lastDelivery = now
    }
    func stalled(at now: UInt64) -> Bool {
        guard let lastDelivery else { return true }
        return now >= lastDelivery && now - lastDelivery >= 2_000_000_000
    }
    mutating func checkTail(at now: UInt64) {
        if let lastDelivery, now > lastDelivery, now - lastDelivery > 350_000_000 { incomplete = true }
    }
}

struct MicrophoneStop: Sendable {
    let stopStatus: OSStatus
    let disposeStatus: OSStatus
    let failed: Bool
    let queueLost: Bool
    let packetCount: Int
    let acceptedPackets: Int
    let gap: Bool
    let disconnected: Bool

    var hasAudio: Bool { acceptedPackets > 0 }
    var incomplete: Bool {
        gap || failed || queueLost || disconnected || stopStatus != noErr || disposeStatus != noErr
            || acceptedPackets != packetCount
    }
}

private final class MicSink: Sendable {
    struct State: Sendable {
        var closing = false
        var failed = false
        var queueLost = false
        var packetCount = 0
        var acceptedPackets = 0
        var sealed = false
        var timing = PacketContinuity()
    }
    let state = Mutex(State())
    let session: any PCMTarget
    let failure: @Sendable () -> Void

    init(_ session: any PCMTarget, failure: @escaping @Sendable () -> Void) {
        self.session = session
        self.failure = failure
    }

    func fail(queueLost: Bool = false) {
        let first = state.withLock { s in
            if s.failed {
                if !queueLost { s.queueLost = false }
                return false
            }
            s.queueLost = queueLost
            s.failed = true
            return true
        }
        if first { failure() }
    }

    // Recheck the most recent packet under the same lock that claims the failure.
    func checkProgress(at now: UInt64) -> Bool {
        let stalled = state.withLock { s in
            guard !s.closing, !s.failed, s.timing.stalled(at: now) else { return false }
            s.failed = true
            return true
        }
        if stalled { failure() }
        return !stalled
    }

    func capture(_ queue: AudioQueueRef, _ buffer: AudioQueueBufferRef, _ stamp: AudioTimeStamp) {
        guard !state.withLock({ $0.sealed }) else { return }
        let bytes = Int(buffer.pointee.mAudioDataByteSize)
        guard bytes >= 0, bytes % 2 == 0, bytes <= Int(buffer.pointee.mAudioDataBytesCapacity) else {
            fail()
            return
        }
        if bytes > 0 {
            let ptr = buffer.pointee.mAudioData.assumingMemoryBound(to: Int16.self)
            let samples = Array(UnsafeBufferPointer(start: ptr, count: bytes / 2))
            let accepted = session.push(samples)
            state.withLock { s in
                s.packetCount += 1
                if accepted { s.acceptedPackets += 1 }
                s.timing.observe(
                    at: DispatchTime.now().uptimeNanoseconds,
                    frame: stamp.mFlags.contains(.sampleTimeValid) ? stamp.mSampleTime : nil, samples: samples.count)
            }
            guard accepted else {
                fail()
                return
            }
        }
        if !state.withLock({ $0.closing }) {
            let code = AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            if code != noErr && !state.withLock({ $0.closing }) { fail(queueLost: true) }
        }
    }

    func create(_ format: inout AudioStreamBasicDescription, callbacks: DispatchQueue) throws -> AudioQueueRef {
        var handle: AudioQueueRef?
        let status = AudioQueueNewInputWithDispatchQueue(&handle, &format, 0, callbacks) {
            [self] queue, buffer, stamp, _, _ in
            capture(queue, buffer, stamp.pointee)
        }
        guard status == noErr, let handle else { throw LocalFailure.capture }
        return handle
    }
}

@MainActor
final class LiveMicrophone {
    private(set) var lastStop: MicrophoneStop?
    var incomplete: Bool { lastStop?.incomplete ?? false }
    private let callbacks = DispatchQueue(label: "org.quickvoice.community.pcm", qos: .userInitiated)
    private var queue: AudioQueueRef?
    private var sink: MicSink?
    private var monitor: Task<Void, Never>?

    func start(_ session: any PCMTarget, deviceUID: String?, failure: @escaping @Sendable () -> Void) throws {
        guard queue == nil else { throw LocalFailure.capture }
        lastStop = nil
        let sink = MicSink(session, failure: failure)
        var format = AudioStreamBasicDescription(
            mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
            mBitsPerChannel: 16, mReserved: 0)
        let handle = try sink.create(&format, callbacks: callbacks)
        self.sink = sink
        queue = handle
        do {
            if let deviceUID {
                let value = deviceUID as CFString
                let size = UInt32(MemoryLayout<Unmanaged<CFString>>.size)
                var ref = Unmanaged.passUnretained(value)
                let code = withExtendedLifetime(value) {
                    AudioQueueSetProperty(handle, kAudioQueueProperty_CurrentDevice, &ref, size)
                }
                guard code == noErr else { throw LocalFailure.device }
            }
            // Each 320-byte packet is 10 ms, with free buffers for scheduler jitter.
            for _ in 0..<8 {
                var buffer: AudioQueueBufferRef?
                guard AudioQueueAllocateBuffer(handle, 320, &buffer) == noErr, let buffer,
                    AudioQueueEnqueueBuffer(handle, buffer, 0, nil) == noErr
                else { throw LocalFailure.capture }
            }
            guard AudioQueueStart(handle, nil) == noErr else { throw LocalFailure.capture }
            monitor = Task {
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, sink.checkProgress(at: DispatchTime.now().uptimeNanoseconds) else {
                        return
                    }
                }
            }
        } catch {
            _ = stop()
            throw error
        }
    }

    @discardableResult
    func stop(disconnected: Bool = false) -> Bool {
        guard let handle = queue, let sink else { return false }
        monitor?.cancel()
        monitor = nil
        sink.state.withLock { $0.closing = true }
        let status = AudioQueueStop(handle, true)
        // Fence pending packets and seal the sink even if the device refuses to stop.
        let final = callbacks.sync {
            sink.state.withLock { s in
                s.sealed = true
                s.timing.checkTail(at: DispatchTime.now().uptimeNanoseconds)
                return s
            }
        }
        queue = nil
        self.sink = nil
        let disposed = AudioQueueDispose(handle, status != noErr)
        let report = MicrophoneStop(
            stopStatus: status, disposeStatus: disposed, failed: final.failed, queueLost: final.queueLost,
            packetCount: final.packetCount, acceptedPackets: final.acceptedPackets, gap: final.timing.incomplete,
            disconnected: disconnected)
        lastStop = report
        return report.hasAudio
    }
}
