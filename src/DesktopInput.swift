import Carbon.HIToolbox
import Cocoa
import Synchronization

/// Chromium debounces requests. Do not restart its countdown on every key press.
struct PreparedApplications: Sendable {
    private struct Write: Sendable {
        let pid: pid_t
        let launch: Date?
        var retryAfter: ContinuousClock.Instant?
        var retried = false
    }
    private var writes: [String: Write] = [:]
    mutating func reserve(id: String, pid: pid_t, launch: Date?, now: ContinuousClock.Instant = .now) -> Bool {
        if let previous = writes[id], previous.pid == pid, previous.launch == launch {
            guard let due = previous.retryAfter, now >= due, !previous.retried else { return false }
            writes[id]?.retried = true
        } else {
            writes[id] = Write(pid: pid, launch: launch)
        }
        return true
    }
    mutating func failed(id: String, pid: pid_t, launch: Date?, now: ContinuousClock.Instant = .now) {
        guard let write = writes[id], write.pid == pid, write.launch == launch else { return }
        writes[id]?.retryAfter = now + .seconds(3)
    }
}

/// Prepares a process-local accessibility tree. This cannot authorize or send a paste.
enum DesktopInput: String, Sendable {
    case codex = "QVEnableCodexSupport"
    case claude = "QVEnableClaudeSupport"

    case browsers = "QVBrowserInputSupport"
    case editors = "QVEditorInputSupport"
    private static let prepared = Mutex(PreparedApplications())

    var attribute: String {
        self == .codex || self == .browsers ? "AXEnhancedUserInterface" : "AXManualAccessibility"
    }

    @MainActor var enabled: Bool {
        get { UserDefaults.standard.object(forKey: rawValue) as? Bool ?? true }
        nonmutating set { UserDefaults.standard.set(newValue, forKey: rawValue) }
    }

    static func match(bundleID: String?, path: String?) -> Self? {
        guard let path else { return nil }
        if InputPolicy.match(id: bundleID, path: path) == .safari { return .browsers }
        let app: Self
        let name = URL(fileURLWithPath: path, isDirectory: true).lastPathComponent
        switch (bundleID, name) {
        case ("com.openai.codex", "ChatGPT.app"), ("com.openai.codex", "Codex.app"): app = .codex
        case ("com.anthropic.claudefordesktop", "Claude.app"): app = .claude
        case ("com.google.Chrome", "Google Chrome.app"), ("com.microsoft.edgemac", "Microsoft Edge.app"),
            ("org.mozilla.firefox", "Firefox.app"):
            app = .browsers
        case ("com.microsoft.VSCode", "Visual Studio Code.app"),
            ("com.todesktop.230313mzl4w4u92", "Cursor.app"),
            ("com.todesktop.230313mzl4w4u92", "Grok Build.app"):
            app = .editors
        default: return nil
        }
        let relative = "Applications/" + name
        guard
            path == "/" + relative
                || path
                    == FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent(relative).path
        else { return nil }
        return app
    }

    /// A write can report an AX error even when the process accepted it.
    /// Recheck once, without retrying, polling, or changing the other app's flag.
    @discardableResult
    func warm(
        cancelled: () -> Bool = { Task.isCancelled }, current: () -> Bool, flag: (String) -> Bool, ready: () -> Bool,
        request: (String) -> Void
    ) -> Bool {
        guard !cancelled(), current(), !cancelled() else { return false }
        if flag(attribute) { return true }
        guard !cancelled() else { return false }
        if ready() { return true }
        guard !cancelled(), current(), !cancelled() else { return false }
        request(attribute)
        return !cancelled() && flag(attribute)
    }

    // On launch the AX server can lag behind the application-activated notification.
    // Retry only the foreground readiness check, never a request already sent.
    enum Preparation: Sendable { case idle, enabled, pending, failed }

    @discardableResult
    func prepare(pid: pid_t) async -> Preparation {
        if let result = attemptPreparation(pid: pid) { return result }
        do { try await Task.sleep(for: .milliseconds(120)) } catch { return .idle }
        return attemptPreparation(pid: pid) ?? .idle
    }

