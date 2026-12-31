"""Smoke-test the menu with no system status item, fields, clipboard, hardware or running app."""
from pathlib import Path
import os
import re
import subprocess as sp
import tempfile

from fixtures import SRC, REQUEST_FILES, UI_FILES, combine, module


from fixtures import closed_client, TESTS
entry = module("main")
assert entry.index('first == "--version"') < entry.index("SetupGuide.shouldOffer") < entry.index("AppDelegate()")
assert entry.index("if firstLaunch { SetupGuide.markPending() }") < entry.index("AppDelegate()")
assert "delegate.offerSetup = firstLaunch" in entry
assert "if offerSetup { openSetupGuide() }" in module("AppDelegate")
s = closed_client()
s += "\n" + combine(UI_FILES.replace("RecentTranscripts",""))
# Keep the production state/credit policy. Never open HID devices in offline tests.
i = s.index("    private var device: IOHIDDevice?")
j = s.index("\n}", i)
s = s[:i] + """
    var snapshot: State?
    func stop() { snapshot = nil }
    func bind(_ id: UUID?) { stop() }
""" + s[j:]
assert "IOHIDDeviceOpen(" not in s
s=s.replace("!IsSecureEventInputEnabled() else", "true else")
s=s.replace("var secureInput: Bool { IsSecureEventInputEnabled() }", "").replace("var menuSecure = false", "var menuSecure = false; var secureInput = false")
assert "IsSecureEventInputEnabled()" not in s
s=s.replace("var supportsSense: Bool { SenseWorker.supported }","")
s=s.replace("var sensePresent: Bool { SenseWorker.ready }","")
s=s.replace("    var modelTask: Task<Void, Never>?","    var supportsSense = true\n    var sensePresent = true\n    var modelTask: Task<Void, Never>?")
i=s.index("    var modelPending: Bool {")
j=s.index("    func verifyPendingModel()", i)
s=s[:i]+s[j:]
s=s.replace("    var sensePresent = true","    var sensePresent = true\n    var modelPending = false")
assert "var sensePresent = true" in s
# Simulated session resumes and toggle actions must never prepare a real application.
assert s.count("let app = NSWorkspace.shared.frontmostApplication,") == 1
s = s.replace("let app = NSWorkspace.shared.frontmostApplication,", "let app = NSRunningApplication?.none,")
s = s.replace("var decode: Decode = Self.decodeLocal", """var decode: Decode = { target, samples in
    guard target != .apple else { throw LocalFailure.missing }
    try await Task.sleep(for:.milliseconds(90))
    return "本机结果"
}""")
assert "var decode: Decode = Self.decodeLocal" not in s and "URLSessionConfiguration.default" not in s
assert s.count("focus = await learning.stillFocused()") == 1
s = s.replace("focus = await learning.stillFocused()", "focus = await FocusGate.check()")
assert s.count("direct = learning.direct") == 1
s = s.replace("direct = learning.direct", "direct = FocusGate.direct")
s = s.replace("let beforeCheck = OptionTap.Context.current()", "let beforeCheck = FocusGate.context")
s = s.replace("beforeCheck != OptionTap.Context.current()", "beforeCheck != FocusGate.context")
s = s.replace("checkedContext == OptionTap.Context.current() && NSEvent.pressedMouseButtons == 0", "checkedContext == FocusGate.context")
s = s.replace("turn.startContext = OptionTap.Context.current()", "turn.startContext = FocusGate.context")
s = s.replace("await learning.unconfirmedAllowed()", "FocusGate.unknown")
assert "checkedContext == FocusGate.context" in s
s += "\n" + (TESTS / "TurnFixture.swift").read_text()
s += """
@MainActor final class Prefs {
    static let standard = Prefs()
    private var values = [String:Bool]()
    private var strings = [String:String]()
    func string(forKey key:String) -> String? { strings[key] }
    func set(_ v: String, forKey key:String) { strings[key] = v }
    func object(forKey key:String) -> Any? {
        if let value = values[key] { return value }
        return strings[key]
    }
    func resetSetupFixture() { values.removeAll(); strings.removeAll() }
    func bool(forKey key:String) -> Bool { values[key] ?? false }
    func set(_ v: Bool, forKey key:String) { values[key] = v }
}
@MainActor enum PasteHelper {
    static var onRestoreFailure: (() -> Void)?
    static var generation = 0
    static func unchanged(since start:Int) -> Bool { start == generation }
    static var protectedField = false
    static func safeDestinationForCopy(_ text:String) -> Bool { !protectedField }
    static var fallbacks = [String]()
    static func copyUnsent(_ text: String, since start: Int, plan: Plan?, restore: Bool, allowed: () -> Bool) -> Bool {
        guard allowed(), !restore, start == generation else { return false }
        fallbacks.append(text)
        return true
    }
    static var calls = 0
    static var copies: [String] = []
    static var restoredGeneration: Int?
    struct Plan {}
    static var snapshots = 0
    static var denied = false
    static var switchOnSnapshot = false
    static func prepare(restoreClipboard: Bool, targetPID: pid_t?) -> Plan? {
        if restoreClipboard {
            snapshots += 1
            if switchOnSnapshot { FocusGate.context.keyChanges &+= 1 }
        }
        return denied ? nil : Plan()
    }
    static func paste(_ text:String,plan: Plan?,targetPID:pid_t?,stable: () -> Bool)->Bool {
        if FocusGate.clickDuringCommit { FocusGate.context = OptionTap.Context(frontmost:22,clicksAndScrolls:2) }
        guard plan != nil, stable() else { return false }
        calls += 1
        return true
    }
    static func copy(_ text: String) -> Bool {
        copies.append(text)
        return true
    }
}
"""
# Replace real monitor installation and physical key state before compiling the process-local harness.
i=s.index('    func installKeyMonitors() {')
j=s.index('    func routeKey(',i)
s=s[:i]+'    func installKeyMonitors() { keyMonitor = PermissionFixture.failed ? nil : true; localReleaseMonitor = true }\n'+s[j:]
s=s.replace('guard AXIsProcessTrusted() || CGPreflightListenEventAccess()', 'guard SimulatedKeyboard.trusted')
s=s.replace('CGEventSource.keyState(.combinedSessionState, key: code)', 'SimulatedKeyboard.pressed.contains(code)')
assert 'NSEvent.addGlobalMonitor' not in s and 'CGPreflightListenEventAccess' not in s
s+='\n@MainActor enum SimulatedKeyboard { static var pressed = Set<UInt16>(); static var trusted = true }\n'
# Exercise the actual router with in-memory preferences and fake audio endpoints.
s = s.replace("let localMic = LiveMicrophone()", "let localMic = SimulatedMicrophone()")
s = s.replace("submit(.keyboard(", "simulatedSubmission(.keyboard(")
s = s.replace("NSEvent.pressedMouseButtons != 0", "false")
s = s.replace("let context = OptionTap.Context.current()", "let context = OptionTap.Context(frontmost: 22, clicksAndScrolls: 0)")
s = s.replace("Self.pressed(key, flags: NSEvent.modifierFlags)", "false")
s = s.replace("CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key))", "false")
s = s.replace("CGEventSource.keyState(.combinedSessionState, key: RemoteF5.key)", "SimulatedKeyboard.pressed.contains(RemoteF5.key)")
s = s.replace("CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyUp)", "FocusGate.ups")
s = s.replace("NSEvent.modifierFlags.intersection([.option, .command, .shift, .control])", "FocusGate.modifiers")
s = s.replace("CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown)", "FocusGate.downs")
assert "CGEventSource.keyState(" not in s
assert "submit(.keyboard(" not in s and "SimulatedMicrophone()" in s
assert "let localMic = LiveMicrophone()" not in s
s = s.replace('NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.loginwindow"', 'true')
s = s.replace("panel.orderFrontRegardless()", "/* off screen */")
s = s.replace("let devices = Microphones.inputDevices()",
              'let devices = [Microphones.Device(name:"同名", uid:"a"), Microphones.Device(name:"同名", uid:"b")]')
