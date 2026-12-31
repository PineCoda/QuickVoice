import Cocoa

/// In-process NSEvents only. No events are sent to the operating system.
@MainActor
final class SimulatedMicrophone {
    var starts = 0
    var stops = 0
    var fail = false
    var isCapturing = false
    var submissions = 0
    var incomplete = false
    var capturedFrames = false
    var queueLost = false

    func start(_ target: any PCMTarget, deviceUID: String?, failure: @escaping @Sendable () -> Void) throws {
        if fail { throw LocalFailure.capture }
        precondition(!isCapturing)
        starts += 1
        isCapturing = true
        precondition(target.push([Int16](repeating: 80, count: 1_200)))
    }

    @discardableResult
    func stop(disconnected: Bool = false) -> Bool {
        stops += 1
        defer { isCapturing = false }
        return isCapturing
    }
}

extension FloatingHUD {
    func verifyCheck() {
        precondition(!shortcut.isHidden && shortcut.stringValue.contains("不开麦"))
        precondition(label.stringValue == "右 ⌥ 单击正常")
        precondition(shortcut.intrinsicContentSize.width <= shortcut.frame.width)
        precondition(label.intrinsicContentSize.width <= label.frame.width)
        guard CommandLine.arguments.contains("--render") else { return }
        let view = panel.contentView!
        view.layoutSubtreeIfNeeded()
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        try! image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "check.png"))
    }

    func verifyHeldHint() {
        updateShortcut(TimeInterval(OptionTap.recordingLimit))
        precondition(!shortcut.isHidden && shortcut.stringValue.contains("Esc") && !shortcut.stringValue.contains("秒后"))
    }
    func verifyHint(_ active: Bool) {
        precondition(shortcut.isHidden == !active)
        guard active else { return }
        precondition(shortcut.stringValue.contains("Esc") && shortcut.stringValue.contains("⌥"))
        precondition(shortcut.intrinsicContentSize.width <= shortcut.frame.width)
        precondition(shortcut.frame.maxY <= label.frame.minY)
        precondition(label.intrinsicContentSize.width <= label.frame.width)
        if CommandLine.arguments.contains("--render") {
            let view = panel.contentView!
            view.layoutSubtreeIfNeeded()
            let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: image)
            let png = image.representation(using: .png, properties: [:])!
            try! png.write(to: URL(fileURLWithPath: "hud.png"))
        }
        updateShortcut(270)
        precondition(shortcut.stringValue.contains("30 秒后转写"))
        precondition(shortcut.intrinsicContentSize.width <= shortcut.frame.width)
    }
}

extension AppDelegate {
    var fake: SimulatedMicrophone { localMic }

    func simulatedSubmission(_ input: VoiceInput, elapsed: Elapsed) {
        guard case .keyboard(let samples) = input, samples.count == 1_200 else { fatalError("source") }
        recording = nil
        fake.submissions += 1
        hud.showTranscribing()
    }