    private func attemptPreparation(pid: pid_t) -> Preparation? {
        guard !Task.isCancelled, AXIsProcessTrusted(),
            let app = NSRunningApplication(processIdentifier: pid), let id = app.bundleIdentifier,
            Self.match(bundleID: app.bundleIdentifier, path: app.bundleURL?.path) == self
        else { return .idle }
        let target = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(target, 0.12)
        func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
            var result: CFTypeRef?
            guard !Task.isCancelled, AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else {
                return nil
            }
            return result
        }
        // Safari exposes the page through WebKit. Prime only its foreground metadata.
        // Never send Chromium or Electron flags to Safari.
        if InputPolicy.match(id: id, path: app.bundleURL?.path) == .safari {
            guard !Task.isCancelled, app.isActive, !IsSecureEventInputEnabled() else { return .idle }
            _ = value(target, "AXRole")
            guard value(target, "AXFrontmost") as? Bool == true, app.isActive else { return nil }
            _ = value(target, "AXFocusedWindow")
            guard let ref = value(target, "AXFocusedUIElement"), CFGetTypeID(ref) == AXUIElementGetTypeID() else {
                return nil
            }
            let field = ref as! AXUIElement
            AXUIElementSetMessagingTimeout(field, 0.08)
            let role = value(field, "AXRole") as? String
            return role == "AXTextArea" || role == "AXTextField" ? .idle : nil
        }
        // Ask for the application role first. Chromium and Electron use that
        // read to enable their native AX surface before the delayed flag settles.
        if self == .browsers || self == .editors, app.isActive, !Task.isCancelled {
            _ = value(target, "AXRole")
        }
        var requested = false
        var failedWrite = false
        var didWrite = false
        let launch = app.launchDate
        let ready = warm(
            current: {
                !Task.isCancelled && !app.isTerminated && app.isActive
                    && value(target, "AXFrontmost") as? Bool == true
            },
            flag: { value(target, $0) as? Bool == true },
            ready: {
                // The address bar can be accessible while the actual page is still hidden.
                if self == .browsers || self == .editors { return false }
                guard let ref = value(target, "AXFocusedUIElement"), CFGetTypeID(ref) == AXUIElementGetTypeID()
                else { return false }
                let field = ref as! AXUIElement
                AXUIElementSetMessagingTimeout(field, 0.08)
                guard let role = value(field, "AXRole") as? String, role == "AXTextArea" || role == "AXTextField",
                    !Task.isCancelled
                else { return false }
                var writable = DarwinBoolean(false)
                return AXUIElementIsAttributeSettable(field, "AXSelectedTextRange" as CFString, &writable) == .success
                    && writable.boolValue && value(field, "AXSelectedTextRange") != nil
                    && value(field, "AXNumberOfCharacters") is Int
            },
            request: { key in
                guard !Task.isCancelled, app.isActive, !IsSecureEventInputEnabled() else { return }
                requested = true
                if self == .browsers || self == .editors {
                    guard Self.prepared.withLock({ $0.reserve(id: id, pid: pid, launch: launch) }) else { return }
                }
                didWrite = true
                failedWrite = AXUIElementSetAttributeValue(target, key as CFString, kCFBooleanTrue) != .success
            })
        if failedWrite && !ready && (self == .browsers || self == .editors) {
            Self.prepared.withLock { $0.failed(id: id, pid: pid, launch: launch) }
        }
        if self == .browsers || self == .editors, app.isActive, !Task.isCancelled, requested {
            _ = value(target, "AXFocusedUIElement")
        }
        if didWrite { return ready ? .enabled : (failedWrite ? .failed : .pending) }
        return requested || ready ? .idle : nil
    }
}

extension AppDelegate {
    @objc func prepareDesktopInput(_ notification: Notification? = nil) {
        inputEpoch &+= 1
        inputPreparation?.cancel()
        inputPreparation = nil
        guard pauses.isEmpty, !secureInput, let app = NSWorkspace.shared.frontmostApplication,
            let target = DesktopInput.match(bundleID: app.bundleIdentifier, path: app.bundleURL?.path),
            target.enabled
        else { return }
        let pid = app.processIdentifier
        beginPreparation(target, pid: pid)
    }

    private func beginPreparation(_ target: DesktopInput, pid: pid_t) {
        let epoch = inputEpoch
        inputPreparation = Task.detached(priority: .utility) { [weak self] in
            let result = await target.prepare(pid: pid)
            guard !Task.isCancelled else { return }
            await self?.finishedPreparation(epoch, result)
        }
    }

    private func finishedPreparation(_ epoch: Int, _ result: DesktopInput.Preparation) {
        guard epoch == inputEpoch, pauses.isEmpty, !Task.isCancelled else { return }
        inputPreparation = nil
        switch result {
        case .idle: break
        case .enabled: diagnostics.prepared += 1
        case .pending: diagnostics.preparationPending += 1
        case .failed: diagnostics.preparationFailed += 1
        }
    }

    func anticipateDesktopInput() {
        if inputPreparation == nil { prepareDesktopInput() }
    }

    /// Only rescue a missing first snapshot, never replace a successful one.
    func earlyInputCheck(for pid: pid_t?) -> FocusRecovery? {
        guard let pid, let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier == pid,
            !secureInput
        else { return nil }
        // Preparation and read-only fallback are separate from authorization to post.
        let target = DesktopInput.match(bundleID: front.bundleIdentifier, path: front.bundleURL?.path)
        let context = OptionTap.Context.current()
        guard context.frontmost == pid, NSEvent.pressedMouseButtons == 0 else { return nil }
        let epoch = inputEpoch
        let seq = sessionSeq
        let extended = (target == .browsers || target == .editors) && target?.enabled == true
        let deadline = ContinuousClock.now + .milliseconds(extended ? 3000 : 300)
        // A second key-down baseline here would race the trigger's release.
        // Both snapshots use the turn's interaction counts, including trigger credit.
        let unchanged = { [weak self] in
            guard let self, self.sessionSeq == seq, self.inputEpoch == epoch,
                self.inputAllowed, !self.secureInput, NSEvent.pressedMouseButtons == 0
            else { return false }
            return self.turn.sameInputDuringPreparation(from: context, to: OptionTap.Context.current())
        }
        return FocusRecovery(
            extended: extended,
            policy: InputPolicy.match(id: front.bundleIdentifier, path: front.bundleURL?.path),
            initialValid: unchanged,
            valid: { [weak self] in
                self?.isRecording == true && ContinuousClock.now < deadline && unchanged()
            },
            prepare: { [weak self] in
                guard let target, target.enabled, let self, self.inputPreparation == nil else { return }
                self.beginPreparation(target, pid: pid)
            })
    }

    func setDesktopInput(_ target: DesktopInput, enabled: Bool) {
        target.enabled = enabled
        prepareDesktopInput()
    }
}
