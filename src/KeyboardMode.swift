import Cocoa

extension AppDelegate {
    var tappingToRecord: Bool { recording == .keyboard && optionDeadline != nil }

    // Esc is reserved for cancellation. Caps Lock reports a latched state,
    // not a reliable physical release. Do not silently rebind either key.
    static func supportsHold(_ code: Int) -> Bool { code != 53 && code != 57 }

    var holdHint: String {
        Self.supportsHold(config.triggerKeyCode) ? "按住\(triggerKeyName)说话，松开结束" : "请在设置里重新选择按住说话的键"
    }

    /// One plain sentence telling the user how to start talking.
    var triggerHint: String {
        optionToggleEnabled ? "右 Option：按一下开始说话" : holdHint
    }

    var triggerKeyName: String {
        let names = [
            54: "右 Command", 55: "左 Command", 56: "左 Shift", 57: "大写锁定", 58: "左 Option",
            59: "左 Control", 60: "右 Shift", 61: "右 Option", 62: "右 Control", 63: "Fn",
        ]
        let code = config.triggerKeyCode
        return " \(names[code] ?? "键码 \(code)") "
    }

    /// Seconds left before an option-toggle recording is submitted, when one is running.
    var optionRemaining: Int? {
        guard tappingToRecord, let deadline = optionDeadline else { return nil }
        let left = ContinuousClock.now.duration(to: deadline).components
        return max(0, Int(left.seconds) + (left.attoseconds > 0 ? 1 : 0))
    }

    @objc func toggleOptionCheck() {
        if checkingOption {
            endOptionCheck()
            return
        }
        guard optionToggleEnabled, inputAllowed, !refuseSecureInput(), !isRecording, !isBindingKey, pending == nil,
            miRemote?.isStreaming != true
        else { return }
        checkingOption = true
        optionTap.reset()
        // A monitor may have been installed before macOS granted access.
        installKeyMonitors()
        displayOptionCheck()
    }

    func displayOptionCheck(local: Bool = false) {
        guard checkingOption else { return }
        let message: String
        if keyMonitor == nil {
            message = "全局监听未就绪"
        } else if local && optionTap.result == .detected {
            message = "仅本应用收到"
        } else {
            message = optionTap.result.rawValue
        }
        statusLine = "按键检测 · \(message) · 不开麦"
        hud.showOptionCheck(message)
        updateIcon()
        invalidateMenu()
    }

    func endOptionCheck() {
        guard checkingOption else { return }
        checkingOption = false
        optionTap.reset()
        statusLine = "待命"
        hud.hide()
        updateIcon()
        invalidateMenu()
    }

    @objc func toggleOptionMode() {
        guard !settingsLocked else { return }
        optionTap.reset()
        optionToggleEnabled.toggle()
        UserDefaults.standard.set(optionToggleEnabled, forKey: OptionTap.preference)
        if pending == nil {
            statusLine = optionToggleEnabled ? "轻按右 Option 开始，再按停止" : "已恢复按住说话"
        }
        updateIcon()
        invalidateMenu()
    }

    /// Called on every source transition, including lock, failure and remote takeover.
    func resetOptionSession() {
        optionTap.reset()
        optionTimer?.cancel()
        optionTimer = nil
        optionDeadline = nil
    }

    func armOptionTimeout() {
        guard recording == .keyboard, optionToggleEnabled else { return }
        let seq = sessionSeq
        let deadline = ContinuousClock.now.advanced(by: .seconds(OptionTap.recordingLimit))
        optionDeadline = deadline
        optionTimer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, tolerance: .zero, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.finishOptionRecording(seq: seq, timeoutAt: deadline)
        }
    }

    @objc func stopOptionRecording(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        finishOptionRecording(seq: id)
    }

    @objc func cancelOptionRecording(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? Int else { return }
        discardOptionRecording(seq: id)
    }

    func finishOptionRecording(seq: Int, timeoutAt deadline: ContinuousClock.Instant? = nil) {
        guard seq == sessionSeq, recording == .keyboard, let limit = optionDeadline else { return }
        guard inputAllowed else {
            privacyReset()
            return
        }
        if let deadline, deadline != limit || turn.micDisconnected { return }
        endRecordingAndTranscribe(automatic: deadline != nil)
        if deadline != nil && !tappingToRecord { optionCooldown = .now + .milliseconds(1500) }
    }

    func discardOptionRecording(seq: Int) {
        guard seq == sessionSeq, tappingToRecord else { return }
        _ = recent.finish(seq)
        learning.stop()
        stopAll()
        statusLine = "已取消录音，未提交"
        hud.showResult("录音已取消")
        invalidateMenu()
    }
}