    func exerciseOptionMode() {
        engine = .cloud
        let bounded = CloudClip(maximumSamples: 2)
        precondition(bounded.push([3, 4]) && !bounded.push([5]) && bounded.samples == [3, 4])
        config.triggerKeyCode = 62
        config.openaiModel = "start-model"
        config.save()
        precondition(!optionToggleEnabled)
        // Settings is reachable only while idle; busy states hide it.
        let title = "设置…"
        precondition(testMenu.item(withTitle: title)?.action != nil)
        precondition(triggerHint.hasPrefix("按住") && testMenu.item(withTitle: triggerHint) != nil)
        toggleOptionMode()
        precondition(testMenu.item(withTitle: "右 Option：按一下开始说话") != nil)
        precondition(config.triggerKeyCode == 62 && AppDelegate().optionToggleEnabled)
        startBinding()
        precondition(!isBindingKey)
        var t: TimeInterval = 100
        func key(
            _ code: Int, _ flags: NSEvent.ModifierFlags = [], type: NSEvent.EventType = .flagsChanged,
            after: Double = 0.06, local: Bool = false, repeatKey: Bool = false
        ) {
            t += after
            let event = NSEvent.keyEvent(
                with: type, location: .zero, modifierFlags: flags, timestamp: t, windowNumber: 0, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: repeatKey, keyCode: UInt16(code))!
            if type == .keyDown { SimulatedKeyboard.pressed.insert(UInt16(code)) }
            if type == .keyUp { SimulatedKeyboard.pressed.remove(UInt16(code)) }
            routeKey(event, local: local)
        }
        let right = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICERALTKEYMASK))
        let left = NSEvent.ModifierFlags(rawValue: NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICELALTKEYMASK))
        func tap(local: Bool = false) {
            key(61, right, local: local)
            key(61, local: local)
        }
        secureInput = true
        tap()
        precondition(!canBeginRemote && fake.starts == 0 && testMenu.item(withTitle: "安全输入已开启") != nil)
        secureInput = false
        precondition(testMenu.item(withTitle: "安全输入已开启") == nil)
        precondition(!testMenu.items.contains { $0.title.contains("语音输入暂停") })
        func combinations() {
            key(61)
            key(58, left)
            key(58)
            key(61, [.option, .command])
            key(61, .command)
            key(61, right)
            key(61, after: 0.95)
            key(61, right)
            key(0, .option, type: .keyDown)
            key(0, .option, type: .keyDown, repeatKey: true)
            key(61)
            key(0, type: .keyUp)
            key(61, right)
            key(58, left.union(right))
            key(58, right)
            key(61)
            key(62, .control)
            key(62)
            key(49, type: .keyDown)
            tap()
            // With repeat disabled, a long press is still a chord.
            key(61, right, after: 8)
            key(61)
            key(49, type: .keyUp)
            key(61, right)
            key(49, .option, type: .keyDown)
            key(49, .option, type: .keyUp)
            key(61, right)
            key(61)
        }
        combinations()
        tap(local: true)
        precondition(!isRecording && fake.starts == 0 && fake.submissions == 0)
        // The probe must use the very same recognizer, with no microphone on either route.
        precondition(optionToggleEnabled)
        toggleOptionCheck()
        precondition(checkingOption && testMenu.item(withTitle: "结束测试（Esc）")?.action != nil)
        precondition(testMenu.item(withTitle: title)?.action == nil && !canBeginRemote)
        toggleOptionMode()
        precondition(optionToggleEnabled)
        key(58, left)
        key(58)
        precondition(optionTap.result == .left)
        key(61, right)
        precondition(optionTap.result == .down)
        key(61, after: 1.1)
        precondition(optionTap.result == .long)
        key(49, type: .keyDown)
        key(61, right, after: 9)
        key(61)
        precondition(optionTap.result == .chord)
        SimulatedKeyboard.pressed.remove(49)
        SimulatedKeyboard.trusted = false
        tap()
        precondition(optionTap.result == .uncertain)
        SimulatedKeyboard.trusted = true
        tap()
        precondition(optionTap.result == .detected && statusLine.contains("单击正常"))
        for _ in 0..<100 {
            key(48, type: .keyDown)
            SimulatedKeyboard.pressed.remove(48)
            tap()
            precondition(optionTap.result == .detected && checkingOption)
        }
        tap(local: true)
        precondition(optionTap.result == .detected && statusLine.contains("仅本应用"))
        keyMonitor = nil
        tap(local: true)
        precondition(statusLine.contains("监听未就绪"))
        keyMonitor = true
        tap()
        hud.verifyCheck()
        precondition(checkingOption && fake.starts == 0 && fake.submissions == 0)
        key(49, type: .keyDown)
        key(53, type: .keyDown)
        key(53, type: .keyUp)
        precondition(!checkingOption && !isRecording && canBeginRemote)
        key(61, right, after: 8)
        key(61)
        precondition(!isRecording && fake.starts == 0)
        key(49, type: .keyUp)
        toggleOptionCheck()
        toggleOptionCheck()
        precondition(!checkingOption)
        toggleOptionCheck()
        setPaused(true, reason: .screenLock)
        setPaused(false, reason: .screenLock)
        precondition(!checkingOption && fake.starts == 0)
        print(
            "PASS 100 of 100 lost releases recovered; held key refused; detection, Esc, menu and lock, zero capture or submission"
        )
        // The first real gesture after a swallowed release must work, not just the probe.
        key(49, type: .keyDown)
        SimulatedKeyboard.pressed.remove(49)
        key(61, right)
        precondition(!isRecording)
        key(61, right)
        key(61)
        key(61)
        precondition(tappingToRecord && fake.isCapturing && fake.starts == 1)
        precondition(optionTimer != nil && optionDeadline != nil && fake.submissions == 0)
        precondition(turn.keyReleaseCheck == nil)
        hud.verifyHint(true)
        toggleOptionCheck()
        precondition(!checkingOption && !canBeginRemote && tappingToRecord)
        toggleOptionMode()
        precondition(optionToggleEnabled && testMenu.item(withTitle: title)?.action == nil)
        precondition(turn.micUID == "fixture-device" && turn.followsDefault)
        checkMicrophone(available: true, currentDefault: "new")
        precondition(turn.defaultChanged && fake.isCapturing && fake.submissions == 0)
        checkMicrophone(available: true, currentDefault: turn.micUID)
        precondition(!turn.defaultChanged && fake.isCapturing)
        let first = sessionSeq
        let oldStop = testMenu.item(withTitle: "说完了，转成文字")!
        let oldCancel = testMenu.item(withTitle: "不要了，取消（Esc）")!
        combinations()
        precondition(tappingToRecord && fake.submissions == 0)
        turn.followsDefault = false
        checkMicrophone(available: true, currentDefault: "new")
        precondition(!turn.defaultChanged && fake.isCapturing)
        fake.queueLost = true
        microphoneFailed()
        fake.queueLost = false
        finishOptionRecording(seq: sessionSeq, timeoutAt: optionDeadline!)
        precondition(fake.submissions == 0 && tappingToRecord && optionTimer == nil)
        hud.verifyHeldHint()
        let stops = fake.stops
        checkMicrophone(available: false, currentDefault: nil)
        precondition(fake.stops == stops && !fake.isCapturing && tappingToRecord && fake.submissions == 0)
        precondition(testMenu.item(withTitle: "录音已中断") != nil)
        config.openaiModel = "changed-while-recording"
        key(44, type: .keyDown)
        SimulatedKeyboard.pressed.remove(44)
        tap(local: true)
        precondition(!isRecording && !fake.isCapturing && fake.submissions == 1 && optionTimer == nil)
        precondition(turn.incompleteAudio && fake.stops == stops)
        print("PASS pinned mic, default change, fixed choice, disconnect retains frames until explicit stop")
        hud.verifyHint(false)
        stopOptionRecording(oldStop)
        precondition(fake.submissions == 1)
        tap()
        precondition(!turn.micDisconnected && !turn.incompleteAudio && fake.isCapturing)
        checkMicrophone(available: false, currentDefault: nil)
        precondition(turn.micDisconnected && !fake.isCapturing && fake.submissions == 1)
        finishOptionRecording(seq: sessionSeq, timeoutAt: optionDeadline!)
        precondition(fake.submissions == 1 && tappingToRecord && optionTimer == nil)
        cancelOptionRecording(oldCancel)
        stopOptionRecording(oldStop)
        finishOptionRecording(seq: first, timeoutAt: optionDeadline!)
        precondition(tappingToRecord && fake.submissions == 1)
        key(53, type: .keyDown)
        key(53, type: .keyUp)
        precondition(!isRecording && !fake.isCapturing && fake.submissions == 1)
        tap()
        fake.incomplete = true
        finishOptionRecording(seq: sessionSeq, timeoutAt: optionDeadline!)
        precondition(fake.submissions == 1 && tappingToRecord && turn.micDisconnected && !fake.isCapturing)
        fake.incomplete = false
        discardOptionRecording(seq: sessionSeq)
        precondition(!isRecording && fake.submissions == 1)
        print("PASS disconnect, timer race and late audio fault require explicit stop, Esc still cancels")
        tap()
        finishOptionRecording(seq: sessionSeq, timeoutAt: optionDeadline!)
        precondition(!isRecording && !fake.isCapturing && fake.submissions == 2 && optionTimer == nil)
        precondition(optionCooldown! > .now + .seconds(1))
        tap()
        precondition(!isRecording && fake.submissions == 2)
        optionCooldown = .now - .milliseconds(1)
        tap()
        cancelOptionRecording(testMenu.item(withTitle: "不要了，取消（Esc）")!)
        precondition(!isRecording && fake.submissions == 2)
        tap()
        stopOptionRecording(testMenu.item(withTitle: "说完了，转成文字")!)
        precondition(!isRecording && fake.submissions == 3)
        for reason in [SessionPause.screenLock, .displaySleep, .systemSleep, .inactiveUser] {
            tap()
            precondition(tappingToRecord)
            setPaused(true, reason: reason)
            precondition(!isRecording && !fake.isCapturing && optionTimer == nil && recent.options.isEmpty)
            tap()
            setPaused(false, reason: reason)
            key(61)
            precondition(!isRecording && fake.submissions == 3)
        }
        key(61, right)
        setPaused(true, reason: .screenLock)
        setPaused(false, reason: .screenLock)
        key(61)
        precondition(!isRecording)
        var testTap = OptionTap()
        let here = OptionTap.Context(frontmost: 22, clicksAndScrolls: 0)
        for (end, accepted) in [(2.0, true), (1.99, false), (2.71, false), (Double.nan, false)] {
            var pair = OptionTap()
            precondition(!pair.update(code: 61, flags: right, time: 2, context: here, mouseDown: false))
            precondition(pair.update(code: 61, flags: [], time: end, context: here, mouseDown: false) == accepted)
            precondition(!pair.update(code: 61, flags: [], time: end, context: here, mouseDown: false))
        }
        var interrupted = OptionTap()
        precondition(!interrupted.update(code: 61, flags: right, time: 2, context: here, mouseDown: false))
        interrupted.interrupt()
        precondition(!interrupted.update(code: 61, flags: [], time: 2, context: here, mouseDown: false))
        print("PASS equal timestamp, reversed order, duplicate release, interrupted chord, nonfinite and long press")
        let moved = OptionTap.Context(frontmost: 33, clicksAndScrolls: 0)
        let clicked = OptionTap.Context(frontmost: 22, clicksAndScrolls: 1)
        let chord = OptionTap.Context(frontmost: 22, clicksAndScrolls: 0, keyChanges: 2)
        for next in [moved, clicked, chord] {
            precondition(!testTap.update(code: 61, flags: right, time: 0.0, context: here, mouseDown: false))
            precondition(!testTap.update(code: 61, flags: [], time: 0.1, context: next, mouseDown: false))
        }
        precondition(!testTap.update(code: 61, flags: right, time: 1.0, context: here, mouseDown: true))
        precondition(!testTap.update(code: 61, flags: [], time: 1.1, context: here, mouseDown: false))
        // The app changed between tap completion and starting the audio device.
        beginRecording(key: 61, target: 33)
        precondition(tappingToRecord && turn.targetPID == nil)
        discardOptionRecording(seq: sessionSeq)
        let before = fake.starts
        startSession(.remote)
        toggleOptionCheck()
        precondition(!checkingOption)
        tap()
        key(53, type: .keyDown)
        key(53, type: .keyUp)
        checkMicrophone(available: false, currentDefault: nil)
        precondition(!turn.micDisconnected && !turn.incompleteAudio && !fake.isCapturing)
        cancelOptionRecording(oldCancel)
        precondition(recording == .remote && fake.starts == before && fake.submissions == 3)
        recording = nil
        fake.fail = true
        tap()
        precondition(!isRecording && optionTimer == nil && fake.submissions == 3)
        fake.fail = false
        tap()
        fake.isCapturing = false
        tap()
        precondition(!isRecording && fake.submissions == 3)
        tap()
        tap()
        precondition(!isRecording && fake.submissions == 4)
        toggleOptionMode()
        precondition(!optionToggleEnabled && config.triggerKeyCode == 62)
        precondition(!AppDelegate().optionToggleEnabled)
        tap()
        precondition(!isRecording)
        key(62, .control)
        precondition(recording == .keyboard && !tappingToRecord)
        key(62, local: true)
        precondition(!isRecording && fake.submissions == 5)
        config.triggerKeyCode = 96
        key(96, type: .keyDown)
        precondition(recording == .keyboard)
        config.triggerKeyCode = 55
        key(96, type: .keyUp)
        precondition(!isRecording && fake.submissions == 6)
        print("PASS hold release remains tied to the initiating key")
        let beforeBinding = fake.starts
        startBinding()
        precondition(isBindingKey && !canBeginRemote)
        precondition(testMenu.item(withTitle: "取消绑定（Esc）")?.action == #selector(cancelBinding))
        key(61)
        key(0, type: .keyUp)
        key(0, type: .keyDown, repeatKey: true)
        precondition(isBindingKey && config.triggerKeyCode == 55)
        key(53, type: .keyDown, local: true)
        key(53, type: .keyUp, local: true)
        precondition(!isBindingKey && config.triggerKeyCode == 55 && AppConfig.load().config.triggerKeyCode == 62)
        startBinding()
        cancelBinding()
        precondition(!isBindingKey && config.triggerKeyCode == 55)
        startBinding()
        key(58, right)
        precondition(isBindingKey)
        key(61, right)
        key(61)
        precondition(!isBindingKey && config.triggerKeyCode == 61 && AppConfig.load().config.triggerKeyCode == 61)
        startBinding()
        key(48, type: .keyDown)
        key(48, type: .keyUp)
        precondition(!isBindingKey && config.triggerKeyCode == 48 && fake.starts == beforeBinding)
        for code in [53, 57] {
            config.triggerKeyCode = code
            if code == 53 {
                key(code, type: .keyDown)
                key(code, type: .keyUp)
            } else {
                key(code, .capsLock)
                key(code)
            }
            precondition(fake.starts == beforeBinding && !isRecording && holdHint.contains("重新选择"))
        }
        config.triggerKeyCode = 48
        startBinding()
        key(57, .capsLock)
        key(57)
        precondition(!isBindingKey && config.triggerKeyCode == 48 && AppConfig.load().config.triggerKeyCode == 48)
        print("PASS reserved keys cannot start a recording via a legacy binding")
        print("PASS binding Esc, cancel action, releases, opposite modifier, repeat, accepted key and no capture")
        let leftovers = try! FileManager.default.contentsOfDirectory(atPath: FileManager.default.currentDirectoryPath)
        precondition(!leftovers.contains { $0.hasSuffix(".wav") })
        print(
            "PASS synthetic key cycles, scoped menu, shortcuts, HUD, four privacy transitions, deadline, failure, hold and remote"
        )
    }
}