s = s.replace("devices: Microphones.inputDevices()", "devices: []")
s = s.replace("Microphones.connected(uid)", 'Optional(uid == "fixture-device")')
assert "Microphones.connected(" not in s
s = s.replace("Microphones.defaultUID()", 'Optional("fixture-device")')
assert "Microphones.defaultUID()" not in s
s = s.replace("guard let btn = statusItem.button", "guard let btn = statusItem?.button")
s = s.replace("NSWorkspace.shared.frontmostApplication?.processIdentifier", "Optional(pid_t(22))")
s = s.replace("let recovery = earlyInputCheck(for: turn.targetPID)", "let recovery: FocusRecovery? = FocusRecovery(valid:{true},prepare:{})")
s = s.replace("learning.arm(pid: turn.targetPID, recovery: recovery)", "learning.arm(pid: nil)")
assert "let recovery = earlyInputCheck(" not in s
s = s.replace("AVCaptureDevice.authorizationStatus(for: .audio)", "PermissionFixture.mic")
s = s.replace("accessibility: AXIsProcessTrusted()", "accessibility: PermissionFixture.trusted")
s = s.replace('AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)', 'PermissionFixture.ask()')
s = s.replace("AVCaptureDevice.requestAccess(for: .audio)", "PermissionFixture.requestMicrophone")
s += """
@MainActor enum PermissionFixture {
    static var mic = AVAuthorizationStatus.authorized
    static var trusted = true
    static var asks = 0
    static var failed = false
    static func requestMicrophone(_ callback: @Sendable (Bool) -> Void) { asks += 1 }
    static func ask() -> Bool { asks += 1; return false }
}
"""
assert not any(k in s for k in ("AXIsProcessTrustedWithOptions", "AVCaptureDevice.requestAccess"))
s = s.replace("CBCentralManager.authorization == .denied", "false")
s = s.replace("panel.window.makeKeyAndOrderFront(nil)", "/* offscreen setup */").replace("NSApp.activate()", "/* offscreen */")
assert "panel.window.makeKeyAndOrderFront" not in s
s = s.replace("NSWorkspace.shared.open(url)", "_ = url")
# Keep the actual button, validation, callbacks and storage. Do not show sheets offscreen.
assert s.count("parent.beginSheet(form.panel)") == 1
s = s.replace("let parent = settingsWindow, parent.isVisible, parent.attachedSheet == nil",
              "let parent = settingsWindow, parent.attachedSheet == nil")
