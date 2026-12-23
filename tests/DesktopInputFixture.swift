extension AppDelegate {
    static func checkDesktopInput() {
        for (app, id, names, key) in [
            (DesktopInput.codex, "com.openai.codex", ["Codex.app", "ChatGPT.app"], "AXEnhancedUserInterface"),
            (.browsers, "com.google.Chrome", ["Google Chrome.app"], "AXEnhancedUserInterface"),
            (.browsers, "com.microsoft.edgemac", ["Microsoft Edge.app"], "AXEnhancedUserInterface"),
            (.browsers, "org.mozilla.firefox", ["Firefox.app"], "AXEnhancedUserInterface"),
            (.editors, "com.microsoft.VSCode", ["Visual Studio Code.app"], "AXManualAccessibility"),
            (.editors, "com.todesktop.230313mzl4w4u92", ["Cursor.app", "Grok Build.app"], "AXManualAccessibility"),
            (.claude, "com.anthropic.claudefordesktop", ["Claude.app"], "AXManualAccessibility"),
        ] {
            let home = FileManager.default.currentDirectoryPath
            for name in names {
                for parent in ["/Applications/", home + "/Applications/"] {
                    let path = parent + name
                    precondition(DesktopInput.match(bundleID: id, path: path) == app)
                    precondition(DesktopInput.match(bundleID: "other", path: path) == nil)
                    precondition(DesktopInput.match(bundleID: id, path: path + ".other") == nil)
                }
                precondition(DesktopInput.match(bundleID: id, path: home + "/Downloads/" + name) == nil)
            }
            precondition(DesktopInput.match(bundleID: id, path: nil) == nil)
            precondition(DesktopInput.match(bundleID: id, path: "/Applications/Other.app") == nil)
            precondition(app.enabled)
            var writes = 0
            var active = true
            var set = false
            func flag(_ name: String) -> Bool {
                precondition(name == key)
                return set
            }
            func request(_ name: String) {
                precondition(name == key)
                writes += 1
                set = true
            }
            precondition(!app.warm(current: { false }, flag: flag, ready: { false }, request: request))
            precondition(app.warm(current: { true }, flag: flag, ready: { true }, request: request))
            precondition(
                !app.warm(
                    current: { active }, flag: flag,
                    ready: {
                        active = false
                        return false
                    }, request: request))
            var interrupted = false
            precondition(
                !app.warm(
                    cancelled: { interrupted }, current: { true },
                    flag: { _ in
                        interrupted = true
                        return false
                    }, ready: { fatalError() }, request: { _ in fatalError() }))
            interrupted = false
            precondition(
                !app.warm(
                    cancelled: { interrupted }, current: { true },
                    flag: { _ in
                        precondition(!interrupted)
                        return false
                    }, ready: { false }, request: { _ in interrupted = true }))
            precondition(interrupted)
            precondition(writes == 0)
            precondition(app.warm(current: { true }, flag: flag, ready: { false }, request: request))
            precondition(app.warm(current: { true }, flag: flag, ready: { fatalError() }, request: request))
            precondition(writes == 1)
            set = false
            precondition(!app.warm(current: { true }, flag: flag, ready: { false }, request: { _ in writes += 1 }))
            precondition(writes == 2)
        }
        precondition(DesktopInput.match(bundleID: "com.openai.codex", path: "/Applications/Claude.app") == nil)
        precondition(
            DesktopInput.match(bundleID: "com.anthropic.claudefordesktop", path: "/Applications/ChatGPT.app") == nil)
        precondition(DesktopInput.match(bundleID: "com.openai.chat", path: "/Applications/ChatGPT.app") == nil)
        Prefs.standard.set(false, forKey: "QVEnableClaudeSupport")
        precondition(!DesktopInput.claude.enabled && DesktopInput.codex.enabled)
        precondition(DesktopInput.match(bundleID: "com.apple.Safari", path: "/Applications/Safari.app") == .browsers)
        precondition(DesktopInput.match(bundleID: "com.apple.Safari", path: "/tmp/Safari.app") == nil)
        precondition(
            DesktopInput.match(bundleID: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app")
                == nil)
        let subject = AppDelegate()
        let buttons = subject.advancedRows().flatMap { $0.1 }.compactMap { $0 as? NSStackView }
            .flatMap { $0.arrangedSubviews }.compactMap { $0 as? NSButton }
        let browser = buttons.first { $0.title.contains("Chrome") }!
        let editor = buttons.first { $0.title.contains("VS Code") }!
        browser.state = .off
        subject.flipSetting(browser)
        precondition(!DesktopInput.browsers.enabled && DesktopInput.editors.enabled)
        browser.state = .on
        subject.flipSetting(browser)
        editor.state = .off
        subject.flipSetting(editor)
        precondition(DesktopInput.browsers.enabled && !DesktopInput.editors.enabled)
        editor.state = .on
        subject.flipSetting(editor)
        var ledger = PreparedApplications()
        let launch = Date(timeIntervalSince1970: 10)
        precondition(ledger.reserve(id: "browser", pid: 1, launch: launch))
        for _ in 0..<100 { precondition(!ledger.reserve(id: "browser", pid: 1, launch: launch)) }
        let start = ContinuousClock.now
        ledger.failed(id: "browser", pid: 1, launch: launch, now: start)
        precondition(!ledger.reserve(id: "browser", pid: 1, launch: launch, now: start + .seconds(2)))
        precondition(ledger.reserve(id: "browser", pid: 1, launch: launch, now: start + .seconds(3)))
        ledger.failed(id: "browser", pid: 1, launch: launch, now: start + .seconds(4))
        precondition(!ledger.reserve(id: "browser", pid: 1, launch: launch, now: start + .seconds(10)))
        precondition(ledger.reserve(id: "browser", pid: 1, launch: launch.addingTimeInterval(1)))
        precondition(ledger.reserve(id: "editor", pid: 2, launch: nil))
        precondition(!ledger.reserve(id: "editor", pid: 2, launch: nil))
        precondition(
            DesktopInput.match(bundleID: "org.mozilla.firefox", path: "/Applications/Google Chrome.app") == nil)
        print("PASS targeted browser and editor activation, separate opt-outs, 100 repeated requests and relaunch")
        let codex = buttons.first { $0.title == "Codex 输入兼容" }!
        let claude = buttons.first { $0.title == "Claude 输入兼容" }!
        precondition(claude.state == .off && codex.state == .on)
        codex.state = .off
        subject.flipSetting(codex)
        precondition(!DesktopInput.codex.enabled && !DesktopInput.claude.enabled)
        claude.state = .on
        subject.flipSetting(claude)
        precondition(!DesktopInput.codex.enabled && DesktopInput.claude.enabled)
        codex.state = .on
        subject.flipSetting(codex)
        let work = Task<Void, Never> {}
        subject.inputPreparation = work
        subject.setPaused(true, reason: .screenLock)
        precondition(work.isCancelled && subject.inputPreparation == nil)
        subject.setPaused(false, reason: .screenLock)
        precondition(subject.inputPreparation == nil)
        print(
            "PASS Codex and Claude identity, per-app flags, opt-out, foreground loss, no-op, readback, lock cancellation"
        )
    }
}
AppDelegate.checkDesktopInput()
