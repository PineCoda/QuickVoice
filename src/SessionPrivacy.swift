import Carbon.HIToolbox
import Cocoa

/// Wake, unlock and returning to an active account can arrive in any order.
enum SessionPause {
    case systemSleep
    case displaySleep
    case inactiveUser
    case screenLock
}

extension AppDelegate {
    var secureInput: Bool { IsSecureEventInputEnabled() }

    // The system may suppress the very key that would normally stop a recording.
    func watchSecureInput() {
        turn.securityWatch?.cancel()
        turn.securityWatch = nil
        guard isRecording else { return }
        let seq = sessionSeq
        turn.securityWatch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                guard let self, self.sessionSeq == seq, self.isRecording else { return }
                if self.refuseSecureInput() { return }
            }
        }
    }

    @discardableResult
    func refuseSecureInput() -> Bool {
        guard secureInput else { return false }
        if isRecording {
            _ = recent.finish(sessionSeq)
            stopAll()
        }
        optionTap.reset()
        statusLine = "安全输入已开启，语音输入暂停"
        hud.showResult("请先退出安全输入", isError: true)
        invalidateMenu()
        return true
    }

    var inputAllowed: Bool {
        pauses.isEmpty && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow"
    }

    func protectSession() {
        recent.didExpire = { [weak self] in self?.invalidateMenu() }
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(prepareDesktopInput), name: NSWorkspace.didActivateApplicationNotification,
            object: nil)
        prepareDesktopInput()
        observe(center, .systemSleep, NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification)
        observe(
            center, .inactiveUser, NSWorkspace.sessionDidResignActiveNotification,
            NSWorkspace.sessionDidBecomeActiveNotification)
        observe(center, .displaySleep, NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)
        observe(
            DistributedNotificationCenter.default(), .screenLock,
            Notification.Name("com.apple.screenIsLocked"), Notification.Name("com.apple.screenIsUnlocked"))
    }

    private func observe(
        _ center: NotificationCenter, _ reason: SessionPause,
        _ paused: Notification.Name, _ resumed: Notification.Name
    ) {
        for (name, active) in [(paused, true), (resumed, false)] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPaused(active, reason: reason) }
            }
        }
    }

    func setPaused(_ active: Bool, reason: SessionPause) {
        if active {
            guard pauses.insert(reason).inserted else { return }
            privacyReset()
        } else {
            if pauses.remove(reason) != nil && pauses.isEmpty {
                remoteF5.bind(miRemote?.connectedIdentifier)
                prepareDesktopInput()
            }
        }
    }

    func privacyReset() {
        learningForm?.cancel()
        learnEvent = nil
        refreshSettings()
        inputPreparation?.cancel()
        inputPreparation = nil
        if let sheet = diagnosticsSheet {
            sheet.sheetParent?.endSheet(sheet)
            sheet.orderOut(nil)
        }
        remoteF5.stop()
        diagnostics = InputDiagnostics()
        nativeTimes = LatencyHistory()
        cloudTimes = LatencyHistory()
        resetRecent()
        isBindingKey = false
        checkingOption = false
        optionTap = OptionTap()
        turn.targetPID = nil
        stopAll()
        invalidateMenu()
    }
}
