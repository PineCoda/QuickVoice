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
    private let child = Process()
    private let stopped = Mutex(false)

    private func cancel() {
        stopped.withLock { cancelled in
            cancelled = true
            if child.isRunning { child.terminate() }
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
        try stopped.withLock { cancelled in
            guard !cancelled else { throw CancellationError() }
            try child.run()
        }
        defer {
            try? writer.close()
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        try writer.write(contentsOf: pcm.withUnsafeBytes { Data($0) })
        try writer.close()
        let data = try result.fileHandleForReading.readToEnd() ?? Data()
        child.waitUntilExit()
        guard !stopped.withLock({ $0 }) else { throw CancellationError() }
        if child.terminationStatus == 3 { throw LocalFailure.empty }
        guard child.terminationReason == .exit, child.terminationStatus == 0,
            let text = String(data: data, encoding: .utf8), !text.isEmpty
        else { throw LocalFailure.interrupted }
        return text
    }
}
