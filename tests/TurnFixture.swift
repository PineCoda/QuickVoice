import Cocoa

@MainActor enum FocusGate {
    static var context = OptionTap.Context(frontmost: 22, clicksAndScrolls: 0)
    static var downs: UInt32 = 0
    static var ups: UInt32 = 0
    static var modifiers: NSEvent.ModifierFlags = []
    static var clickDuringCommit = false
    static var unknown = false
    static var held = false
    static var waiting: CheckedContinuation<Bool, Never>?
    static func check() async -> Bool {
        guard held else { return !unknown }
        return await withCheckedContinuation { waiting = $0 }
    }
    static func release() {
        held = false
        waiting?.resume(returning: true)
        waiting = nil
    }
}

extension AppDelegate {
    func exerciseTurnIsolation() async throws {
        var count = PasteHelper.calls
        let pcm = [Int16](repeating: 660, count: 16_000)
        config.openaiApiKey = "fixture"
        config.mode = .fast
        engine = .cloud
        reset()
        func emit(_ key: UInt16, _ type: NSEvent.EventType, _ time: TimeInterval, flags: NSEvent.ModifierFlags = []) {
            FocusGate.context.keyChanges &+= 1
            let e = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags,
                timestamp: time, windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: key)!
            routeKey(e, local: false)
        }
        for unknown in [false, true] {
            FocusGate.unknown = unknown
            for scenario in [
                "short", "long", "hidFirst", "hidAhead", "systemAhead", "noHID", "ordinaryF5", "otherKey", "reconnect",
                "lost", "noBLE", "missingUp", "pointer", "switch", "extraF5", "extraUp", "modifier",
            ] {
                let expected = ["short", "long", "hidFirst", "hidAhead", "systemAhead"].contains(scenario)
                remoteF5.snapshot = RemoteF5.State()
                if ["hidFirst", "hidAhead"].contains(scenario) { remoteF5.snapshot?.edge(true) }
                SimulatedKeyboard.pressed = ["hidFirst", "systemAhead"].contains(scenario) ? [96] : []
                startSession(.remote)
                precondition(turn.deviceTurn != nil)
                let baseline = turn.startContext!
                if !["hidFirst", "systemAhead"].contains(scenario) {
                    FocusGate.downs &+= 1
                    FocusGate.context.keyChanges &+= 1
                    if !["ordinaryF5", "noHID"].contains(scenario) { remoteF5.snapshot?.edge(true) }
                }
                if scenario == "systemAhead" { remoteF5.snapshot?.edge(true) }
                SimulatedKeyboard.pressed = []
                if scenario == "long" {
                    for _ in 0..<113 { remoteF5.snapshot?.edge(true) }
                    precondition(turn.sameInputDuringPreparation(from: baseline, to: FocusGate.context))
                }
                if scenario == "noHID" { remoteF5.snapshot = nil }
                if scenario != "noBLE" { turn.noteRemoteRelease() }
                if scenario != "missingUp" { remoteF5.snapshot?.edge(false) }
                FocusGate.ups &+= 1
                FocusGate.context.keyChanges &+= 1
                let previousKeys = diagnostics.remoteBlocks[.keys, default: 0]
                let previousModifiers = diagnostics.remoteBlocks[.modifiers, default: 0]
                if scenario == "otherKey" { emit(12, .keyDown, 0.0) }
                if scenario == "extraUp" {
                    FocusGate.ups &+= 1
                    FocusGate.context.keyChanges &+= 1
                }
                if scenario == "extraF5" {
                    remoteF5.snapshot?.edge(true)
                    remoteF5.snapshot?.edge(false)
                }
                if scenario == "reconnect" { remoteF5.snapshot?.generation &+= 1 }
                if scenario == "lost" { remoteF5.stop() }
                if scenario == "modifier" { emit(56, .flagsChanged, 0.1, flags: .shift) }
                if scenario == "switch" { inputEpoch += 1 }
                if scenario == "pointer" {
                    FocusGate.context = OptionTap.Context(
                        frontmost: 22, clicksAndScrolls: baseline.clicksAndScrolls &+ 1,
                        keyChanges: FocusGate.context.keyChanges)
                }
                turn.remoteAudioMs = scenario == "long" ? 9854 : 1000
                submit(.remote(pcm), elapsed: Elapsed())
                await pending?.value
                if expected { count += 1 }
                precondition(PasteHelper.calls == count && turn.deviceTurn == nil, scenario)
                if scenario == "otherKey" {
                    precondition(diagnostics.remoteBlocks[.modifiers, default: 0] == previousModifiers)
                    precondition(diagnostics.remoteBlocks[.keys, default: 0] == previousKeys + 1)
                }
                if scenario == "modifier" {
                    precondition(diagnostics.remoteBlocks[.modifiers, default: 0] == previousModifiers + 1)
                }
                remoteF5.stop()
            }
        }
        print("PASS BLE alone controls recording, device F5 isolation, 113 repeats and physical keyboard veto")
        // Exercise ordering on the production device path without sampling timers.
        for unknown in [true, false] {
            FocusGate.unknown = unknown
            for duration in [1000, 9854, 30000] {
                for scenario in [
                    "counterFirst", "releaseFirst", "early", "late", "noDevice", "lostPress", "noBLE", "held",
                    "extraDown", "extraUp", "duplicate", "repress", "modifier", "otherKey", "click", "switch", "stale",
                    "wrongUp",
                ] {
                    remoteF5.snapshot = scenario == "noDevice" ? nil : RemoteF5.State()
                    SimulatedKeyboard.pressed = []
                    startSession(.remote)
                    let baseline = turn.startContext!
                    turn.remoteAudioMs = duration
                    FocusGate.downs &+= 1
                    FocusGate.context.keyChanges &+= 1
                    if scenario == "counterFirst" || scenario == "lostPress" {
                        precondition(turn.sameInputDuringPreparation(from: baseline, to: FocusGate.context))
                    }
                    if scenario != "lostPress" { remoteF5.snapshot?.edge(true) }
                    if scenario == "early" { remoteF5.snapshot?.edge(false) }
                    if scenario == "releaseFirst" { turn.noteRemoteRelease() }
                    if scenario != "wrongUp" { FocusGate.ups &+= 1 }
                    FocusGate.context.keyChanges &+= 1
                    if scenario != "held" && scenario != "late" { remoteF5.snapshot?.edge(false) }
                    if scenario == "early" {
                        precondition(
                            turn.sameInputDuringPreparation(from: baseline, to: FocusGate.context),
                            "focus before BLE release")
                        precondition(turn.remoteCredit() == 0)
                    }
                    if scenario != "noBLE" { turn.noteRemoteRelease() }
                    if scenario == "late" {
                        precondition(
                            turn.sameInputDuringPreparation(from: baseline, to: FocusGate.context),
                            "focus before HID release")
                        precondition(turn.remoteCredit() == 0)
                        remoteF5.snapshot?.edge(false)
                    }
                    switch scenario {
                    case "extraDown":
                        FocusGate.downs &+= 1
                        FocusGate.context.keyChanges &+= 1
                    case "extraUp":
                        FocusGate.ups &+= 1
                        FocusGate.context.keyChanges &+= 1
                    case "duplicate":
                        remoteF5.snapshot?.edge(true)
                        remoteF5.snapshot?.edge(false)
                    case "repress": remoteF5.snapshot?.edge(true)
                    case "modifier": emit(56, .flagsChanged, 0.1, flags: .shift)
                    case "otherKey": emit(12, .keyUp, 0.1)
                    case "click":
                        FocusGate.context = OptionTap.Context(
                            frontmost: 22, clicksAndScrolls: baseline.clicksAndScrolls &+ 1,
                            keyChanges: FocusGate.context.keyChanges)
                    case "switch": inputEpoch += 1
                    case "stale": remoteF5.snapshot?.generation &+= 1
                    default: break
                    }
                    let expected = ["counterFirst", "releaseFirst", "early", "late"].contains(scenario)
                    if scenario != "switch" {
                        let valid = turn.sameInputDuringPreparation(from: baseline, to: FocusGate.context)
                        let incomplete = ["lostPress", "noBLE", "held", "wrongUp"].contains(scenario)
                        precondition(valid == (expected || incomplete), "late focus snapshot: " + scenario)
                        if incomplete { precondition(turn.remoteCredit() == 0) }
                    }
                    submit(.remote(pcm), elapsed: Elapsed())
                    await pending?.value
                    if expected {
                        count += 1
                        precondition(turn.sameInputDuringPreparation(from: baseline, to: FocusGate.context))
                        var extra = FocusGate.context
                        extra.keyChanges &+= 1
                        precondition(!turn.sameInputDuringPreparation(from: baseline, to: extra))
                    }
                    precondition(PasteHelper.calls == count, scenario)
                }
            }
        }
        precondition(
            diagnostics.remoteBlocks[.app, default: 0] > 0 && diagnostics.remoteBlocks[.pointer, default: 0] > 0)
        precondition(diagnostics.remoteBlocks[.deviceMismatch, default: 0] > 0)
        print("PASS missing AppKit release, BLE/HID order, extra input, stale identity and lost device")
        print("PASS late focus snapshot after verified release; reject stale, extra and missing edges")
        for event in ["lateHID", "missingHID", "reconnect", "otherKey"] {
            FocusGate.held = true
            remoteF5.snapshot = RemoteF5.State()
            startSession(.remote)
            turn.remoteAudioMs = 8600
            remoteF5.snapshot?.edge(true)
            FocusGate.downs &+= 1
            FocusGate.ups &+= 1
            FocusGate.context.keyChanges &+= 2
            turn.noteRemoteRelease()
            submit(.remote(pcm), elapsed: Elapsed())
            let request = pending
            for _ in 0..<200 where FocusGate.waiting == nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(FocusGate.waiting != nil)
            if event == "reconnect" { remoteF5.snapshot?.generation &+= 1 }
            if event == "otherKey" { emit(12, .keyDown, 0.1) }
            if event != "missingHID" { remoteF5.snapshot?.edge(false) }
            FocusGate.release()
            await request?.value
            if event == "lateHID" { count += 1 }
            precondition(PasteHelper.calls == count, "during focus check: " + event)
        }
        print("PASS late device release during focus check without waiting or retry")
        var durations = InputDiagnostics()
        durations.remote(total: 1, tail: 0, first: nil, audio: 5000, drain: 60, delayed: false)
        durations.remoteDelivery(audioMs: 4999, sent: true)
        durations.remoteDelivery(audioMs: 5000, sent: false)
        durations.remoteDelivery(audioMs: 9854, sent: true)
        precondition(durations.summary.contains("不足 5 秒 1/1，至少 5 秒 1/2"))
        print("PASS F5 counter before state, 1s 9.854s 30s, missing evidence and extra input rejected")
        print("PASS independent BLE control and exact F5 pair, both focus paths and interaction vetoes")
        SimulatedKeyboard.pressed = []
        remoteF5.snapshot = RemoteF5.State()
        startSession(.remote)
        turn.noteRemoteRelease()
        startSession(.keyboard)
        precondition(turn.deviceTurn == nil)
        emit(96, .keyUp, ProcessInfo.processInfo.systemUptime)
        let keyboardInput = VoiceInput.keyboard(pcm)
        submit(keyboardInput, elapsed: Elapsed())
        await pending?.value
        precondition(PasteHelper.calls == count)
        print("PASS remote F5 release only in both focus paths, other interactions and cross-turn rejection")
        reset()
        for unknown in [true, false] {
            FocusGate.unknown = unknown
            for event in ["click", "scroll", "key", "switch", "stable"] {
                startSession(.remote)
                switch event {
                case "click", "scroll":
                    FocusGate.context = OptionTap.Context(
                        frontmost: 22, clicksAndScrolls: FocusGate.context.clicksAndScrolls + 1)
                case "key": FocusGate.context.keyChanges += 1
                case "switch": inputEpoch += 1
                default: count += 1
                }
                submit(.remote(pcm), elapsed: Elapsed())
                await pending?.value
                precondition(PasteHelper.calls == count, event)
                if event == "stable" && unknown { precondition(statusLine == "已发送，请看输入框") }
            }
        }
        FocusGate.unknown = false
        FocusGate.context = OptionTap.Context(frontmost: 22, clicksAndScrolls: 0)
        print("PASS uncertain focus only sends once without app switch, click, scroll or key")
        reset()
        FocusGate.held = true
        startSession(.remote)
        submit(.remote(pcm), elapsed: Elapsed())
        let waiting = pending
        for _ in 0..<200 where FocusGate.waiting == nil { try await Task.sleep(for: .milliseconds(5)) }
        precondition(FocusGate.waiting != nil)
        var fallbacks = PasteHelper.fallbacks.count
        secureInput = true
        FocusGate.release()
        await waiting?.value
        precondition(PasteHelper.calls == count && PasteHelper.fallbacks.count == fallbacks)
        precondition(statusLine.contains("受保护") && !recent.options.isEmpty)
        secureInput = false
        resetRecent()
        startSession(.remote)
        secureInput = true
        try await Task.sleep(for: .milliseconds(400))
        precondition(!isRecording && pending == nil && turn.securityWatch == nil)
        secureInput = false
        print("PASS secure input during recording and pending result blocks paste and clipboard")
        reset()
        startSession(.remote)
        inputEpoch &+= 1
        fallbacks += 1
        submit(.remote(pcm), elapsed: Elapsed())
        await pending?.value
        precondition(PasteHelper.calls == count && PasteHelper.fallbacks.count == fallbacks)
        FocusGate.held = true
        startSession(.remote)
        submit(.remote(pcm), elapsed: Elapsed())
        let clicked = pending
        for _ in 0..<200 where FocusGate.waiting == nil { try await Task.sleep(for: .milliseconds(5)) }
        precondition(FocusGate.waiting != nil)
        FocusGate.context = OptionTap.Context(frontmost: 22, clicksAndScrolls: 1)
        FocusGate.release()
        await clicked?.value
        fallbacks += 1
        precondition(PasteHelper.calls == count && PasteHelper.fallbacks.count == fallbacks && turn.targetPID == nil)
        FocusGate.clickDuringCommit = true
        startSession(.remote)
        submit(.remote(pcm), elapsed: Elapsed())
        await pending?.value
        FocusGate.clickDuringCommit = false
        fallbacks += 1
        precondition(PasteHelper.calls == count && PasteHelper.fallbacks.count == fallbacks)
        print("PASS app change and clicks before or during delivery copy once without paste")
        startSession(.keyboard)
        turn.inputPolicy = .terminal
        recording = nil
        handleTranscriptionResult(
            .success("第一行\n第二行"), seq: sessionSeq, elapsed: Elapsed(), snapshot: config, target: .verified)
        precondition(
            PasteHelper.calls == count && PasteHelper.fallbacks.count == fallbacks && statusLine.contains("单行"))
        precondition(recent.unsent != nil)
        startSession(.keyboard)
        precondition(turn.inputPolicy == .standard)
        stopAll()
        print("PASS terminal newline never posted or copied, policy reset next turn")
        for response in [true, false] {
            startSession(.keyboard)
            recording = nil
            recent.capture("测试", for: sessionSeq)
            _ = recent.finish(sessionSeq)
            statusLine = "已发送粘贴"
            observeDelivery(seq: sessionSeq) { response }
            await turn.delivery?.value
            precondition(statusLine == (response ? "输入框已响应" : "已发送，请看输入框"))
            statusLine = "已发送粘贴"
            observeDelivery(seq: sessionSeq) { true }
            let stale = turn.delivery
            startSession(.remote)
            await stale?.value
            precondition(statusLine != "输入框已响应" && PasteHelper.calls == count)
            stopAll()
        }
        print("PASS activation epoch, field response, dropped paste, no retry and stale feedback")
        for pause in [false, true] {
            reset()
            FocusGate.held = true
            startSession(.remote)
            submit(.remote(pcm), elapsed: Elapsed())
            let old = pending
            for _ in 0..<200 where FocusGate.waiting == nil {
                try await Task.sleep(for: .milliseconds(5))
            }
            precondition(FocusGate.waiting != nil)
            if pause {
                diagnostics.prepared = 24
                setPaused(true, reason: .screenLock)
                precondition(diagnostics.summary == InputDiagnostics().summary)
            } else {
                startSession(.keyboard)
            }
            FocusGate.release()
            await old?.value
            precondition(PasteHelper.calls == count && pending == nil && snapshot().paths == ["asr"])
            if pause {
                precondition(recent.options.isEmpty && turn.targetPID == nil)
                setPaused(false, reason: .screenLock)
            } else {
                precondition(recording == .keyboard)
                stopAll()
            }
        }
        for _ in 0..<3 {
            startSession(.remote)
            recording = nil
            precondition(recent.startRequest(sessionSeq))
            pending = Task { try? await Task.sleep(for: .seconds(5)) }
        }
        precondition(turn.previousRequest != nil)
        let old = turn.previousRequest
        let current = pending
        setPaused(true, reason: .systemSleep)
        precondition(old?.isCancelled == true && current?.isCancelled == true)
        precondition(
            turn.previousRequest == nil && pending == nil && turn.keyReleaseCheck == nil && turn.liveSpinner == nil)
        print("PASS switch turn and lock during focus wait, three rounds, stale requests and timer cleanup")
    }
}
