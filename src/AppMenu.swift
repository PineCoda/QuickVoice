import AVFoundation
import ApplicationServices
import Cocoa
import CoreBluetooth

// The status-bar menu shows only what can be done right now, in plain words.
// Everything else lives in the settings window (Settings.swift).
extension AppDelegate {
    func installMenu() {
        let menu = NSMenu()
        menu.delegate = self
        menuNeedsUpdate(menu)
        statusItem.menu = menu
    }

    // Avoid enumerating hardware or building submenus on the recognition path.
    func invalidateMenu() { menuDirty = true }

    func refreshKeyboardIfNeeded(missing: [MissingPermission]) {
        let failed = keyboardRefreshFailed
        if missing.contains(where: { $0.pane == "Privacy_Accessibility" }) {
            needsKeyboardRefresh = true
            keyboardRefreshFailed = false
        } else if needsKeyboardRefresh && !settingsLocked && !secureInput && inputAllowed {
            installKeyMonitors()
            keyboardRefreshFailed = keyMonitor == nil || localReleaseMonitor == nil
            needsKeyboardRefresh = keyboardRefreshFailed
            if !keyboardRefreshFailed { prepareDesktopInput() }
        }
        if failed != keyboardRefreshFailed { invalidateMenu() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let secure = secureInput
        if menuSecure != secure {
            menuSecure = secure
            menuDirty = true
        }
        let present = sensePresent
        let missing = missingPermissions
        let relaunch = ProductInfo.needsRelaunch
        let panes = missing.map(\.pane)
        refreshKeyboardIfNeeded(missing: missing)
        if lastMissing != panes || lastRelaunch != relaunch {
            lastMissing = panes
            if statusItem != nil { updateIcon() }
            lastRelaunch = relaunch
            menuDirty = true
        }
        if menuHasModel != present {
            menuHasModel = present
            menuDirty = true
            syncLocalEngine()
            refreshSettings()
        }
        // The recording menu shows a clock, so it is rebuilt each time it opens. It is tiny.
        guard menuDirty || isRecording else { return }
        menuDirty = false
        menu.removeAllItems()
        if menuSecure {
            addHeader("安全输入已开启", to: menu, warn: true)
            addNote("请先离开密码框或退出安全输入", to: menu)
            if pending != nil { addCancelProcessing(to: menu) }
            addFooter(to: menu)
        } else if checkingOption {
            addCheckMenu(to: menu)
        } else if isBindingKey {
            addHeader("请按下要用的键…", to: menu)
            addNote("按下后自动保存", to: menu)
            addAction("取消绑定（Esc）", #selector(cancelBinding), to: menu)
        } else if isRecording {
            addRecordingMenu(to: menu)
        } else if pending != nil {
            addProcessingMenu(to: menu)
        } else {
            addIdleMenu(to: menu, missing: missing)
        }
    }

    // MARK: Building blocks

    @discardableResult
    func addHeader(_ text: String, to menu: NSMenu, warn: Bool = false) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize),
                .foregroundColor: warn ? NSColor.systemOrange : NSColor.labelColor,
            ])
        item.isEnabled = false
        menu.addItem(item)
        return item
    }

    func addNote(_ text: String, to menu: NSMenu) {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
    }

    @discardableResult
    func addAction(_ title: String, _ action: Selector, to menu: NSMenu, main: Bool = false, key: String = "")
        -> NSMenuItem
    {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        if main {
            item.attributedTitle = NSAttributedString(
                string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
        }
        menu.addItem(item)
        return item
    }

    private func addFooter(to menu: NSMenu) {
        menu.addItem(.separator())
        addAction("设置…", #selector(openSettings), to: menu, key: ",")
        let shortcut = addAction("打开我的词库…", #selector(openVocabFile), to: menu, key: "d")
        shortcut.isHidden = true
        shortcut.allowsKeyEquivalentWhenHidden = true
        addAction("退出 QuickVoice Community", #selector(quitApp), to: menu, key: "q")
    }

    // MARK: States

    private func addCheckMenu(to menu: NSMenu) {
        addHeader("正在测试按键 · 不会录音", to: menu)
        addNote("按一下右 Option 看看", to: menu)
        let result =
            statusLine
            .replacingOccurrences(of: "按键检测 · ", with: "")
            .replacingOccurrences(of: " · 不开麦", with: "")
        if !result.isEmpty && result != "待命" { addNote("结果：\(result)", to: menu) }
        menu.addItem(.separator())
        addAction("结束测试（Esc）", #selector(toggleOptionCheck), to: menu)
    }

    private func addRecordingMenu(to menu: NSMenu) {
        if recording == .remote {
            addHeader(turn.incompleteAudio ? "已暂停接收" : "● 正在听遥控器", to: menu, warn: turn.incompleteAudio)
            let release = turn.incompleteAudio ? "请松键转写已录部分" : "松开话筒键就结束"
            addNote(miRemote?.finishing == true ? "正在收尾…" : release, to: menu)
        } else if let left = optionRemaining {
            let used = max(0, OptionTap.recordingLimit - left)
            if turn.micDisconnected {
                addHeader("录音已中断", to: menu, warn: true)
            } else {
                addHeader(String(format: "● 正在录音　%d:%02d", used / 60, used % 60), to: menu)
            }
            if left <= 30 && !turn.micDisconnected {
                let warn = NSMenuItem(title: "还剩 \(left) 秒，到时会自动转写", action: nil, keyEquivalent: "")
                warn.attributedTitle = NSAttributedString(
                    string: warn.title, attributes: [.foregroundColor: NSColor.systemOrange])
                warn.isEnabled = false
                menu.addItem(warn)
            }
            menu.addItem(.separator())
            addAction("说完了，转成文字", #selector(stopOptionRecording(_:)), to: menu, main: true)
                .representedObject = sessionSeq
            addAction("不要了，取消（Esc）", #selector(cancelOptionRecording(_:)), to: menu)
                .representedObject = sessionSeq
            if left > 30 {
                menu.addItem(.separator())
                addNote("再按一下右 Option 也能结束", to: menu)
            }
        } else {
            addHeader(turn.micDisconnected ? "录音已中断" : "● 正在录音", to: menu, warn: turn.micDisconnected)
            addNote("松开按键就结束", to: menu)
        }
        if recording == .keyboard {
            if turn.micDisconnected {
                addNote("请确认转写已录部分，或取消", to: menu)
            } else if turn.defaultChanged {
                addNote("本句仍用原麦克风，下句跟随系统", to: menu)
            }
        }
        if recent.options.contains(where: { $0.id != sessionSeq }) {
            menu.addItem(.separator())
            addRecoveryItems(to: menu)
        }
    }

    private func addProcessingMenu(to menu: NSMenu) {
        addHeader("正在转成文字…", to: menu)
        let uploading = engine == .cloud && !turn.processingLocally
        if engine == .cloud {
            addNote(turn.processingLocally ? "已改用本机识别" : "联网识别中", to: menu)
        } else {
            addNote("本机识别中 · 不上传", to: menu)
        }
        menu.addItem(.separator())
        addRecoveryItems(to: menu)
        addCancelProcessing(to: menu)
        if uploading { addNote("取消无法撤回已上传的录音", to: menu) }
    }

    private func addIdleMenu(to menu: NSMenu, missing: [MissingPermission]) {
        let options = recent.options
        let unsent = options.contains { $0.kind == .unsent && $0.id == sessionSeq }
        let blocked = engine == .sense && !sensePresent
        if keyboardRefreshFailed {
            addNote("按键监听刷新失败，请退出并重新打开社区版", to: menu)
        }
        if !missing.isEmpty {
            let required = missing.filter { $0.pane != "Privacy_Bluetooth" }
            addHeader(required.isEmpty ? "遥控器需要蓝牙权限" : "设置语音输入 · 还差 \(required.count) 项权限", to: menu, warn: true)
            if !required.isEmpty { addNote("请为 QuickVoice Community 单独授权", to: menu) }
            for (index, permission) in missing.enumerated() {
                addAction(permission.title, #selector(openPrivacy(_:)), to: menu, main: index == 0)
                    .representedObject = permission.pane
                addNote(permission.purpose, to: menu)
            }
            addAction("检查权限…", #selector(requestPermissions), to: menu)
            if let notice = idleNotice {
                addNote(notice, to: menu)
            } else {
                addNote("授权后重新打开菜单，检查状态", to: menu)
            }
        } else if blocked {
            addHeader(supportsSense ? "增强包还没装好" : "当前构建无增强引擎", to: menu, warn: true)
            addNote("设置里选了「只用增强包」，暂时不能录音", to: menu)
            addNote("不会自动改用联网", to: menu)
            menu.addItem(.separator())
            addModelActions(to: menu, busy: false)
            addAction("改回自动（先用苹果自带的）", #selector(restoreAutoLocal), to: menu)
        } else if unsent {
            let unsure = statusLine.contains("写入未确认") || statusLine == "已发送，请看输入框"
            addHeader(unsure ? "请先核对输入框，避免重复输入" : "文字没能自动填进去", to: menu, warn: true)
            menu.addItem(.separator())
            addRecoveryItems(to: menu)
            addAction("清除暂存文字", #selector(forgetRecent(_:)), to: menu).representedObject = sessionSeq
            addNote("每句最多保留 1 分钟", to: menu)
        } else {
            let response = statusLine == "输入框已响应"
            let unconfirmed = statusLine.hasPrefix("已发送，请看输入框")
            let direct = statusLine.hasPrefix("已请求直写")
            let pasted =
                (statusLine.hasPrefix("已发送粘贴") || direct || response || unconfirmed)
                && options.contains { $0.id == sessionSeq }
            let heading = response || unconfirmed ? statusLine : (direct ? "已请求直写" : "已发送粘贴指令")
            addHeader(pasted ? heading : "准备好了", to: menu)
            if let notice = idleNotice { addNote(notice, to: menu) }
            if !pasted {
                addNote(triggerHint, to: menu)
                addRemoteLine(to: menu)
            }
            if learning.enabled, let learnEvent, !menuSecure {
                addNote("学习 · " + learnEvent, to: menu)
            }
            if lastRelaunch { addNote("新版已装好，退出后重新打开就能用", to: menu) }
            addModelProgress(to: menu)
            if !options.isEmpty {
                if pasted { addNote(unconfirmed ? "请先核对文字，避免重复粘贴" : "没看到文字？可以再复制一次", to: menu) }
                addRecoveryItems(to: menu)
            }
        }

        if !missing.isEmpty || blocked {
            if !options.isEmpty {
                menu.addItem(.separator())
                addRecoveryItems(to: menu)
            }
        } else {
            menu.addItem(.separator())
            addRouteChoices(to: menu)
        }
        addFooter(to: menu)
    }

    /// Turns technical status lines into a short note, or hides routine ones.
    private var idleNotice: String? {
        let line = statusLine
        if line.hasPrefix("安全输入已开启") && !menuSecure { return nil }
        let routine = [
            "待命", "已发送粘贴", "已请求直写", "输入框已响应", "已发送，请看输入框", "已复制文字", "已清除暂存文字", "设置已保存", "已绑定", "轻按右 Option",
            "已恢复按住说话", "未自动粘贴", Self.modelReady,
        ]
        if routine.contains(where: { line.hasPrefix($0) }) { return nil }
        if line.hasPrefix("失败：") { return "没能转成文字，请检查识别方式和设置" }
        if line == "未识别到语音" { return "刚才没听到说话" }
        if line.hasPrefix("已取消") { return "已取消" }
        return line
    }

    private func addRemoteLine(to menu: NSMenu) {
        guard let miRemote else { return }
        if miRemote.isConnected {
            UserDefaults.standard.set(true, forKey: "QVRemoteSeen")
            addNote("小米遥控器：已连接，按住话筒键说话", to: menu)
        } else if UserDefaults.standard.bool(forKey: "QVRemoteSeen") {
            addAction("小米遥控器没连上 · 点这里重连", #selector(reconnectMiRemote), to: menu)
        }
    }

    private func addRouteChoices(to menu: NSMenu) {
        for (local, name, detail) in [(false, "联网识别", "更准，录音会上传"), (true, "仅本机", "不上传")] {
            let item = NSMenuItem(title: name, action: #selector(chooseRoute(_:)), keyEquivalent: "")
            let text = NSMutableAttributedString(
                string: name, attributes: [.font: NSFont.menuFont(ofSize: NSFont.systemFontSize)])
            text.append(
                NSAttributedString(
                    string: "　" + detail,
                    attributes: [
                        .font: NSFont.menuFont(ofSize: NSFont.smallSystemFontSize),
                        .foregroundColor: NSColor.secondaryLabelColor,
                    ]))
            item.attributedTitle = text
            item.target = self
            item.representedObject = local ? "local" : "cloud"
            item.state = (engine != .cloud) == local ? .on : .off
            item.toolTip = name + "：" + detail
            menu.addItem(item)
        }
    }

    // MARK: Permissions

    struct MissingPermission {
        let title: String
        let pane: String
        var purpose: String {
            switch pane {
            case "Privacy_Microphone": "用电脑麦克风录音"
            case "Privacy_Accessibility": "识别全局按键，向当前输入框粘贴"
            default: "仅小米遥控器需要，不影响键盘录音"
            }
        }
    }

    /// Only what blocks typing by voice. Bluetooth is listed only after the user has used the remote.
    var missingPermissions: [MissingPermission] {
        Self.permissionList(
            microphone: AVCaptureDevice.authorizationStatus(for: .audio),
            accessibility: AXIsProcessTrusted(),
            remoteDenied: CBCentralManager.authorization == .denied
                && UserDefaults.standard.bool(forKey: "QVRemoteSeen"))
    }

    static func permissionList(microphone: AVAuthorizationStatus, accessibility: Bool, remoteDenied: Bool)
        -> [MissingPermission]
    {
        var list: [MissingPermission] = []
        if microphone != .authorized {
            list.append(
                MissingPermission(
                    title: microphone == .notDetermined ? "允许麦克风录音…" : "打开麦克风权限…", pane: "Privacy_Microphone"))
        }
        if !accessibility {
            list.append(MissingPermission(title: "打开辅助功能权限…", pane: "Privacy_Accessibility"))
        }
        if remoteDenied {
            list.append(MissingPermission(title: "打开蓝牙权限（遥控器用）…", pane: "Privacy_Bluetooth"))
        }
        return list
    }

    @objc func openPrivacy(_ sender: Any?) {
        guard let pane = (sender as? NSMenuItem)?.representedObject as? String else { return }
        handlePermission(pane)
    }

    func handlePermission(_ pane: String) {
        guard !settingsLocked, inputAllowed, !secureInput,
            missingPermissions.contains(where: { $0.pane == pane })
        else { return }
        if pane == "Privacy_Accessibility" && !promptedForAccessibility {
            promptedForAccessibility = true
            _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
            invalidateMenu()
            return
        }
        // First ask the system prompt; if the user already refused, open the right settings page.
        let undecided =
            pane == "Privacy_Microphone" && AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined
        if undecided {
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] _ in
                Task { @MainActor in self?.guide?.update() }
            }
        }
        if !undecided,
            let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")
        {
            NSWorkspace.shared.open(url)
        }
        invalidateMenu()
    }

    // MARK: Actions

    @objc func chooseRoute(_ item: NSMenuItem) {
        guard let id = item.representedObject as? String else { return }
        guard id == "local" || id == "cloud" else { return }
        setRoute(local: id == "local")
    }

    @objc func clearTimes() {
        diagnostics = InputDiagnostics()
        turn.originalUnits = nil
        turn.phases = nil
        nativeTimes = LatencyHistory()
        cloudTimes = LatencyHistory()
        invalidateMenu()
    }

    @objc func togglePreview() {
        showWords.toggle()
        UserDefaults.standard.set(showWords, forKey: "QV2ShowLiveWords")
        if !showWords && turn.localSession != nil { hud.hidePreview() }
        invalidateMenu()
    }

    @objc func showVersion() {
        let box = NSAlert()
        box.messageText = "QuickVoice Community " + ProductInfo.displayVersion
        box.informativeText =
            "应用程序中的版本　\(ProductInfo.displayInstalled)\n\(ProductInfo.location)\n\n运行位置\n\(Bundle.main.bundleURL.path)\n\n已内置 \(AITerms.hints.count) 个工具名和常用术语。"
        box.addButton(withTitle: "好")
        box.runModal()
    }

    @objc func toggleLearning() {
        learning.stopObserving()
        learning.enabled.toggle()
        learnEvent = nil
        UserDefaults.standard.set(learning.enabled, forKey: "QVStudyEnabled")
        invalidateMenu()
    }

    @objc func removeLearned(_ item: NSMenuItem) {
        guard let pair = item.representedObject as? [String], pair.count == 2 else { return }
        learning.stopObserving()
        let ok = PersonalLexicon.shared.remove(TermEdit(source: pair[0], target: pair[1]))
        learnEvent = ok ? "已删除。重新订正 3 处可以再学会" : "删除失败，原词表已保留"
        invalidateMenu()
    }

    @objc func reconnectMiRemote() {
        miRemote?.reconnect()
        if inputAllowed, !isRecording, pending == nil, remoteF5.snapshot == nil {
            remoteF5.bind(miRemote?.connectedIdentifier)
        }
    }

    @objc func startBinding() {
        guard !settingsLocked, !optionToggleEnabled else { return }
        optionTap.reset()
        isBindingKey = true
        settingsWindow?.orderOut(nil)
        if NSApp.isActive { NSApp.hide(nil) }
        statusLine = "请按下要绑定的键盘键…"
        updateIcon()
        invalidateMenu()
    }

    @objc func openVocabFile() {
        guard VocabStore.ensureDefaultFile(), NSWorkspace.shared.open(VocabStore.vocabURL) else {
            statusLine = "无法打开词库，请检查文件和目录权限"
            invalidateMenu()
            return
        }
    }

    /// Commit only the requested change. An unreadable settings file must survive.
    @discardableResult
    func updateConfig(_ change: (inout AppConfig) -> Void) -> Bool {
        do {
            config = try config.updating(change)
        } catch {
            switch error {
            case AppConfig.SaveError.busy: statusLine = "其他设置正在保存，本次未保存，请稍后重试"
            case is DecodingError: statusLine = "设置文件无法读取，已保留原来的设置"
            default: statusLine = "设置没有保存，请检查文件权限和可用空间"
            }
            invalidateMenu()
            refreshSettings()
            return false
        }
        applyPreferences()
        statusLine = "设置已保存"
        invalidateMenu()
        return true
    }

    func applyMode(_ mode: InputMode) {
        guard !settingsLocked else {
            refreshSettings()
            return
        }
        updateConfig { $0.mode = mode }
    }

    func applyMicrophone(name: String, uid: String) {
        guard !settingsLocked else {
            refreshSettings()
            return
        }
        updateConfig {
            $0.inputDeviceName = name
            $0.inputDeviceUID = uid
        }
    }

    @objc func quitApp() { NSApp.terminate(nil) }
}
