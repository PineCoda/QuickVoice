#if QV_SENSE_REUSE
    import Foundation
    import Synchronization

    // Only on the serial recognition queue. Keep the channel, never an utterance.
    // Shutdown can run on any thread and must not wait behind a pipe read.
    final class SenseReuse: Sendable {
        private struct Stamp: Equatable {
            let path: URL
            let file: ino_t
            let device: dev_t
            let size: off_t
            let changed: Int
            let nanos: Int

            init(_ url: URL) throws {
                var s = stat()
                guard lstat(url.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG else {
                    throw LocalFailure.interrupted
                }
                path = url
                file = s.st_ino
                device = s.st_dev
                size = s.st_size
                changed = s.st_ctimespec.tv_sec
                nanos = s.st_ctimespec.tv_nsec
            }
        }

        private final class Channel: Sendable {
            let process = Process()
            let input = Pipe()
            let output = Pipe()
            let stamps: [Stamp]

            init(_ stamps: [Stamp], helper: URL, model: URL, resources: URL) throws {
                self.stamps = stamps
                guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else {
                    throw LocalFailure.unsupported
                }
                process.executableURL = helper
                process.currentDirectoryURL = resources
                process.arguments = [model.path, "--session-v1"]
                process.environment = [:]
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                try SenseWorker.launch(process) { try process.run() }
            }
        }

        private struct State {
            var generation: UInt64 = 0
            var owner: UUID?
            var channel: Channel?
            var sequence: UInt32 = 0
            var idleUntil: ContinuousClock.Instant?
            var handshake = false

            mutating func stop() {
                if let old = channel { SenseWorker.discard(old.process) }
                channel = nil
                handshake = false
                sequence = 0
                owner = nil
                idleUntil = nil
            }
        }

        private static let pool = Mutex(State())
        private let generation = pool.withLock { $0.generation }
        private let cancelled = Mutex(false)
        private let token = UUID()

        static func shutdown() {
            pool.withLock {
                $0.generation &+= 1
                $0.stop()
            }
        }

        func cancel() {
            cancelled.withLock { $0 = true }
            Self.stop(owner: token)
        }

        private static func stop(owner: UUID) {
            pool.withLock { if $0.owner == owner { $0.stop() } }
        }

        private func check(_ state: borrowing State) throws {
            guard state.generation == generation, !cancelled.withLock({ $0 }) else { throw CancellationError() }
        }

        // Claim a warm process atomically so a stale idle timer cannot interrupt a new request.
        private func prepare(reusing stamps: [Stamp]?) throws -> (Channel, UInt32)? {
            try Self.pool.withLock { state in
                try check(state)
                guard let old = state.channel else { return nil }
                guard old.process.isRunning, old.stamps == stamps,
                    let expiry = state.idleUntil, expiry > .now, state.sequence < .max
                else {
                    state.stop()
                    return nil
                }
                state.owner = token
                state.sequence += 1
                state.idleUntil = nil
                return (old, state.sequence)
            }
        }

        func prepareSingleUse() throws {
            _ = try prepare(reusing: nil)
        }

        private func watchdog(handshake: Bool) {
            DispatchQueue.global().asyncAfter(deadline: .now() + (handshake ? 5 : 65)) { [token] in
                Self.pool.withLock { state in
                    guard state.owner == token, state.idleUntil == nil else { return }
                    if !handshake || state.handshake { state.stop() }
                }
            }
        }

        func recognize(_ pcm: [Int16], root: URL, model: URL, resources: URL) throws -> String {
            let helper = root.appendingPathComponent("Helpers/QuickVoiceSense")
            let files =
                [
                    helper, model, resources.appendingPathComponent("tokens.txt"),
                    resources.appendingPathComponent("silero_vad.int8.onnx"),
                ]
                + SenseRuntime.libraries.map { root.appendingPathComponent("Frameworks/" + $0.0) }
            let stamps = try files.map(Stamp.init)
            let channel: Channel
            let id: UInt32
            if let existing = try prepare(reusing: stamps) {
                (channel, id) = existing
            } else {
                channel = try Channel(stamps, helper: helper, model: model, resources: resources)
                id = 1
                do {
                    try Self.pool.withLock { state in
                        try check(state)
                        state.channel = channel
                        state.owner = token
                        state.sequence = id
                        state.handshake = true
                    }
                } catch {
                    SenseWorker.discard(channel.process)
                    throw error
                }
            }

            var release = true
            defer { if release { Self.stop(owner: token) } }
            let reader = channel.output.fileHandleForReading
            watchdog(handshake: false)
            if id == 1 {
                watchdog(handshake: true)
                guard try SenseFrames.read(reader, count: 4) == SenseFrames.hello else {
                    throw LocalFailure.interrupted
                }
            }
            try Self.pool.withLock { state in
                try check(state)
                guard state.owner == token else { throw LocalFailure.interrupted }
                state.handshake = false
            }
            try pcm.withUnsafeBytes {
                try SenseFrames.send(Data($0), to: channel.input.fileHandleForWriting, id: id)
            }
            let data = try SenseFrames.receive(reader, id: id, limit: SenseFrames.maxText)
            guard !data.isEmpty else { throw LocalFailure.empty }
            guard let text = String(data: data, encoding: .utf8), try files.map(Stamp.init) == stamps else {
                throw LocalFailure.interrupted
            }
            try Self.pool.withLock { state in
                try check(state)
                guard state.owner == token else { throw CancellationError() }
                state.idleUntil = .now + .seconds(60)
            }
            // A stale timer captures only a random request token, never a process or PCM.
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) { [token] in Self.stop(owner: token) }
            release = false
            return text
        }

        // A failed integrity check must also discard a previously cached model.
        func invalidateIfCurrent() {
            Self.pool.withLock { if $0.generation == generation { $0.stop() } }
        }
    }
#endif
