import Cocoa

/// Only inspect the presence of existing state. Never open the user's files here.
@MainActor
final class SetupGuide: NSObject, NSWindowDelegate {
    static let seenKey = "QVSetupShown"
    private static let pendingKey = "QVSetupPending"

    static func shouldOffer(in directory: URL) -> Bool {
        let prefs = UserDefaults.standard
        if prefs.object(forKey: seenKey) != nil { return false }
        if prefs.bool(forKey: pendingKey) { return true }
        let keys = [LocalChoice.key, "QV26Engine", OptionTap.preference, "QVRemoteSeen"]
        guard !keys.contains(where: { UserDefaults.standard.object(forKey: $0) != nil }) else { return false }
        return !["config.json", "vocab.txt"].contains {
            FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
        }
    }

    static func markPending() {
        UserDefaults.standard.set(true, forKey: pendingKey)
    }

    static func markShown() {
        UserDefaults.standard.set(true, forKey: seenKey)
        UserDefaults.standard.set(false, forKey: pendingKey)
    }

    private unowned let owner: AppDelegate
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 500, height: 360),
        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let microphone = NSTextField(labelWithString: "")
    private let access = NSTextField(labelWithString: "")
    private let dictation = NSTextField(labelWithString: "")
    private let hint = NSTextField(wrappingLabelWithString: "")
    private let micAction = NSButton()
    private let accessAction = NSButton()
    private let keyboard = NSButton()
    private let finish = NSButton()

    init(_ app: AppDelegate) {
        owner = app
        super.init()
        window.title = "QuickVoice Community · 设置向导"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let title = app.label("开始语音输入")
        title.font = .systemFont(ofSize: 21, weight: .semibold)
        let intro = app.label("麦克风用来录音，辅助功能用于监听快捷键和填入文字。")
        intro.textColor = .secondaryLabelColor
        let grid = NSGridView(views: [
            [app.label("1   麦克风"), microphone, micAction],
            [app.label("2   辅助功能"), access, accessAction],
            [app.label("3   简体中文听写"), dictation, keyboard],
        ])
        grid.rowSpacing = 13
        grid.columnSpacing = 16
        grid.column(at: 1).width = 110
        for i in 0..<3 { grid.row(at: i).yPlacement = .center }
        for (button, action) in [
            (micAction, #selector(allowMic)), (accessAction, #selector(allowAccess)),
            (keyboard, #selector(openKeyboard)), (finish, #selector(dismissGuide)),
        ] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
        }
        keyboard.title = "打开键盘设置…"
        accessAction.title = "设置辅助功能…"
        hint.preferredMaxLayoutWidth = 448
        hint.maximumNumberOfLines = 0
        let actions = app.hstack([
            button("重新检查", #selector(recheck)), button("打开设置…", #selector(settings)), finish,
        ])
        let stack = NSStackView(views: [title, intro, grid, hint, actions])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 18
        stack.edgeInsets = NSEdgeInsets(top: 22, left: 26, bottom: 22, right: 26)
        window.contentView = stack
        hint.widthAnchor.constraint(equalToConstant: 448).isActive = true
        update()
        window.center()
    }

    private func button(_ name: String, _ action: Selector) -> NSButton {
        NSButton(title: name, target: self, action: action)
    }

    func update() {
        let missing = owner.missingPermissions
        owner.refreshKeyboardIfNeeded(missing: missing)
        let panes = missing.map(\.pane)
        if panes != owner.lastMissing {
            owner.lastMissing = panes
            owner.invalidateMenu()
            if owner.statusItem != nil { owner.updateIcon() }
        }
        let mic = missing.first { $0.pane == "Privacy_Microphone" }
        let needsAccess = missing.contains { $0.pane == "Privacy_Accessibility" }
        microphone.stringValue = mic == nil ? "已允许" : "需要授权"
        micAction.title = mic?.title ?? "已允许"
        micAction.isEnabled = mic != nil
        micAction.isTransparent = mic == nil
        access.stringValue = needsAccess ? "需要授权" : owner.keyboardRefreshFailed ? "请重启应用" : "已允许"
        accessAction.isEnabled = needsAccess
        accessAction.isTransparent = !needsAccess
        dictation.stringValue = owner.localInstalled.map { $0 ? "已安装" : "未检测到" } ?? "检查中…"
        let checking = owner.engine == .sense && (owner.verifyingModel || owner.modelPending)
        let enhanced = owner.engine == .sense && !checking && owner.sensePresent
        if checking { dictation.stringValue = "校验增强包中…" }
        keyboard.isEnabled = owner.localInstalled == false && !enhanced && !checking
        keyboard.isTransparent = !keyboard.isEnabled
        if enhanced { dictation.stringValue = "已用增强包" }
        let ready = mic == nil && !needsAccess && !owner.keyboardRefreshFailed
        let instructions: String
        if owner.engine == .cloud {
            instructions = "当前选用联网识别，录音会发给配置的服务商。可从菜单切换到「仅本机」。"
        } else if checking {
            instructions = "正在校验增强包，无需录音。"
        } else if enhanced {
            instructions = "已选用本机增强包，无需另装苹果听写资源。"
        } else if owner.engine == .sense {
            instructions = "请在设置中安装或修复增强包，或将「本机识别用」改为自动。"
        } else if owner.localInstalled == false {
            instructions = "请在系统设置 → 键盘 → 听写中添加简体中文，准备好后点「重新检查」。"
        } else if owner.localInstalled == true {
            instructions = "本机听写已就绪，不用填写密钥。"
        } else {
            instructions = "正在检查本机听写资源，无需录音。"
        }
        let canTry = ready && (enhanced || (owner.engine == .apple && owner.localInstalled == true))
        let next: String
        if let mic {
            next = "点「\(mic.title)」，允许 QuickVoice Community 使用麦克风。"
        } else if needsAccess {
            next = "点「设置辅助功能」，在系统设置中打开 QuickVoice Community 的开关。"
        } else if owner.keyboardRefreshFailed {
            next = "请退出 QuickVoice Community，再从「应用程序」打开。"
        } else if canTry {
            next =
                "点「完成」，在空白文档点出光标。"
                + (owner.optionToggleEnabled ? "轻按右 Option 开始，再按一次结束。" : owner.holdHint + "。")
        } else {
            next = "可从菜单栏 → 设置 → 高级重新打开向导。"
        }
        hint.stringValue =
            (mic == nil && !needsAccess && !canTry) ? instructions + "\n" + next : next + "\n" + instructions
        window.defaultButtonCell = canTry ? finish.cell as? NSButtonCell : nil
        finish.title = canTry ? "完成" : "关闭向导"
        if let content = window.contentView { window.setContentSize(content.fittingSize) }
    }

    func windowDidBecomeKey(_ notification: Notification) {
        update()
        if owner.localInstalled == false && !owner.settingsLocked { owner.refreshNativeStatus() }
    }
    func windowWillClose(_ notification: Notification) { owner.guide = nil }

    @objc private func allowMic() { owner.handlePermission("Privacy_Microphone") }
    @objc private func allowAccess() { owner.handlePermission("Privacy_Accessibility") }
    @objc private func openKeyboard() {
        guard !owner.settingsLocked,
            let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")
        else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func recheck() {
        guard !owner.settingsLocked else { return }
        owner.localInstalled = nil
        update()
        owner.refreshNativeStatus()
    }
    @objc private func settings() {
        guard !owner.settingsLocked else { return }
        let app = owner
        window.close()
        app.openSettings()
    }
    @objc private func dismissGuide() { window.close() }
}

extension AppDelegate {
    @objc func openSetupGuide() {
        guard !settingsLocked, inputAllowed, !secureInput else {
            // Retry only a blocked first launch. A longer lock is covered on the next launch.
            if offerSetup, setupRetry == nil {
                setupRetry = Task { [weak self] in
                    for _ in 0..<30 {
                        do { try await Task.sleep(for: .seconds(1)) } catch { return }
                        guard let self, self.offerSetup else { return }
                        self.openSetupGuide()
                    }
                    self?.setupRetry = nil
                }
            }
            return
        }
        let panel = guide ?? SetupGuide(self)
        guide = panel
        panel.window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        SetupGuide.markShown()
        offerSetup = false
        setupRetry?.cancel()
        setupRetry = nil
    }
}