s = s.replace("parent.beginSheet(form.panel) { [weak form] _ in form?.cancel() }", "_ = parent")
assert "beginSheet(form.panel)" not in s
assert not any(t in s for t in ("panel.orderFrontRegardless()", "learning.arm(pid: turn.targetPID",
                                    "Microphones.inputDevices()",
                                    "AVCaptureDevice.authorizationStatus", "NSPasteboard.general"))
s = s.replace("    var menuDirty = true", "    var previewMenu: NSMenu?\n    var menuDirty = true")
s += r'''
extension AppDelegate {
    var testMenu: NSMenu {
        if previewMenu == nil { previewMenu = NSMenu() }
        menuNeedsUpdate(previewMenu!)
        return previewMenu!
    }

    func exerciseFallback() async throws {
        config.openaiApiKey = "fixture"
        config.mode = .fast
        engine = .cloud
        let pcm = [Int16](repeating:512,count:16000)
        PermissionFixture.mic = .notDetermined
        PermissionFixture.trusted = false
        precondition(testMenu.items.first?.title.contains("还差 2 项") == true)
        precondition(testMenu.item(withTitle:"允许麦克风录音…") != nil)
        precondition(PermissionFixture.asks == 0 && needsKeyboardRefresh)
        handlePermission("Privacy_Microphone")
        precondition(PermissionFixture.asks == 1)
        PermissionFixture.mic = .authorized
        precondition(testMenu.items.first?.title.contains("还差 1 项") == true)
        handlePermission("Privacy_Accessibility")
        handlePermission("Privacy_Accessibility")
        precondition(PermissionFixture.asks == 2)
        PermissionFixture.trusted = true
        secureInput = true
        _ = testMenu
        precondition(needsKeyboardRefresh)
        secureInput = false
        _ = testMenu
        precondition(!needsKeyboardRefresh && keyMonitor != nil && !keyboardRefreshFailed)
        PermissionFixture.failed = true
        needsKeyboardRefresh = true
        precondition(testMenu.items.contains { $0.title.contains("刷新失败") })
        PermissionFixture.failed = false
        precondition(!testMenu.items.contains { $0.title.contains("刷新失败") })
        precondition(Self.permissionSummary(missingPermissions).contains("权限已齐"))
        precondition(!Self.permissionSummary([]).contains("重新打开社区版"))
        precondition(Self.permissionSummary([],refreshFailed:true).contains("重新打开社区版"))
        diagnostics.polish[.accepted] = 1
        diagnostics.polish[.rejected] = 2
        diagnostics.polish[.timeout] = 3
        precondition(diagnostics.summary.contains("润色采用 1，退回 2，超时 3"))
        diagnostics = InputDiagnostics()
        for m in [AVAuthorizationStatus.notDetermined,.restricted,.denied,.authorized] {
            for ax in [true,false] {
                for remote in [true,false] {
                    let list = Self.permissionList(microphone:m,accessibility:ax,remoteDenied:remote)
                    precondition(list.count == (m == .authorized ? 0 : 1) + (ax ? 0 : 1) + (remote ? 1 : 0))
                    precondition(Self.permissionSummary(list).contains("权限已齐") == (m == .authorized && ax))
                }
            }
        }
        print("PASS 16 permission states, no startup prompts, explicit requests, deferred keyboard refresh")
        let baseline = PasteHelper.calls
        sensePresent = false
        for enhanced in [false, true] {
            supportsSense = enhanced
            reset { $0.status = 503 }
            startSession(.keyboard)
            submit(.keyboard(pcm), elapsed:Elapsed())
            await pending?.value
            let expected = enhanced ? "云端暂不可用，缺少中文听写资源。请安装听写资源或导入增强包"
                : "云端暂不可用，缺少中文听写资源。请安装听写资源或恢复联网后重试"
            precondition(testMenu.item(withTitle:expected) != nil)
            let permissionMenu = NSMenu()
            addIdleMenu(to: permissionMenu, missing: [MissingPermission(title:"蓝牙",pane:"Privacy_Bluetooth")])
            precondition(permissionMenu.item(withTitle:"蓝牙") != nil && permissionMenu.item(withTitle:expected) != nil)
            precondition(PasteHelper.calls == baseline && snapshot().paths == ["asr"] && modelTask == nil)
        }
        print("PASS missing fallback resources: actionable basic/enhanced menu, no retry, paste or download")
        sensePresent = true
        reset { $0.status = 503 }
        startSession(.remote)
        submit(.remote(pcm), elapsed:Elapsed())
        // While a turn is processing the route choice is hidden and cannot change.
        precondition(!testMenu.items.contains { $0.representedObject as? String == "local" })
        setRoute(local: true)
        precondition(engine == .cloud && testMenu.items.first?.title == "正在转成文字…")
        await pending?.value
        precondition(lastRoute == "云端暂不可用 → 本机 · 增强")
        precondition(PasteHelper.calls == baseline+1 && snapshot().paths == ["asr"])
        reset { $0.status = 503; $0.asrDelay = 80 }
        startSession(.keyboard)
        submit(.keyboard(pcm), elapsed:Elapsed())
        try await Task.sleep(for:.milliseconds(25))
        startSession(.remote)
        await turn.previousRequest?.value
        precondition(PasteHelper.calls == baseline+1 && lastRoute == "联网识别")
        reset()
        submit(.remote(pcm), elapsed:Elapsed())
        await pending?.value
        precondition(PasteHelper.calls == baseline+2 && snapshot().paths == ["asr"])
        engine = .sense
        reset()
        startSession(.keyboard)
        submit(.keyboard(pcm), elapsed:Elapsed())
        let cancelled = pending
        try await Task.sleep(for:.milliseconds(20))
        setPaused(true,reason:.screenLock)
        await cancelled?.value
        precondition(snapshot().paths.isEmpty && recent.options.isEmpty && PasteHelper.calls == baseline+2)
        print("PASS pending menu lock, 503 → Apple missing → Sense → one paste, stale turn, recovery and lock during local recognition")
    }

    func smoke() throws {
        invalidateMenu()
        // Idle: one plain header and exactly four things to click.
        precondition(testMenu.items[0].title == "准备好了" && !testMenu.items[0].isEnabled)
        let shortcut = testMenu.items.first { $0.keyEquivalent == "d" }!
        precondition(shortcut.isHidden && shortcut.allowsKeyEquivalentWhenHidden && shortcut.action == #selector(openVocabFile))
        let clickable = testMenu.items.filter { $0.action != nil && !$0.isHidden }
        precondition(clickable.count == 4 && clickable.compactMap { $0.representedObject as? String } == ["cloud", "local"])
        precondition(clickable[0].title.hasPrefix("联网识别") && clickable[1].title.hasPrefix("仅本机"))
        precondition(testMenu.item(withTitle:"设置…")?.keyEquivalent == "," && testMenu.item(withTitle:"退出 QuickVoice Community")?.keyEquivalent == "q")
        precondition(!testMenu.items.contains { $0.title.contains("构建") || $0.title.contains("SenseVoice") || $0.title.contains("尾包") })
        precondition(!learning.enabled)
        toggleLearning()
        precondition(learning.enabled)
        toggleLearning()
        precondition(!learning.enabled)
        _ = VocabStore.load()
        func progressText() -> String? {
            (vocabularyRows().first { $0.0 == "学习进度" }?.1.first as? NSTextField)?.stringValue
        }
        precondition(progressText() == nil)
        toggleLearning()
        precondition(progressText() == "暂无待学词")
        let special = TermEdit(source:"益菌",target:"义军")
        for n in 1...3 {
            let receipt = PersonalLexicon.shared.recordBatch([special])
            let label = receipt.progress.hud
            let width = (label as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:15,weight:.medium)]).width
            precondition(width <= 146 && !label.contains(special.target) && !label.contains(special.source))
            precondition(progressText() == (n == 3 ? "暂无待学词" : "1 条 \(n)/3"))
        }
        learnEvent = "已学会 1 条纠错"
        let learningPage = settingsPage(vocabularyRows())
        let grid = learningPage.subviews.compactMap { $0 as? NSGridView }.first!
        let size = grid.fittingSize
        precondition(size.width > 0 && size.width <= 580 && size.height > 0 && size.height <= 456)
        print("PASS populated learning grid fits the settings page",Int(size.width),Int(size.height))
        let list = vocabularyRows().first { $0.0 == "已经学会" }!.1.first as! NSPopUpButton
        let active = list.itemArray.first { $0.title == "益菌 → 义军（按语境）" }!
        removeLearned(active)
        precondition(PersonalLexicon.shared.active.isEmpty)
        toggleLearning()
        precondition(!learning.enabled && progressText() == nil)
        print("PASS vocabulary tab, private progress 1/3 and 2/3, HUD width, contextual badge, removal and disable")
        let entry = TermEdit(source:"蓝皮",target:"蓝瓶")
        for _ in 0..<3 { _ = PersonalLexicon.shared.record(entry,session:UUID()) }
        invalidateMenu()
        precondition(PersonalLexicon.shared.active.count == 1)
        let remove = NSMenuItem()
        remove.representedObject = ["蓝皮", "蓝瓶"]
        removeLearned(remove)
        precondition(PersonalLexicon.shared.active.isEmpty)
'''
s+=r'''
        let cloud = testMenu.items.first { $0.representedObject as? String == "cloud" }!
        let local = testMenu.items.first { $0.representedObject as? String == "local" }!
        precondition(engine == .cloud && cloud.state == .on && local.state == .off && localChoice == .auto)
        sensePresent=false
        // "仅本机" with no enhanced pack quietly uses Apple dictation and never blocks.
        chooseRoute(local)
        precondition(engine == .apple && canUseSelectedEngine() && testMenu.items[0].title == "准备好了")
        precondition(testMenu.items.first { $0.representedObject as? String == "local" }?.state == .on)
        // Only an explicit "只用增强包" without the pack pauses, offers repair, and never goes to the cloud.
        setLocalChoice(.sense)
        precondition(engine == .sense && !canUseSelectedEngine() && modelTask == nil)
        precondition(testMenu.items[0].title == "增强包还没装好")
        precondition(testMenu.item(withTitle:"下载增强包（249 MB）")?.isEnabled == true)
        precondition(testMenu.item(withTitle:"下载增强包（模型用 ModelScope）")?.isEnabled == true)
        precondition(testMenu.item(withTitle:"从文件导入…") != nil)
        supportsSense = false
        let rows = commonRows()
        let basic = rows.filter { $0.0 == "本机引擎" }
        precondition(basic.count == 1 && !rows.contains { $0.0 == "让本机更准" || $0.0 == "下载增强包" })
        let labels = basic[0].1.compactMap { ($0 as? NSTextField)?.stringValue }
        precondition(labels == ["苹果自带", "如需 SenseVoice，请构建含增强引擎的版本。"])
        print("PASS basic settings row and SenseVoice guidance")
        invalidateMenu()
        precondition(testMenu.item(withTitle:"下载增强包（249 MB）") == nil)
        precondition(testMenu.item(withTitle:"从文件导入…") == nil)
        downloadModel()
        precondition(modelTask == nil && !canUseSelectedEngine() && engine == .sense)
        restoreAutoLocal()
        supportsSense = true
        precondition(localChoice == .auto && engine == .apple)
        sensePresent=true
        invalidateMenu()
        _ = testMenu
        precondition(engine == .sense && AppDelegate().engine == .sense && AppDelegate().localChoice == .auto)
        var savedModel = AppConfig()
        savedModel.openaiModel = "private-model"
        savedModel.openaiApiKey = "fixture"
        let models = CloudModel.choices(for: savedModel)
        precondition(models.count == CloudModel.presets.count+1 && models.last?.id == "private-model")
        let custom = models.last!
        let other = "https://fixture.invalid/v1"
        precondition(custom.validationError(base:other,credential:"fixture",current:savedModel) != nil)
        precondition(custom.validationError(base:other,credential:"changed",current:savedModel) == nil)
        let google = models.first { $0.provider == .gemini }!
        var draft = savedModel
        google.apply(to:&draft, base:other, credential:"",google:"fake")
        precondition(!google.usesServiceFields && custom.usesServiceFields)
        precondition(draft.openaiApiKey == "fixture" && draft.openaiBaseURL != other)
        google.apply(to:&savedModel,base:other,credential:"changed",google:"fake")
        precondition(savedModel.openaiApiKey == "fixture" && savedModel.geminiModel == google.id)
        precondition(savedModel.activeApiKey() == "fake" && savedModel.openaiBaseURL != other)
        print("PASS model identity, custom entry, host change guard and provider isolation")
        precondition(!CloudModel.compatible(model:"whisper-large-v3-turbo",base:"https://api.siliconflow.cn/v1"))
        precondition(!CloudModel.compatible(model:"Qwen/Qwen3-ASR-1.7B",base:"https://api.groq.com/openai/v1"))
        precondition(CloudModel.compatible(model:"Qwen/Qwen3-ASR-1.7B",base:"https://api.siliconflow.cn/v1"))
        setLocalChoice(.apple)
        precondition(localEnabled && !showWords)
        togglePreview()
        precondition(showWords)
        recording = .keyboard
        precondition(!testMenu.items.contains { $0.representedObject as? String == "cloud" })
        chooseRoute(cloud)
        precondition(localEnabled)
        recording = nil
        chooseRoute(cloud)
        precondition(engine == .cloud && AppDelegate().engine == .cloud)
        setLocalChoice(.auto)
        precondition(engine == .cloud && localChoice == .auto)
        let devices = [Microphones.Device(name:"同名",uid:"a"),Microphones.Device(name:"同名",uid:"b")]
        precondition(Microphones.resolve(name:"同名", uid:"", devices:devices) == nil)
        precondition(Microphones.resolve(name:"同名", uid:"b", devices:devices) == "b")
        precondition(Microphones.resolve(name:"同名", uid:"c", devices:devices) == nil)
        let left = NSEvent.ModifierFlags(rawValue:NSEvent.ModifierFlags.option.rawValue | UInt(NX_DEVICELALTKEYMASK))
        precondition(Self.pressed(58,flags:left) && !Self.pressed(61,flags:left))
        precondition(!Self.pressed(58,flags:[]) && Self.pressed(61,flags:.option))
        var history = LatencyHistory()
        for k in 1...31 { history.add(Double(k)) }
        precondition(history.samples.count == 30 && history.samples.first == 2)
        precondition(history.summary.contains("P95 30 ms"))
        precondition(LatencyHistory.label(0.05) == "<1 ms")
'''
s+=r'''
        for m in InputMode.allCases {
            applyMode(m)
            precondition(AppConfig.load().config.mode == m)
        }
        startSession(.keyboard)
        startSession(.remote)
        handleTranscriptionResult(.success("旧"),seq:1,elapsed:Elapsed(),snapshot:config, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        precondition(PasteHelper.calls == 0 && recent.unsent == nil)
        recording = nil
        turn.targetPID = 33
        handleTranscriptionResult(.success("未送出"),seq:2,elapsed:Elapsed(),snapshot:config, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        precondition(PasteHelper.calls == 0 && recent.unsent == "未送出")
        precondition(PasteHelper.fallbacks == ["未送出"] && statusLine == "已复制，请按 ⌘V")
        precondition(testMenu.items[0].title == "文字没能自动填进去")
        precondition(testMenu.items.contains{$0.title == "复制这句话"} && testMenu.item(withTitle:"清除暂存文字") != nil)
        precondition(!testMenu.items.contains{$0.title.contains("未送出")})
        startSession(.keyboard)
        recording = nil
        PasteHelper.generation += 1
        handleTranscriptionResult(.success("焦点失效"),seq:3,elapsed:Elapsed(),snapshot:config,target:.blocked, checkedContext: FocusGate.context)
        precondition(PasteHelper.calls == 0 && recent.unsent == "焦点失效" && PasteHelper.fallbacks.count == 1 && statusLine.contains("菜单"))
        startSession(.keyboard)
        recording = nil
        handleTranscriptionResult(.success("当前"),seq:4,elapsed:Elapsed(),snapshot:config, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        precondition(PasteHelper.calls == 1 && statusLine.contains("ms"))

'''
s+=r'''
        startSession(.keyboard)
        recording = nil
        turn.incompleteAudio = true
        handleTranscriptionResult(.success("本地"),seq:5,elapsed:Elapsed(),snapshot:config,local:true, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        precondition(statusLine.contains("可能不完整"))
        precondition(PasteHelper.calls == 2 && nativeTimes.samples.count == 1 && cloudTimes.samples.count == 1)
        precondition(diagnostics.counts[.sent] == 2)
        diagnostics.record(.editing)
        diagnostics.record(.metadata)
        precondition(diagnostics.summary.contains("编辑能力未确认 1") && diagnostics.summary.contains("选区或字数异常 1"))
        diagnostics.record(.focus,retried:true)
        precondition(diagnostics.recovered==0)
        diagnostics.record(.sent,original:14,final:11,retried:true)
        precondition(diagnostics.recovered==1 && diagnostics.summary.contains("14 → 成稿 11"))
        diagnostics.remote(total:640,tail:3,first:92,audio:2048,drain:140,delayed:true)
        let summary = diagnostics.summary
        precondition(summary.contains("92 ms") && summary.contains("2048 ms") && summary.contains("640 包"))
        precondition(!summary.contains("焦点失效") && !summary.contains("未送出"))
        clearTimes()
        precondition(diagnostics.summary == InputDiagnostics().summary)
        print("PASS volatile counts, remote timing, numbers only and manual clear")
        precondition(nativeTimes.samples.isEmpty && cloudTimes.samples.isEmpty)
        print("PASS fresh local default, two-way route, automatic local choice, pinned pack repair, route lock, preview, UID, modifier sides and timing reset")
'''
s+=r'''
        let tmpConfig = URL(fileURLWithPath:FileManager.default.currentDirectoryPath).appendingPathComponent(".config/quickvoice-community/config.json")
        let intact = try Data(contentsOf:tmpConfig)
        let broken = Data("{".utf8)
        try broken.write(to:tmpConfig)
        let previousMode = config.mode
        applyMode(previousMode == .adaptive ? .fast : .adaptive)
        let afterAttempt = try Data(contentsOf:tmpConfig)
        precondition(config.mode == previousMode && statusLine.contains("无法读取") && afterAttempt == broken)
        try intact.write(to:tmpConfig)
        print("PASS invalid settings leave disk and selected mode unchanged")
        let lockPath = tmpConfig.deletingLastPathComponent().appendingPathComponent(".config.lock")
        let held = open(lockPath.path, O_RDWR | O_NOFOLLOW)
        precondition(held >= 0 && flock(held, LOCK_EX | LOCK_NB) == 0)
        applyMode(previousMode == .adaptive ? .fast : .adaptive)
        precondition(config.mode == previousMode && statusLine.contains("正在保存") && !statusLine.contains("权限"))
        close(held)
        print("PASS contended settings keep selection and show a specific busy message")
        let posted = PasteHelper.calls
        precondition(!config.restoreClipboard && !toolHints)
        toggleClipboard()
        toggleToolHints()
        precondition(config.restoreClipboard && toolHints)
        reloadConfigIfChanged()
        precondition(config.restoreClipboard)
        toggleToolHints()
        toggleClipboard()

        startSession(.remote)
        let before = sessionSeq
        recording = nil
        precondition(recent.startRequest(before))
        pending = Task { }
        precondition(testMenu.item(withTitle: "取消") != nil && testMenu.items[0].title == "正在转成文字…")
        startSession(.remote)
        let next = sessionSeq
        precondition(turn.previousRequest != nil && pending == nil)
        precondition(!received("未处理的前一句", for: before, elapsed: Elapsed(), polishing: true))
        precondition(!testMenu.items.contains { $0.title.contains("未处理的前一句") })
        let copyPrevious = testMenu.items.first { $0.title == "复制上一句原话" }!
        copyRecent(copyPrevious)
        precondition(PasteHelper.copies == ["未处理的前一句"] && recording == .remote)
        recording = nil
        handleTranscriptionResult(.success("本轮提交"), seq: next, elapsed: Elapsed(), snapshot: config, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        handleTranscriptionResult(.success("重复回调"), seq: next, elapsed: Elapsed(), snapshot: config, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        precondition(PasteHelper.calls == posted + 1)
        startSession(.remote)
        recording = nil
        pending = Task {}
        let id = sessionSeq
        precondition(recent.startRequest(id))
        precondition(received("修饰之前", for: id, elapsed: Elapsed(), polishing: true))
        let copyActive = testMenu.items.first { $0.title == "复制刚才说的原话" }!
        copyRecent(copyActive)
        precondition(pending == nil && PasteHelper.copies.last == "修饰之前")
        handleTranscriptionResult(.success("修饰之后"), seq: id, elapsed: Elapsed(), snapshot: config, target:.verified, plan:PasteHelper.Plan(), checkedContext: FocusGate.context)
        precondition(PasteHelper.calls == posted + 1)
        startSession(.remote)
        recording = nil
        pending = Task {}
        let cancel = testMenu.item(withTitle: "取消")!
        cancelProcessing(cancel)
        precondition(pending == nil)
        startSession(.remote)
        recording = nil
        pending = Task {}
        cancelProcessing(cancel)
        precondition(pending != nil)
        setPaused(true, reason: .screenLock)
        setPaused(true, reason: .inactiveUser)
        setPaused(true, reason: .systemSleep)
        precondition(!inputAllowed)
        setPaused(false, reason: .systemSleep)
        setPaused(false, reason: .inactiveUser)
        precondition(!inputAllowed)
        setPaused(false, reason: .screenLock)
        precondition(inputAllowed)
        precondition(pending == nil && recent.options.isEmpty && turn.previousRequest == nil)
        copyRecent(copyActive)
        precondition(PasteHelper.copies.count == 2)
        precondition(!received("迟到的回调", for: id, elapsed: Elapsed(), polishing: false))
        print("PASS stale session, original recovery, explicit copy, cancel binding, single paste and clear on lock")
        print("PASS offscreen menu, four clickable items when idle, opt-out and removal, four cloud modes, stale completion, changed app and field, mock paste")
    }
}
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
try checkSetupGuide()
precondition(AppDelegate().engine == .apple && !AppDelegate().learning.enabled)
for (old,expected) in [("apple",LocalChoice.apple),("sense",.sense),("cloud",.auto),("",.auto)] {
    Prefs.standard.set("", forKey: LocalChoice.key)
    Prefs.standard.set(old, forKey:"QV26Engine")
    let migrated = AppDelegate()
    precondition(migrated.localChoice == expected)
    migrated.setRoute(local:false)
    precondition(AppDelegate().localChoice == expected)
}
print("PASS legacy Apple and enhanced choices survive route changes, fresh install defaults to automatic")
'''
s += "\n" + (TESTS / "DesktopInputFixture.swift").read_text() + "\n"
s += (TESTS / "LearningPanel.swift").read_text() + "\n"
s += r'''
let delegate = AppDelegate()
try delegate.smoke()
try AppDelegate().exerciseLearningPanel()
let fallbackCheck = AppDelegate()
try await fallbackCheck.exerciseFallback()
let turnCheck = AppDelegate()
try await turnCheck.exerciseTurnIsolation()
extension AppDelegate {
    func checkUncertainCopy() {
        let calls = PasteHelper.calls
        let copies = PasteHelper.fallbacks.count
        for blocked in [false,true] {
            startSession(.keyboard)
            recording = nil
            PasteHelper.protectedField = blocked
            handleTranscriptionResult(.success("焦点变化"),seq:sessionSeq,elapsed:Elapsed(),snapshot:config,target:.blocked, checkedContext: FocusGate.context)
            precondition(PasteHelper.calls == calls && PasteHelper.fallbacks.count == copies+1)
            precondition(blocked ? statusLine.contains("菜单") : statusLine == "已复制，请按 ⌘V")
        }
        PasteHelper.protectedField = false
        print("PASS uncertain focus copies once unless protected")
    }
}
AppDelegate().checkUncertainCopy()
'''
s += (TESTS / "SetupFixture.swift").read_text() + "\n"
s += (SRC.parent / "tests/OptionToggleFixture.swift").read_text()
s += "\nlet keyboardCheck = AppDelegate()\nkeyboardCheck.exerciseOptionMode()\n"
with tempfile.TemporaryDirectory() as tmp:
 p=Path(tmp)
 files=['main.swift','Product.swift','Correction.swift','LearningEdits.swift','Study.swift']+['LiveMicrophone.swift','LiveSpeech.swift','SpeechPass.swift']
 for f in files:
    code=s if f=='main.swift' else module(Path(f).stem)
    code=code.replace('UserDefaults.standard','Prefs.standard')
    if f=="Study.swift":
        code=code.replace("NSPasteboard.general.changeCount", "PasteHelper.generation")
        assert "NSPasteboard" not in code
        setter = 'AXUIElementSetAttributeValue(field, "AXSelectedText" as CFString, text as CFString) == .success'
        assert code.count(setter) == 1
        code = code.replace(setter, 'FocusGate.insert(text)')
        assert 'AXUIElementSetAttributeValue(' not in code
        code += """
extension DirectInsertion {
    static func fixture(_ pid:pid_t) -> DirectInsertion {
        DirectInsertion(AXUIElementCreateApplication(getpid()),pid:pid)
    }
}
"""
    (p/f).write_text(code)
 flags = ['-D','QV_SENSE_REUSE'] if os.environ.get('QV_TEST_REUSE') == '1' else []
 sp.run(['swiftc','-swift-version','6','-warnings-as-errors',*flags,*files,'-o','smoke'],cwd=p,check=True)
 import sys
 if '--check' not in sys.argv:
    render = "--render" in sys.argv
    if "--setup-preview" in sys.argv:
        sp.run(["./smoke", "--setup-preview"],cwd=p,check=True,timeout=20)
        for name in ["start","missing","ready"]:
            with Path(name+".png").open("xb") as out:
                out.write((p/(name+".png")).read_bytes())
        sys.exit(0)
    sp.run(['./smoke']+(['--render'] if render else []),cwd=p,check=True,timeout=20)
    if render:
        with Path("hud.png").open("xb") as out:
            out.write((p/"hud.png").read_bytes())
        with Path("check.png").open("xb") as out:
            out.write((p/"check.png").read_bytes())
