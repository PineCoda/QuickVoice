@MainActor
func checkSetupGuide() throws {
    let prefs = Prefs.standard
    let dir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("guide")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    precondition(SetupGuide.shouldOffer(in: dir))
    for name in ["config.json", "vocab.txt"] {
        let file = dir.appendingPathComponent(name)
        try Data().write(to: file)
        precondition(!SetupGuide.shouldOffer(in: dir))
        try FileManager.default.removeItem(at: file)
    }
    for key in ["QV26Engine", LocalChoice.key] {
        prefs.set("apple", forKey: key)
        precondition(!SetupGuide.shouldOffer(in: dir))
        prefs.resetSetupFixture()
    }
    prefs.set(false, forKey: OptionTap.preference)
    precondition(!SetupGuide.shouldOffer(in: dir))
    prefs.resetSetupFixture()
    SetupGuide.markPending()
    let app = AppDelegate()
    app.offerSetup = true
    app.sensePresent = false
    PermissionFixture.mic = .notDetermined
    PermissionFixture.trusted = false
    app.secureInput = true
    app.openSetupGuide()
    precondition(app.guide == nil && app.setupRetry != nil)
    precondition(prefs.object(forKey: LocalChoice.key) != nil && SetupGuide.shouldOffer(in: dir))
    app.secureInput = false
    app.openSetupGuide()
    precondition(!app.offerSetup && app.setupRetry == nil && !SetupGuide.shouldOffer(in: dir))
    let guide = app.guide!
    app.openSetupGuide()
    precondition(app.guide === guide && prefs.bool(forKey: SetupGuide.seenKey))
    let view = guide.window.contentView!
    func fields(_ v: NSView) -> [String] {
        if let field = v as? NSTextField { return [field.stringValue] }
        if let button = v as? NSButton { return [button.title] }
        return v.subviews.flatMap(fields)
    }
    func expect(_ word: String) {
        guide.update()
        view.layoutSubtreeIfNeeded()
        precondition(fields(view).contains { $0.contains(word) }, word)
        precondition(view.frame.width >= 448 && view.frame.height > 180)
    }
    func preview(_ name: String) throws {
        guard CommandLine.arguments.contains("--setup-preview") else { return }
        view.layoutSubtreeIfNeeded()
        guide.window.appearance = NSAppearance(named: .aqua)
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.white.cgColor
        view.layoutSubtreeIfNeeded()
        let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
        view.cacheDisplay(in: view.bounds, to: image)
        try image.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: name + ".png"))
    }
    expect("检查中")
    try preview("start")
    expect("允许麦克风录音")
    PermissionFixture.mic = .denied
    expect("打开麦克风权限")
    PermissionFixture.mic = .authorized
    PermissionFixture.trusted = true
    app.localInstalled = false
    expect("添加简体中文")
    precondition(app.lastMissing.isEmpty && !app.needsKeyboardRefresh)
    try preview("missing")
    app.localInstalled = true
    expect("按住 右 Option 说话，松开结束")
    try preview("ready")
    app.optionToggleEnabled = true
    expect("再按一次结束")
    app.localInstalled = false
    app.engine = .sense
    app.sensePresent = true
    app.modelPending = true
    expect("校验增强包中")
    precondition(!fields(view).contains("已用增强包"))
    app.modelPending = false
    app.verifyingModel = true
    expect("校验增强包中")
    app.verifyingModel = false
    app.sensePresent = false
    expect("修复增强包")
    app.sensePresent = true
    expect("无需另装")
    print("PASS pending guide survives migration, legacy suppression, checking and damaged pack not ready")
    app.engine = .cloud
    expect("联网识别")
    precondition(PermissionFixture.asks == 0 && PasteHelper.calls == 0 && !app.isRecording)
    guide.window.close()
    precondition(app.guide == nil)
    prefs.resetSetupFixture()
    SetupGuide.markPending()
    prefs.set(true, forKey: SetupGuide.seenKey)
    precondition(!SetupGuide.shouldOffer(in: dir))
    prefs.resetSetupFixture()
    print("PASS fresh setup, legacy files and preferences, permissions, resources, shortcuts, no automatic prompts")
}
