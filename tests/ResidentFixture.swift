import Foundation

// This test executable doubles as an isolated, deliberately faulty helper. It
// accepts only artificial frames and cannot use a microphone or any URL client.
@main enum ResidentFixture {
    static var root: URL { URL(fileURLWithPath: FileManager.default.currentDirectoryPath) }

    static func serve(_ mode: String) throws {
        precondition(CommandLine.arguments[2] == "--session-v1")
        precondition(ProcessInfo.processInfo.environment["QV_TEST_PRIVATE"] == nil)
        let out = FileHandle.standardOutput
        if mode == "stall" {
            sleep(15)
            return
        }
        if mode == "old" {
            try out.write(contentsOf: Data("QVS0".utf8))
            return
        }
        try out.write(contentsOf: SenseFrames.hello)
        for id in UInt32(1)...8 {
            let audio = try SenseFrames.receive(.standardInput, id: id, limit: SenseFrames.maxAudio)
            guard audio == Data([7, 0, 8, 0]) else { exit(9) }
            var payload = Data(String(id).utf8)
            switch mode {
            case "wrong": try SenseFrames.send(payload, to: out, id: id + 1)
            case "badUTF8": try SenseFrames.send(Data([255]), to: out, id: id)
            case "empty": try SenseFrames.send(Data(), to: out, id: id)
            case "truncated": try out.write(contentsOf: Data([1, 0, 0, 0, 9, 0, 0, 0, 2]))
            case "oversize": try out.write(contentsOf: Data([1, 0, 0, 0, 0, 0, 255, 255]))
            case "exit": return
            default:
                // Fragment the frame across multiple writes.
                payload.insert(contentsOf: [UInt8(id), 0, 0, 0, 1, 0, 0, 0], at: 0)
                for byte in payload { try out.write(contentsOf: Data([byte])) }
                continue
            }
            return
        }
    }

    static func ask(_ mode: String, _ request: SenseReuse = SenseReuse()) throws -> String {
        try request.recognize(
            [7, 8], root: root, model: root.appendingPathComponent(mode), resources: root)
    }

    static func expectCancel(_ request: SenseReuse) throws {
        do {
            _ = try ask("normal", request)
            fatalError("stale request started")
        } catch is CancellationError {}
    }

    static func main() throws {
        if CommandLine.arguments.count == 3 {
            try? serve(URL(fileURLWithPath: CommandLine.arguments[1]).lastPathComponent)
            return
        }
        defer { SenseReuse.shutdown() }
        precondition(SenseFrames.maxAudio == 305 * 16_000 * 2)
        precondition(SenseFrames.maxText == 1_048_576)
        let first = SenseReuse()
        var result = try ask("normal", first)
        precondition(result == "1")
        let second = SenseReuse()
        result = try ask("normal", second)
        precondition(result == "2")
        first.cancel()
        let withdrawn = SenseReuse()
        withdrawn.cancel()
        try expectCancel(withdrawn)
        result = try ask("normal")
        precondition(result == "3")
        try SenseReuse().prepareSingleUse()
        result = try ask("normal")
        precondition(result == "1")
        let queued = SenseReuse()
        SenseReuse.shutdown()
        try expectCancel(queued)
        print("PASS reuse, stale owner, queued cancellation, single-use retirement and session reset")
        for _ in 0..<32 {
            result = try ask("normal")
            precondition(result == "1")
            SenseReuse.shutdown()
        }
        try SenseReuse().prepareSingleUse()
        print("PASS 32 immediate shutdown/restart cycles without a missing exit notification")

        let blocker = Process()
        blocker.environment = [:]
        blocker.executableURL = root.appendingPathComponent("Helpers/QuickVoiceSense")
        blocker.arguments = [root.appendingPathComponent("stall").path, "--session-v1"]
        try SenseWorker.launch(blocker) { try blocker.run() }
        let since = ContinuousClock.now
        do {
            try SenseWorker.launch(Process()) { preconditionFailure("overlapping helpers") }
            preconditionFailure("accepted live predecessor")
        } catch LocalFailure.interrupted {
            let elapsed = since.duration(to: .now)
            precondition(elapsed >= .seconds(1) && elapsed < .seconds(6))
        }
        precondition(blocker.isRunning)
        SenseWorker.discard(blocker)
        result = try ask("normal")
        precondition(result == "1" && !blocker.isRunning)
        print("PASS a live previous helper blocks a second launch, bounded exit wait and recovery")
        for mode in ["old", "wrong", "truncated", "oversize", "badUTF8", "empty", "exit", "stall"] {
            let start = ContinuousClock.now
            do {
                _ = try ask(mode)
                fatalError("malformed frame accepted")
            } catch {
                if mode == "empty" { precondition(error as? LocalFailure == .empty) }
                if mode == "stall" {
                    let elapsed = start.duration(to: .now)
                    precondition(elapsed >= .seconds(4) && elapsed < .seconds(12))
                }
            }
            result = try ask("normal")
            precondition(result == "1")
        }
        try Data([3]).write(to: root.appendingPathComponent("normal"), options: .atomic)
        result = try ask("normal")
        precondition(result == "1")
        try SenseReuse().prepareSingleUse()
        print("PASS fragmented messages, handshake watchdog, wrong ID, size limits, EOF, blank, UTF-8 and file changes")
    }
}
