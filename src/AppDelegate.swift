import Cocoa
import CoreBluetooth

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let learning = CorrectionMonitor()
    var pauses = Set<SessionPause>()
    var inputEpoch = 0
    var inputPreparation: Task<Void, Never>?
    var menuDirty = true
    var learnEvent: String?
    var statusItem: NSStatusItem!
    var config: AppConfig = AppConfig()
    var localReleaseMonitor: Any?
    let localMic = LiveMicrophone()
    let inputDevices = InputDeviceObserver()
    let connectivity = Connectivity()
    var verifyingModel = false
    var modelTask: Task<Void, Never>?
    weak var modelProgressItem: NSMenuItem?
    var modelProgress = ""
    var modelNotice: String?
    var menuHasModel: Bool?
    var lastMissing: [String] = []
    var needsKeyboardRefresh = false
    var keyboardRefreshFailed = false
    var promptedForAccessibility = false
    var lastRelaunch = false
    var menuSecure = false
    var engine = Engine(rawValue: UserDefaults.standard.string(forKey: "QV26Engine") ?? "") ?? .apple
    // Persist the migration before the resolved engine can change. An automatic choice
    // must not turn into a pinned engine on the next launch.
    var localChoice: LocalChoice = {
        if let value = UserDefaults.standard.string(forKey: LocalChoice.key),
            let saved = LocalChoice(rawValue: value)
        {
            return saved
        }
        let old = UserDefaults.standard.string(forKey: "QV26Engine")
        let initial = old.flatMap(LocalChoice.init(rawValue:)) ?? .auto
        UserDefaults.standard.set(initial.rawValue, forKey: LocalChoice.key)
        return initial
    }()
    var localEnabled: Bool { engine == .apple }
    var lastRoute: String?
    var showWords = UserDefaults.standard.bool(forKey: "QV2ShowLiveWords")
    var offerSetup = false
    var guide: SetupGuide?
    var localInstalled: Bool?
    private var resourceCheck: Task<Void, Never>?
    var nativeTimes = LatencyHistory()
    var cloudTimes = LatencyHistory()
    lazy var hud = FloatingHUD()
    let remoteF5 = RemoteF5()
    var miRemote: MiRemoteATVV?
    var diagnostics = InputDiagnostics()
    weak var diagnosticsSheet: NSWindow?
    var recording: InputSource? {
        get { turn.source }
        set {
            turn.source = newValue
            watchSecureInput()
            resetOptionSession()
            invalidateMenu()
            syncSettingsAvailability()
        }
    }
    var isRecording: Bool { recording != nil }
    var canBeginRemote: Bool { inputAllowed && !secureInput && !isRecording && !isBindingKey && !checkingOption }
    var pending: Task<Void, Never>? {
        get { turn.pending }
        set {
            turn.pending = newValue
            invalidateMenu()
            syncSettingsAvailability()
        }
    }
    var settingsLocked: Bool { isRecording || pending != nil || checkingOption || isBindingKey }
    weak var cloudSaveButton: NSButton?
    weak var progressLabel: NSTextField?
    var settingsRefreshScheduled = false
    var settingsControls: [NSControl] = []
    let recent = RecentTranscripts()
    var toolHints = UserDefaults.standard.bool(forKey: "QVPublicToolHints")
    var extensions = RecognitionExtensions()
    var lastBreakdown: String?

    func applyPreferences() {
        if UserDefaults.standard.bool(forKey: "QVHasClipboardOverride") {
            config.restoreClipboard = UserDefaults.standard.bool(forKey: "QVRestoreClipboard")
        }
    }

    var isBindingKey = false
    var keyMonitor: Any?
    var optionToggleEnabled = UserDefaults.standard.bool(forKey: OptionTap.preference)
    var optionTap = OptionTap()
    var checkingOption = false
    var optionCooldown: ContinuousClock.Instant?
    var optionDeadline: ContinuousClock.Instant?
    var optionTimer: Task<Void, Never>?
    var statusLine = "待命"
    var settingsWindow: NSWindow?
    var cloudSettingsWindow: NSWindow?
    var settingsTab = 0
    let turn = TurnState()
    var sessionSeq: Int { turn.id }

    var currentModelId: String {
        config.apiProvider == "gemini" ? config.geminiModel : config.openaiModel
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let loaded = AppConfig.load()
        config = loaded.config
        applyPreferences()
        Task.detached(priority: .utility) { SpeechEdits.warmUp() }
        // Prime the executable integrity cache away from the first recognition request.
        verifyPendingModel()
        if SenseWorker.ready {
            Task.detached(priority: .utility) { _ = try? SenseRuntime.shared.verifiedRoot() }
        }
        connectivity.start()
        protectSession()
        inputDevices.start { [weak self] in self?.inputDevicesChanged() }
        if let err = loaded.error { statusLine = err }
        VocabStore.ensureDefaultFile()
        _ = ProductInfo.running
        if !PersonalLexicon.shared.reload() { learnEvent = "个人学习表不可用，已保留原文件" }
        learning.onChange = { [weak self] event in
            guard let self else { return }
            switch event {
            case .promoted:
                self.learnEvent = "已学会一条纠错，可在个人学习词库移除"
                if !self.isRecording && !self.checkingOption && self.pending == nil { self.hud.showResult("已学会 1 条纠错") }
            case .failed: self.learnEvent = "个人学习表写入失败"
            default: return
            }
            self.invalidateMenu()
            self.refreshSettings()
        }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "QuickVoiceCommunity.Primary"
        installMenu()
        updateIcon()
        // Do not prompt for new permissions during an upgrade.
        installKeyMonitors()
        if CBCentralManager.authorization == .allowedAlways { setupMiRemote() }
        syncLocalEngine()
        refreshNativeStatus()
        if offerSetup { openSetupGuide() }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                Task { @MainActor in
                    self?.refreshNativeStatus()
                    self?.miRemote?.reconnect()
                }
            }
        }
    }

    func reloadConfigIfChanged() {
        let res = AppConfig.load(fallback: config)
        if res.error == nil {
            config = res.config
            applyPreferences()
        }
    }

    func refreshNativeStatus() {
        resourceCheck?.cancel()
        resourceCheck = Task { [weak self] in
            let present = await LocalSession.installed()
            guard !Task.isCancelled else { return }
            self?.localInstalled = present
            self?.guide?.update()
            self?.invalidateMenu()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        diagnostics = InputDiagnostics()
        remoteF5.stop()
        inputDevices.stop()
        modelTask?.cancel()
        resetRecent()
        stopAll()
    }

    func abortLocal(_ error: LocalFailure) {
        stopAll()
        statusLine = error.localizedDescription
        hud.showResult(error == .missing ? "缺少中文语音资源" : "录音中断，请重试", isError: true)
        invalidateMenu()
    }

}
