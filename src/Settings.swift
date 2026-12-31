import Cocoa

// MARK: - Main settings window: 常用 · 我的词库 · 高级

extension AppDelegate {
    enum Toggle: Int {
        case clipboard = 1
        case toolHints, preview, remoteService, keyboardService, learning, claude, codex, browsers, editors
    }

    @objc func openSettings() {
        guard !settingsLocked else { return }
        reloadConfigIfChanged()
        if let tabs = settingsWindow?.contentView as? NSTabView, let item = tabs.selectedTabViewItem {
            settingsTab = tabs.indexOfTabViewItem(item)
        }
        let w =
            settingsWindow
            ?? NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 620, height: 530),
                styleMask: [.titled, .closable],
                backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "QuickVoice Community 设置"
        if settingsWindow == nil { w.center() }
        settingsWindow = w
        populateSettings(w)
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func populateSettings(_ w: NSWindow) {
        let tabs = NSTabView(frame: w.contentView!.bounds)
        settingsControls.removeAll()
        for (title, rows) in [
            ("常用", commonRows()), ("我的词库", vocabularyRows()), ("高级", advancedRows()),
        ] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = settingsPage(rows)
            tabs.addTabViewItem(item)
        }
        tabs.selectTabViewItem(at: min(max(settingsTab, 0), 2))
        w.contentView = tabs
        syncSettingsAvailability()
    }

    /// Rebuild the open window so every control shows the real state after a change.
    /// Deferred one turn so the control that triggered the change is never torn down mid-action.
    func refreshSettings() {
        guard !settingsRefreshScheduled, settingsWindow?.isVisible == true else { return }
        settingsRefreshScheduled = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.settingsRefreshScheduled = false
            guard let w = self.settingsWindow, w.isVisible else { return }
            if let tabs = w.contentView as? NSTabView, let item = tabs.selectedTabViewItem {
                self.settingsTab = tabs.indexOfTabViewItem(item)
            }
            self.populateSettings(w)
        }
    }

    func syncSettingsAvailability() {
        guard !settingsControls.isEmpty || cloudSaveButton != nil else { return }
        let enabled = !settingsLocked
        cloudSaveButton?.isEnabled = enabled
        for control in settingsControls { control.isEnabled = enabled }
    }

    private func modelProgressLabel() -> NSTextField {
        let field = label(modelProgress.components(separatedBy: " · ").first ?? "")
        progressLabel = field
        return field
    }

    private func vocabularyButton() -> NSButton {
        let button = settingsButton("打开我的词库…", #selector(openVocabFile))
        button.keyEquivalent = "d"
        button.keyEquivalentModifierMask = .command
        return button
    }

    // MARK: Pages

    private func commonRows() -> [(String, [NSView])] {
        var rows: [(String, [NSView])] = []
        let bind = settingsButton("选择按键…", #selector(startBinding))
        bind.isEnabled = !optionToggleEnabled
        rows.append(
            (
                "怎么开始说话",
                [
                    radio("按一下右 Option 开始，再按一下结束", on: optionToggleEnabled, tag: 1, #selector(pickTapMode(_:))),
                    radio(holdHint, on: !optionToggleEnabled, tag: 0, #selector(pickTapMode(_:))),
                    bind,
                    note(optionToggleEnabled ? "满 5 分钟自动转写，中断需确认。Esc 取消。" : "松开按键后，会立即转成文字。"),
                ]
            ))
        rows.append(
            (
                "识别方式",
                [
                    radio("联网识别　录音会上传", on: engine == .cloud, tag: 0, #selector(pickRoute(_:))),
                    radio("仅本机　不上传", on: engine != .cloud, tag: 1, #selector(pickRoute(_:))),
                    note("和菜单栏菜单里是同一个开关。"),
                ]
            ))
        if !supportsSense {
            rows.append(("本机引擎", [label("苹果自带"), note("如需 SenseVoice，请构建含增强引擎的版本。")]))
        } else if modelPending && !modelBusy {
            verifyPendingModel()
            rows.append(("本机引擎", [label("正在校验增强包…")]))
        } else if sensePresent {
            rows.append(("让本机更准", [label(localChoice == .apple ? "增强包已装好。当前指定使用苹果自带。" : "增强包已装好，选择「仅本机」即可使用。")]))
        } else if modelBusy {
            rows.append(
                (
                    "下载增强包",
                    [
                        modelProgressLabel(),
                        settingsButton("取消安装", #selector(cancelModel)),
                    ]
                ))
        } else {
            rows.append(
                (
                    "下载增强包",
                    [
                        hstack([
                            settingsButton("Hugging Face", #selector(downloadModel)),
                            settingsButton("ModelScope", #selector(downloadFromModelScope)),
                            settingsButton("从文件导入…", #selector(importModel)),
                        ]),
                        note("约 \(packSize)。缺少的运行库由 GitHub 提供，模型来源任选。"),
                        note(modelNotice ?? (localChoice == .sense ? "已指定只用增强包，请先安装或改为自动。" : "也可离线导入 .qvsense 文件夹。")),
                    ]
                ))
        }
        let modes = NSPopUpButton()
        for mode in InputMode.allCases {
            modes.addItem(withTitle: "\(mode.label) · \(mode.detail)")
            modes.lastItem?.representedObject = mode.rawValue
            if mode == config.mode { modes.select(modes.lastItem) }
        }
        modes.target = self
        modes.action = #selector(pickMode(_:))
        rows.append(("文字整理", [modes, note("除原文外，本机会整理口吃、重复和明确改口。联网润色可能额外发送文本。")]))

        let mics = NSPopUpButton()
        mics.addItem(withTitle: "跟随系统")
        mics.lastItem?.representedObject = ["", ""]
        let devices = Microphones.inputDevices()
        let selected = Microphones.resolve(name: config.inputDeviceName, uid: config.inputDeviceUID, devices: devices)
        let counts = Dictionary(devices.map { ($0.name, 1) }, uniquingKeysWith: +)
        for (index, dev) in devices.enumerated() {
            let duplicate = (counts[dev.name] ?? 0) > 1
            mics.addItem(withTitle: duplicate ? "\(dev.name)（设备 \(index + 1)）" : dev.name)
            mics.lastItem?.representedObject = [dev.name, dev.uid]
            if selected == dev.uid { mics.select(mics.lastItem) }
        }
        let custom = !(config.inputDeviceName.isEmpty && config.inputDeviceUID.isEmpty)
        if custom && selected == nil {
            mics.addItem(withTitle: "之前选的设备现在找不到")
            mics.lastItem?.isEnabled = false
            mics.select(mics.lastItem)
        }
        mics.target = self
        mics.action = #selector(pickMic(_:))
        rows.append(("麦克风", [mics]))

        if let miRemote {
            rows.append(
                (
                    "小米遥控器",
                    [
                        hstack([
                            label(miRemote.isConnected ? "已连接" : "未连接"),
                            settingsButton("重新连接", #selector(reconnectMiRemote)),
                        ])
                    ]
                ))
        } else {
            rows.append(("小米遥控器", [settingsButton("开启遥控器（需要蓝牙权限）…", #selector(enableRemote))]))
        }
        return rows
    }

    private func vocabularyRows() -> [(String, [NSView])] {
        var rows: [(String, [NSView])] = []
        rows.append(
            (
                "常用词",
                [
                    hstack([vocabularyButton(), settingsButton("手动学习…", #selector(openManualLearning))]),
                    note("易错词 => 正确词，对所有识别方式有效。"),
                    note("只写一个词，仅苹果自带识别参考，取前 24 个。"),
                    note("词库仅在本机使用，不附加到联网请求。"),
                ]
            ))
        rows.append(
            (
                "自动学习",
                [
                    check("记住我常改的字", on: learning.enabled, .learning),
                    note("出字后 24 秒内在原框订正，稍等 2 秒。同一改法累计 3 处就学会。"),
                    note("同处只计一次。仅本机学习，单字同音不学，易混词按语境替换。"),
                ]
            ))
        if learning.enabled {
            let progress = PersonalLexicon.shared.progress.message
            rows.append(("学习进度", [label(progress.isEmpty ? "暂无待学词" : progress)]))
        }
        let terms = PersonalLexicon.shared.active
        if terms.isEmpty {
            rows.append(("已经学会", [label("还没有")]))
        } else {
            let list = NSPopUpButton()
            list.addItem(withTitle: "共 \(terms.count) 条 · 选一条删除…")
            for pair in terms.reversed() {
                let hint = pair.context == nil ? "" : "（按语境）"
                list.addItem(withTitle: "\(pair.source) → \(pair.target)\(hint)")
                list.lastItem?.representedObject = [pair.source, pair.target]
            }
            list.target = self
            list.action = #selector(pickLearnedToRemove(_:))
            rows.append(("已经学会", [list, note("关掉自动学习后，已学会的仍然有效。")]))
        }
        if let learnEvent { rows.append(("最近一次", [note(learnEvent)])) }
        return rows
    }

    private func advancedRows() -> [(String, [NSView])] {
        var rows: [(String, [NSView])] = []
        let local = NSPopUpButton()
        for choice in LocalChoice.allCases where supportsSense || choice != .sense {
            local.addItem(withTitle: choice.title)
            local.lastItem?.representedObject = choice.rawValue
            if choice == localChoice { local.select(local.lastItem) }
        }
        if !supportsSense && localChoice == .sense {
            local.addItem(withTitle: "增强引擎不可用，请改回自动")
            local.lastItem?.isEnabled = false
            local.select(local.lastItem)
        }
        local.target = self
        local.action = #selector(pickLocalChoice(_:))
        rows.append(("本机识别用", [local, note(supportsSense ? "自动：装了增强包就用增强包，没有就用苹果自带的。" : "此构建的自动模式使用苹果自带听写。")]))

        let shortModel =
            currentModelId.contains("SenseVoice") ? "联网语音识别" : String(currentModelId.split(separator: "/").last ?? "")
        rows.append(
            (
                "联网服务",
                [
                    hstack([label("识别模型：\(shortModel)"), settingsButton("设置联网服务…", #selector(openCloudSettings))])
                ]
            ))

        var input: [NSView] = [
            hstack([
                check("Codex 输入兼容", on: DesktopInput.codex.enabled, .codex),
                check("Claude 输入兼容", on: DesktopInput.claude.enabled, .claude),
            ]),
            hstack([
                check("Safari、Chrome、Edge、Firefox", on: DesktopInput.browsers.enabled, .browsers),
                check("VS Code、Cursor、Grok Build", on: DesktopInput.editors.enabled, .editors),
            ]),
            check("填好文字后恢复原来的剪贴板", on: config.restoreClipboard, .clipboard),
            check("联网识别时附加内置的公开工具名", on: toolHints, .toolHints),
            check("录音时在浮窗显示文字（仅苹果自带的本机识别）", on: showWords, .preview),
        ]
        if let remote = extensions.services[.remote] {
            input.append(check("遥控器联网使用 · \(remote.name)", on: extensions.enabled.contains(.remote), .remoteService))
        }
        if let keyboard = extensions.services[.keyboard] {
            input.append(
                check("键盘联网使用 · \(keyboard.name)", on: extensions.enabled.contains(.keyboard), .keyboardService))
        }
        rows.append(("输入", input))

        let test = settingsButton("测试右 Option 按键…", #selector(testOptionKey))
        test.isEnabled = optionToggleEnabled
        rows.append(
            (
                "排查问题",
                [
                    hstack([
                        test, settingsButton("检查权限…", #selector(requestPermissions)),
                        settingsButton("设置向导…", #selector(openSetupGuide)),
                    ]),
                    note("速度（最近 30 句）· 本机 \(nativeTimes.summary) · 联网 \(cloudTimes.summary)"),
                    hstack([
                        settingsButton("诊断统计…", #selector(showDiagnostics)),
                        settingsButton("清空速度和诊断记录", #selector(clearTimesFromSettings)),
                    ]),
                ]
            ))
        rows.append(
            (
                "版本",
                [
                    hstack([label(ProductInfo.displayVersion), settingsButton("详情…", #selector(showVersion))]),
                    note(ProductInfo.location),
                ]
            ))
        return rows
    }

    // MARK: Settings actions

    @objc private func pickTapMode(_ sender: NSButton) {
        let wantTap = sender.tag == 1
        if optionToggleEnabled != wantTap { toggleOptionMode() }
        refreshSettings()
    }

    @objc private func pickRoute(_ sender: NSButton) {
        setRoute(local: sender.tag == 1)
        refreshSettings()
    }

    @objc private func pickMode(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let mode = InputMode(rawValue: raw) else {
            return
        }
        applyMode(mode)
    }

    @objc private func pickMic(_ sender: NSPopUpButton) {
        guard let pair = sender.selectedItem?.representedObject as? [String], pair.count == 2 else { return }
        applyMicrophone(name: pair[0], uid: pair[1])
    }

    @objc private func pickLocalChoice(_ sender: NSPopUpButton) {
        guard let raw = sender.selectedItem?.representedObject as? String, let choice = LocalChoice(rawValue: raw)
        else { return }
        setLocalChoice(choice)
        refreshSettings()
    }

    @objc private func pickLearnedToRemove(_ sender: NSPopUpButton) {
        guard let item = sender.selectedItem, item.representedObject is [String] else { return }
        let box = NSAlert()
        box.messageText = "删除「\(item.title)」？"
        box.informativeText = "删除后不再自动替换。重新订正 3 处可以再学会。"
        box.addButton(withTitle: "删除")
        box.addButton(withTitle: "取消")
        if box.runModal() == .alertFirstButtonReturn { removeLearned(item) }
        refreshSettings()
    }

    @objc func flipSetting(_ sender: NSButton) {
        guard !settingsLocked else { return }
        switch Toggle(rawValue: sender.tag) {
        case .clipboard: toggleClipboard()
        case .toolHints: toggleToolHints()
        case .preview: togglePreview()
        case .remoteService: extensions.toggle(.remote)
        case .keyboardService: extensions.toggle(.keyboard)
        case .learning: toggleLearning()
        case .codex: setDesktopInput(.codex, enabled: sender.state == .on)
        case .browsers: setDesktopInput(.browsers, enabled: sender.state == .on)
        case .editors: setDesktopInput(.editors, enabled: sender.state == .on)
        case .claude: setDesktopInput(.claude, enabled: sender.state == .on)
        case nil: return
        }
        refreshSettings()
    }

    @objc private func enableRemote() {
        guard !settingsLocked else { return }
        if miRemote == nil { setupMiRemote() }
        refreshSettings()
    }

    @objc private func testOptionKey() {
        settingsWindow?.close()
        toggleOptionCheck()
    }

    @objc private func showDiagnostics() {
        guard let window = settingsWindow, window.attachedSheet == nil, pauses.isEmpty else { return }
        let box = NSAlert()
        box.messageText = "本次运行的诊断统计"
        let interface = remoteF5.snapshot != nil ? "已按设备区分" : "未确认，保留按键保护"
        box.informativeText = diagnostics.summary + "\n遥控器按键接口：" + interface
        box.addButton(withTitle: "好")
        diagnosticsSheet = box.window
        box.beginSheetModal(for: window, completionHandler: nil)
    }

    @objc private func clearTimesFromSettings() {
        clearTimes()
        refreshSettings()
    }
}
