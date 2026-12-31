import Cocoa

/// Main-thread ownership of one capture and its work. Devices and UI stay in AppDelegate.
@MainActor
final class TurnState {
    private(set) var id = 0
    private(set) var captureConfig = AppConfig()
    private(set) var previousRequest: Task<Void, Never>?
    var source: InputSource?
    var securityWatch: Task<Void, Never>?
    var clipboardGeneration = -1
    var targetPID: pid_t?
    var targetEpoch = 0
    var startContext: OptionTap.Context?
    var deviceTurn: RemoteF5.Turn?
    weak var deviceSource: RemoteF5?
    var interruption: InputDiagnostics.RemoteBlock?
    var remoteAudioMs: Int?
    var inputPolicy = InputPolicy.standard
    var delivery: Task<Void, Never>?
    var incompleteAudio = false
    var micUID: String?
    var followsDefault = false
    var defaultChanged = false
    var micDisconnected = false
    var processingLocally = false
    var phases: TurnPhases?
    var originalUnits: Int?
    var activeKey: Int?
    var keyReleaseCheck: Task<Void, Never>?
    var cloudClip: CloudClip?
    var localSession: LocalSession?
    var liveSpinner: Task<Void, Never>?
    var pending: Task<Void, Never>?

    /// At most one submitted request can survive for recovery. It can never paste.
    func begin(config: AppConfig, local: Bool, keepPrevious: Bool) {
        cancelPrevious()
        if keepPrevious { previousRequest = pending } else { pending?.cancel() }
        invalidate()
        originalUnits = nil
        incompleteAudio = false
        micUID = nil
        followsDefault = false
        defaultChanged = false
        micDisconnected = false
        processingLocally = local
        captureConfig = config
    }

    // A delayed focus snapshot can arrive before or after the release is accounted for.
    // Only completion consumes the credit. Reading it here never authorizes a paste.
    func remoteCredit() -> UInt32 {
        guard let deviceTurn else { return 0 }
        let downs = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
        let ups = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)
        return deviceTurn.credit(deviceSource?.snapshot, downs: downs, ups: ups)
    }

    func sameInputDuringPreparation(from baseline: OptionTap.Context, to current: OptionTap.Context) -> Bool {
        guard let startContext, baseline.frontmost == current.frontmost,
            baseline.clicksAndScrolls == current.clicksAndScrolls
        else { return false }
        if current == startContext { return true }
        guard let deviceTurn else { return false }
        let delta = current.keyChanges &- startContext.keyChanges
        return deviceTurn.permitsSnapshot(deviceSource?.snapshot, changes: delta)
    }

    func noteRemoteRelease() {
        deviceTurn?.released = true
    }

    func invalidate() {
        id += 1
        phases = nil
        deviceTurn = nil
        deviceSource = nil
        interruption = nil
        remoteAudioMs = nil
        delivery?.cancel()
        delivery = nil
        stopSpinner()
    }

    func cancelPrevious() {
        previousRequest?.cancel()
        previousRequest = nil
    }

    func stopSpinner() {
        liveSpinner?.cancel()
        liveSpinner = nil
    }

    func releaseKey() {
        keyReleaseCheck?.cancel()
        keyReleaseCheck = nil
        activeKey = nil
    }
}

extension AppDelegate {
    func cancelPending() {
        pending?.cancel()
        pending = nil
        turn.phases = nil
    }

    func startSession(_ source: InputSource) {
        syncLocalEngine()
        turn.begin(config: config, local: engine != .cloud, keepPrevious: recent.needsResult(sessionSeq))
        pending = nil
        turn.clipboardGeneration = PasteHelper.generation
        recent.begin(sessionSeq)
        recording = source
        turn.targetEpoch = inputEpoch
        turn.startContext = OptionTap.Context.current()
        if source == .remote {
            let ups = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)
            let downs = CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)
            if let state = remoteF5.snapshot {
                turn.deviceSource = remoteF5
                turn.deviceTurn = RemoteF5.Turn(
                    start: state, down: downs, up: ups,
                    systemHeld: CGEventSource.keyState(.combinedSessionState, key: RemoteF5.key),
                    interrupted: !NSEvent.modifierFlags.intersection([.option, .command, .shift, .control]).isEmpty)

            }
        }
        turn.targetPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if NSEvent.pressedMouseButtons != 0 { turn.targetPID = nil }
        let recovery = earlyInputCheck(for: turn.targetPID)
        if recovery == nil { turn.targetPID = nil }
        turn.inputPolicy = recovery?.policy ?? .standard
        learning.arm(pid: turn.targetPID, recovery: recovery)
    }

    func createLocalSession() -> LocalSession {
        let seq = sessionSeq
        let mode = turn.captureConfig.mode
        let dictionary = Task.detached(priority: .userInitiated) { VocabStore.load() }
        let session = LocalSession(
            hints: {
                await dictionary.value.localHints(learned: PersonalLexicon.shared.active)
            },
            clean: { raw in
                let vocab = await dictionary.value
                return vocab.applyDirectReplacements(LocalCleanup.apply(LocalTypography.normalize(raw), mode: mode))
            },
            preview: { [weak self] text in
                Task { @MainActor in
                    guard let self, self.sessionSeq == seq, self.turn.localSession != nil, self.isRecording else {
                        return
                    }
                    self.hud.preview(text, visible: self.showWords)
                }
            },
            onFailure: { [weak self] problem in
                Task { @MainActor in
                    guard let self, self.sessionSeq == seq, self.turn.localSession != nil else { return }
                    self.abortLocal(problem)
                }
            })
        turn.localSession = session
        return session
    }

    func stopAll() {
        SenseWorker.releaseModel()
        learning.stop()
        // Invalidate callbacks before abortStream can synchronously call onVoiceFinish.
        turn.invalidate()
        cancelPending()
        let source = recording
        recording = nil
        turn.localSession?.cancel()
        turn.localSession = nil
        turn.releaseKey()
        if source == .keyboard && !turn.micDisconnected { localMic.stop() }
        turn.cloudClip = nil
        if source == .remote { miRemote?.abortStream() }
        hud.hide()
        statusLine = "待命"
        updateIcon()
    }
}
