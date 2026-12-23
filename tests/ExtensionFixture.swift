import Foundation
import Synchronization

private struct ProbeRecognizer: WAVRecognizer {
    let slow: Bool
    func recognize(wav: Data, hints: [String]) async throws -> String {
        check(wav.starts(with: Data("RIFF".utf8)) && hints.isEmpty)
        if slow { try await Task.sleep(for: .seconds(10)) }
        return "扩展结果"
    }
}

@MainActor func checkExtensions(_ samples: [Int16]) async throws {
    let launches = Mutex(0)
    let service = ExtensionService(name: "Probe") {
        launches.withLock { $0 += 1 }
        return ProbeRecognizer(slow: false)
    }
    var disabled = RecognitionExtensions()
    disabled.toggle(.keyboard)
    check(disabled.enabled.isEmpty)
    var options = RecognitionExtensions(services: [.keyboard: service, .remote: service])
    check(options.enabled.isEmpty)
    options.toggle(.remote)
    check(options.selected(for: .keyboard) == nil)
    options.toggle(.keyboard)
    options.toggle(.remote)
    check(options.selected(for: .remote) == nil)
    options.toggle(.remote)
    check(launches.withLock { $0 } == 0)

    for input in [VoiceInput.keyboard(samples), .remote(samples)] {
        for (engine, offline) in [(Engine.apple, false), (.sense, false), (.cloud, true)] {
            reset()
            let t = Trial()
            var hooks = t.events
            hooks.custom = options.selected(for: input.source)
            let before = launches.withLock { $0 }
            _ = try await t.route(engine, offline: offline).transcribe(input, config: AppConfig(), events: hooks)
            t.verify([engine == .cloud ? .apple : engine], [])
            check(launches.withLock { $0 } == before)
        }
        reset()
        let active = Trial()
        var hooks = active.events
        hooks.custom = options.selected(for: input.source)
        let result = try await active.route().transcribe(input, config: AppConfig(), events: hooks)
        check(result == "扩展结果")
        active.verify([], [])
        hooks.allowRequest = { false }
        do {
            _ = try await active.route().transcribe(input, config: AppConfig(), events: hooks)
            check(false)
        } catch is CancellationError {}
    }
    check(launches.withLock { $0 } == 2)
    reset()
    let slow = Trial()
    var hooks = slow.events
    hooks.custom = ExtensionService(name: "Slow") { ProbeRecognizer(slow: true) }
    _ = try await slow.route().transcribe(.keyboard(samples), config: AppConfig(), events: hooks)
    slow.verify([.apple], [])
    print("PASS independent extension consent, lazy factory, revocation, local-only, offline and timeout fallback")
}
