import Cocoa

extension AppDelegate {
    func installKeyMonitors() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let localReleaseMonitor { NSEvent.removeMonitor(localReleaseMonitor) }
        let keys: NSEvent.EventTypeMask = [.keyDown, .keyUp, .flagsChanged]
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: keys) { [weak self] event in
            MainActor.assumeIsolated { self?.routeKey(event, local: false) }
        }
        // Let the user stop or cancel even when a QuickVoice window has become key.
        localReleaseMonitor = NSEvent.addLocalMonitorForEvents(matching: keys) { [weak self] event in
            MainActor.assumeIsolated { self?.routeKey(event, local: true) }
            return event
        }
    }

    func routeKey(_ event: NSEvent, local: Bool) {
        if turn.deviceTurn != nil && (event.type == .keyDown || event.type == .keyUp)
            && event.keyCode != RemoteF5.key
        {
            turn.deviceTurn?.interrupted = true
            turn.interruption = .keys
            turn.startContext = nil
        }
        if event.type == .keyDown && event.isARepeat && Int(event.keyCode) == turn.activeKey {
            turn.startContext?.keyChanges &+= 1
        }
        if event.type == .flagsChanged && Int(event.keyCode) != turn.activeKey {
            if turn.interruption == nil { turn.interruption = .modifiers }
            turn.startContext = nil
        }
        if isBindingKey {
            captureBinding(event)
            return
        }
        if optionToggleEnabled, event.type == .keyDown || event.type == .keyUp {
            optionTap.otherKey(down: event.type == .keyDown, repeatKey: event.type == .keyDown && event.isARepeat)
        }
        guard !local || recording == .keyboard || checkingOption else {
            optionTap.reset()
            return
        }
        if optionToggleEnabled {
            routeOption(event, local: local)
            return
        }
        if event.type == .flagsChanged {
            handleFlagsEvent(event)
        } else if !local || event.type == .keyUp {
            handleKeyEvent(event)
        }
    }

    private func routeOption(_ event: NSEvent, local: Bool) {
        guard recording != .remote else {
            optionTap.reset()
            return
        }
        let code = Int(event.keyCode)
        if event.type != .flagsChanged {
            if event.type == .keyDown, code == 53, !event.isARepeat,
                event.modifierFlags.intersection([.command, .control, .option, .shift, .function]).isEmpty
            {
                if checkingOption {
                    endOptionCheck()
                } else if tappingToRecord {
                    discardOptionRecording(seq: sessionSeq)
                }
            }
            return
        }
        guard code == OptionTap.key || (checkingOption && code == 58) else {
            optionTap.interrupt()
            return
        }
        guard inputAllowed else {
            optionTap.reset()
            if tappingToRecord || checkingOption { privacyReset() }
            return
        }
        if code == OptionTap.key, let until = optionCooldown {
            optionTap.reset()
            guard ContinuousClock.now >= until else { return }
            optionCooldown = nil
        }
        let context = OptionTap.Context.current()
        let tapped = optionTap.update(
            code: code, flags: event.modifierFlags, time: event.timestamp, context: context,
            mouseDown: NSEvent.pressedMouseButtons != 0, stillHeld: Self.anotherKeyHeld)
        if checkingOption {
            displayOptionCheck(local: local)
            return
        }
        if !isRecording && optionTap.result == .down { anticipateDesktopInput() }
        guard tapped else { return }
        if tappingToRecord {
            finishOptionRecording(seq: sessionSeq)
        } else if !isRecording, let pid = context.frontmost {
            beginRecording(key: OptionTap.key, target: pid)
        }
    }

    // Check only a suspected overlap, at right Option down. No polling, key list or text.
    private static func anotherKeyHeld() -> Bool? {
        guard AXIsProcessTrusted() || CGPreflightListenEventAccess() else { return nil }
        for code: CGKeyCode in 0...127 where !(54...63).contains(code) {
            if CGEventSource.keyState(.combinedSessionState, key: code) { return true }
        }
        return false
    }

    @objc func cancelBinding() {
        guard isBindingKey else { return }
        finishBinding("已取消按键设置")
    }

    private func finishBinding(_ message: String) {
        isBindingKey = false
        statusLine = message
        updateIcon()
        invalidateMenu()
        refreshSettings()
    }

    private func captureBinding(_ event: NSEvent) {
        guard inputAllowed, !secureInput else {
            cancelBinding()
            return
        }
        let code = Int(event.keyCode)
        switch event.type {
        case .keyDown:
            if code == 53 {
                cancelBinding()
                return
            }
            guard !event.isARepeat else { return }
        case .flagsChanged:
            guard Self.pressed(code, flags: event.modifierFlags) else { return }
        default: return
        }
        guard Self.supportsHold(code) else {
            finishBinding("大写锁定键不能用于按住说话，请换一个键")
            return
        }
        let saved = updateConfig { $0.triggerKeyCode = code }
        finishBinding(saved ? "已绑定新按键" : statusLine)
    }

    private func handleKeyEvent(_ ev: NSEvent) {
        let code = Int(ev.keyCode)
        if ev.type == .keyUp && turn.activeKey == code {
            turn.startContext?.keyChanges &+= 1
            endRecordingAndTranscribe()
            return
        }
        if code == Int(RemoteF5.key) && miRemote?.isConnected == true { return }
        guard ev.type == .keyDown, code == config.triggerKeyCode, !ev.isARepeat, !isRecording else { return }
        beginRecording(key: code)
    }

    nonisolated static func pressed(_ code: Int, flags: NSEvent.ModifierFlags) -> Bool {
        func side(_ mine: Int32, _ other: Int32, _ group: NSEvent.ModifierFlags) -> Bool {
            let raw = flags.rawValue
            if raw & UInt(mine | other) == 0 { return flags.contains(group) }
            return raw & UInt(mine) != 0
        }
        switch code {
        case 58: return side(NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK, .option)
        case 61: return side(NX_DEVICERALTKEYMASK, NX_DEVICELALTKEYMASK, .option)
        case 55: return side(NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK, .command)
        case 54: return side(NX_DEVICERCMDKEYMASK, NX_DEVICELCMDKEYMASK, .command)
        case 59: return side(NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK, .control)
        case 62: return side(NX_DEVICERCTLKEYMASK, NX_DEVICELCTLKEYMASK, .control)
        case 56: return side(NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK, .shift)
        case 60: return side(NX_DEVICERSHIFTKEYMASK, NX_DEVICELSHIFTKEYMASK, .shift)
        case 63: return flags.contains(.function)
        case 57: return flags.contains(.capsLock)
        default: return false
        }
    }

    private func handleFlagsEvent(_ ev: NSEvent) {
        let code = Int(ev.keyCode)
        if let key = turn.activeKey, recording == .keyboard {
            guard (54...63).contains(key) else { return }
            if !Self.pressed(key, flags: ev.modifierFlags) { endRecordingAndTranscribe() }
        } else if code == config.triggerKeyCode, !isRecording, Self.pressed(code, flags: ev.modifierFlags) {
            beginRecording(key: code)
        }
    }

    private func watchRelease(key: Int, seq: Int) {
        // Poll only the configured key while recording, never other keyboard input.
        // Use aggregate + side-specific flags for modifiers. Caps Lock is latched.
        turn.keyReleaseCheck?.cancel()
        turn.keyReleaseCheck = Task { [weak self] in
            func down() -> Bool {
                if (54...63).contains(key) { return Self.pressed(key, flags: NSEvent.modifierFlags) }
                return CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key))
            }
            // The key-down event precedes device startup. Even a short tap can
            // have ended by the first poll, so do not wait for a second down.
            var confirmedDown = down()
            var misses = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self, self.sessionSeq == seq, self.turn.activeKey == key else { return }
                if down() {
                    confirmedDown = true
                    misses = 0
                } else {
                    misses += 1
                    if misses >= 2 {
                        if confirmedDown { self.endRecordingAndTranscribe() } else { self.abortLocal(.interrupted) }
                        return
                    }
                }
            }
        }
    }

    private func beginRecording(key: Int, target: pid_t? = nil) {
        guard Self.supportsHold(key), inputAllowed, !refuseSecureInput(), !checkingOption,
            miRemote?.isStreaming != true,
            canUseSelectedEngine()
        else { return }
        reloadConfigIfChanged()
        startSession(.keyboard)
        let seq = sessionSeq
        turn.activeKey = key
        if let target, turn.targetPID != target {
            turn.targetPID = nil
            learning.stop()
        }
        do {
            var device: String?
            if !config.inputDeviceName.isEmpty || !config.inputDeviceUID.isEmpty {
                device = Microphones.resolve(
                    name: config.inputDeviceName, uid: config.inputDeviceUID,
                    devices: Microphones.inputDevices())
            } else {
                turn.followsDefault = true
                device = Microphones.defaultUID()
            }
            guard let device else { throw LocalFailure.device }
            turn.micUID = device
            let consumer: any PCMTarget
            if localEnabled {
                consumer = createLocalSession()
            } else {
                let clip = CloudClip(
                    maximumSamples: optionToggleEnabled ? 16_000 * (OptionTap.recordingLimit + 5) : nil)
                turn.cloudClip = clip
                consumer = clip
            }
            try localMic.start(consumer, deviceUID: device) { [weak self] in
                Task { @MainActor in
                    guard let self, self.sessionSeq == seq, self.recording == .keyboard else { return }
                    self.microphoneFailed()
                }
            }
            if target != nil && turn.targetPID != NSWorkspace.shared.frontmostApplication?.processIdentifier {
                turn.targetPID = nil
                learning.stop()
            }
            if optionToggleEnabled {
                armOptionTimeout()
                statusLine = "录音中 · 右 Option 停止 · Esc 取消"
            } else {
                statusLine = engine != .cloud ? "本机听写中…" : "云端录音中…"
                watchRelease(key: key, seq: seq)
            }
            hud.showRecording(local: engine != .cloud, toggle: optionToggleEnabled) { [weak consumer] in
                consumer?.power ?? 0
            }
            updateIcon()
        } catch {
            abortLocal((error as? LocalFailure) ?? .capture)
        }
    }

    func microphoneFailed() {
        guard recording == .keyboard, !turn.micDisconnected else { return }
        guard localMic.stop(disconnected: true) else {
            abortLocal(.noFrames)
            return
        }
        awaitExplicitStop()
    }

    // Frozen, not submitted. Keep the tap binding and Esc active after the deadline.
    func awaitExplicitStop() {
        turn.micDisconnected = true
        optionTimer?.cancel()
        optionTimer = nil
        statusLine = "录音中断，结束后转写已录部分，可能不完整"
        hud.showInputNotice(tappingToRecord ? "可能不完整，按右 ⌥ 转写" : "可能不完整，松键转写", disconnected: true)
        updateIcon()
        invalidateMenu()
    }

    func endRecordingAndTranscribe(automatic: Bool = false) {
        guard recording == .keyboard, !refuseSecureInput() else { return }
        let clock = Elapsed()
        if !turn.micDisconnected && !localMic.stop() {
            abortLocal(.noFrames)
            return
        }
        if automatic && (turn.micDisconnected || localMic.incomplete) {
            awaitExplicitStop()
            return
        }
        turn.releaseKey()
        turn.incompleteAudio = turn.micDisconnected || localMic.incomplete
        if let session = turn.localSession {
            submitLocal(session, elapsed: clock)
        } else if let clip = turn.cloudClip {
            turn.cloudClip = nil
            submit(.keyboard(clip.samples), elapsed: clock)
        } else {
            abortLocal(.interrupted)
        }
    }
}
