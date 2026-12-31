import Foundation
import Synchronization

/// Serial execution bounds peak model memory. No file, environment or argument carries speech.
final class SenseWorker: Sendable {
    static let contents = Bundle.main.bundleURL.appendingPathComponent("Contents")
    static let supported = hasResources(in: contents)
    static var ready: Bool { supported && SenseModel.shared.status != .missing && SenseRuntime.shared.available }

    static func hasResources(in root: URL) -> Bool {
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: root.appendingPathComponent("Helpers/QuickVoiceSense").path)
            && ["silero_vad.int8.onnx", "tokens.txt"].allSatisfy {
                fm.isReadableFile(atPath: root.appendingPathComponent("Resources/SenseVoice/" + $0).path)
            }
    }

    static func hasRuntime(in root: URL) -> Bool {
        hasResources(in: root)
            && SenseRuntime.libraries.allSatisfy {
                FileManager.default.isReadableFile(atPath: root.appendingPathComponent("Frameworks/" + $0.0).path)
            }
    }

    private static let queue = DispatchQueue(label: "QuickVoice.SenseVoice", qos: .userInitiated)
    #if QV_SENSE_REUSE
        @TaskLocal static var allowReuse = false
        private let reuse = SenseWorker.allowReuse
        private let resident = SenseReuse()
    #endif

    static func releaseModel() {
        #if QV_SENSE_REUSE
            SenseReuse.shutdown()
        #endif
    }

    // Both paths launch only on the serial recognition queue. Arm the observer
    // before run(). Never use an unbounded cross-queue waitUntilExit after exit.
    private static let active = Mutex<(process: Process, exit: DispatchGroup)?>(nil)

    private static func forget(_ process: Process) {
        active.withLock { if $0?.process === process { $0 = nil } }
    }

    @discardableResult
    static func launch(_ process: Process, start: () throws -> Void) throws -> DispatchGroup {
        // A timeout never authorizes another model. The old record stays until
        // termination is confirmed, including a cancelled startup or failed write.
        if let previous = active.withLock({ $0 }), !didExit(previous.process, previous.exit) {
            throw LocalFailure.interrupted
        }
        let exit = DispatchGroup()
        exit.enter()
        process.terminationHandler = { finished in
            forget(finished)
            exit.leave()
        }
        active.withLock { $0 = (process, exit) }
        do {
            try start()
        } catch {
            forget(process)
            throw error
        }
        return exit
    }

    static func didExit(_ process: Process, _ exit: DispatchGroup) -> Bool {
        !process.isRunning || exit.wait(timeout: .now() + 2) == .success || !process.isRunning
    }

    // Use only our own Process object. A suspended helper cannot handle SIGTERM,
    // EOF or alarm. Do not depend on a delayed closure surviving application quit.
    static func discard(_ process: Process) {
        guard process.isRunning, process.processIdentifier > 0 else { return }
        _ = Darwin.kill(process.processIdentifier, SIGKILL)
    }

    private let child = Process()
    private let stopped = Mutex(false)

    private func cancel() {
        #if QV_SENSE_REUSE
            resident.cancel()
        #endif
        stopped.withLock { cancelled in
            cancelled = true
            Self.discard(child)
        }
    }

    func recognize(_ pcm: [Int16]) async throws -> String {
        try Task.checkCancellation()
        let answer: String = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                Self.queue.async {
                    continuation.resume(with: Result { try self.run(pcm) })
                }
            }
        } onCancel: {
            self.cancel()
        }
        try Task.checkCancellation()
        return answer
    }

    private func run(_ pcm: [Int16]) throws -> String {
        guard Self.supported else { throw SenseModel.Failure.missing }
        #if QV_SENSE_REUSE
            guard !stopped.withLock({ $0 }) else { throw CancellationError() }
            if reuse, !pcm.isEmpty, pcm.count <= SenseFrames.maxAudio / 2 {
                do {
                    return try resident.recognize(
                        pcm, root: SenseRuntime.shared.verifiedRoot(), model: SenseModel.shared.verifiedFile(),
                        resources: Self.contents.appendingPathComponent("Resources/SenseVoice"))
                } catch {
                    if error is CancellationError || stopped.withLock({ $0 }) { throw CancellationError() }
                    resident.invalidateIfCurrent()
                    if error is LocalFailure || error is SenseModel.Failure { throw error }
                    throw LocalFailure.interrupted
                }
            }
            try resident.prepareSingleUse()
        #endif
        let root = try SenseRuntime.shared.verifiedRoot()
        let source = Pipe()
        let result = Pipe()
        let writer = source.fileHandleForWriting
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw LocalFailure.unsupported }
        child.executableURL = root.appendingPathComponent("Helpers/QuickVoiceSense")
        child.currentDirectoryURL = Self.contents.appendingPathComponent("Resources/SenseVoice")
        child.arguments = [try SenseModel.shared.verifiedFile().path]
        child.environment = [:]
        child.standardInput = source
        child.standardOutput = result
        child.standardError = FileHandle.nullDevice
        let exit = try Self.launch(child) {
            try stopped.withLock { cancelled in
                guard !cancelled else { throw CancellationError() }
                try child.run()
            }
        }
        // The normal helper has its own 65-second alarm. This also covers a stopped child.
        DispatchQueue.global().asyncAfter(deadline: .now() + 70) { [weak child] in
            if let child { Self.discard(child) }
        }
        defer {
            try? writer.close()
            Self.discard(child)
        }
        try writer.write(contentsOf: pcm.withUnsafeBytes { Data($0) })
        try writer.close()
        let data = try result.fileHandleForReading.readToEnd() ?? Data()
        guard Self.didExit(child, exit) else { throw LocalFailure.interrupted }
        guard !stopped.withLock({ $0 }) else { throw CancellationError() }
        if child.terminationStatus == 3 { throw LocalFailure.empty }
        guard child.terminationReason == .exit, child.terminationStatus == 0,
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { throw LocalFailure.interrupted }
        return text
    }
}
