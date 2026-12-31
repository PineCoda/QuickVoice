import Cocoa
import UniformTypeIdentifiers

extension AppDelegate {
    var supportsSense: Bool { SenseWorker.supported }
    var sensePresent: Bool { SenseWorker.ready }

    var modelPending: Bool {
        supportsSense && (SenseModel.shared.status == .pending || (sensePresent && SenseRuntime.shared.pending))
    }

    func verifyPendingModel() {
        guard !verifyingModel, modelPending, !modelBusy else { return }
        verifyingModel = true
        Task { [weak self] in
            await Task.detached(priority: .utility) {
                _ = try? SenseRuntime.shared.verifiedRoot()
                _ = try? SenseModel.shared.verifiedFile()
            }.value
            guard let self else { return }
            self.verifyingModel = false
            self.syncLocalEngine()
            self.guide?.update()
            self.invalidateMenu()
            self.refreshSettings()
        }
    }

    func canUseSelectedEngine() -> Bool {
        syncLocalEngine()
        guard engine == .sense && !sensePresent else { return true }
        SenseWorker.releaseModel()
        statusLine = supportsSense ? "增强包还没装好" : "当前构建无增强引擎，请改回自动"
        hud.showResult(statusLine, isError: true)
        invalidateMenu()
        return false
    }

    /// Re-resolve which local engine "仅本机" uses. Never changes anything mid-turn.
    func syncLocalEngine() {
        guard engine != .cloud, !isRecording, pending == nil else { return }
        let target = localChoice.resolve(senseInstalled: sensePresent)
        guard target != engine else { return }
        SenseWorker.releaseModel()
        engine = target
        UserDefaults.standard.set(target.rawValue, forKey: "QV26Engine")
        if localEnabled { refreshNativeStatus() }
        invalidateMenu()
    }

    /// The one choice ordinary users make: upload the recording or keep it on this Mac.
    func setRoute(local: Bool) {
        guard !settingsLocked else { return }
        turn.cancelPrevious()
        SenseWorker.releaseModel()
        engine = local ? localChoice.resolve(senseInstalled: sensePresent) : .cloud
        UserDefaults.standard.set(engine.rawValue, forKey: "QV26Engine")
        statusLine = "待命"
        refreshSettings()
        if localEnabled { refreshNativeStatus() }
        invalidateMenu()
    }

    func setLocalChoice(_ choice: LocalChoice) {
        guard !settingsLocked else { return }
        localChoice = choice
        UserDefaults.standard.set(choice.rawValue, forKey: LocalChoice.key)
        if engine != .cloud { setRoute(local: true) }
        refreshSettings()
        invalidateMenu()
    }

    @objc func restoreAutoLocal() { setLocalChoice(.auto) }

    var modelBusy: Bool { modelTask.map { !$0.isCancelled } ?? false }

    func addModelProgress(to menu: NSMenu) {
        guard modelBusy else { return }
        let cancel = NSMenuItem(title: modelProgress, action: #selector(cancelModel), keyEquivalent: "")
        cancel.target = self
        menu.addItem(cancel)
        modelProgressItem = cancel
    }

    var packSize: String {
        if SenseRuntime.shared.available { return "239 MB" }
        #if QV_SIGNED_RUNTIME
            return SenseModel.shared.available ? "9.2 MB" : "248 MB"
        #else
            return SenseModel.shared.available ? "9.4 MB" : "249 MB"
        #endif
    }

    func addModelActions(to menu: NSMenu, busy: Bool) {
        guard supportsSense else { return }
        if modelBusy {
            addModelProgress(to: menu)
            return
        }
        if modelPending {
            verifyPendingModel()
            menu.addItem(withTitle: "正在校验增强包…", action: nil, keyEquivalent: "")
            return
        }
        guard !sensePresent else { return }
        let get = NSMenuItem(
            title: "下载增强包（\(packSize)）", action: busy ? nil : #selector(downloadModel), keyEquivalent: "")
        get.toolTip = "运行库来自 GitHub，模型来自 Hugging Face。已有的有效组件会复用。"
        get.target = self
        get.isEnabled = !busy
        menu.addItem(get)
        let alternate = NSMenuItem(
            title: "下载增强包（模型用 ModelScope）", action: busy ? nil : #selector(downloadFromModelScope), keyEquivalent: "")
        alternate.toolTip = "两种下载方式都从 GitHub 获取缺少的运行库。也可离线导入完整增强包。"
        alternate.target = self
        alternate.isEnabled = !busy
        menu.addItem(alternate)
        let load = NSMenuItem(
            title: "从文件导入…", action: busy ? nil : #selector(importModel), keyEquivalent: "")
        load.toolTip = "可导入完整 .qvsense 文件夹或单独的模型。"
        load.target = self
        load.isEnabled = !busy
        menu.addItem(load)
        if let modelNotice, modelNotice != Self.modelReady {
            menu.addItem(NSMenuItem(title: modelNotice, action: nil, keyEquivalent: ""))
        }
    }

    static let modelReady = "增强包已装好"

    @objc func downloadModel() {
        startModelTask(from: nil)
    }

    @objc func downloadFromModelScope() {
        startModelTask(from: nil, mirror: .modelScope)
    }

    @objc func importModel() {
        guard supportsSense, modelTask == nil, !isRecording, pending == nil else { return }
        let panel = NSOpenPanel()
        panel.message = "选择 .qvsense 文件夹、模型文件或带模型的应用。导入不会联网。"
        panel.allowedContentTypes = [.applicationBundle, UTType(filenameExtension: "onnx") ?? .data]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = true
        panel.prompt = "导入"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] response in
            if response == .OK, let url = panel.url { self?.startModelTask(from: url) }
        }
    }

    @objc func cancelModel() {
        modelTask?.cancel()
        modelProgressItem?.title = "正在取消…"
    }

    func startModelTask(from file: URL?, mirror: SenseModel.Mirror = .huggingFace) {
        guard supportsSense, modelTask == nil, !isRecording, pending == nil, !sensePresent else { return }
        SenseWorker.releaseModel()
        modelNotice = nil
        modelProgress = file == nil ? "增强包下载中 0% · 点这里取消" : "正在导入增强包 · 点这里取消"
        invalidateMenu()
        refreshSettings()
        modelTask = Task { [weak self] in
            let notice: String
            do {
                try await SensePack.install(from: file, mirror: mirror) { [weak self] value in
                    Task { @MainActor in
                        guard let self, let task = self.modelTask, !task.isCancelled else { return }
                        self.modelProgress = value == 100 ? "正在校验增强包 · 点这里取消" : "增强包安装中 \(value)% · 点这里取消"
                        self.modelProgressItem?.title = self.modelProgress
                        self.progressLabel?.stringValue = self.modelProgress.components(separatedBy: " · ").first ?? ""
                    }
                }
                notice =
                    SenseWorker.ready && !SenseRuntime.shared.pending
                    ? Self.modelReady : "已导入模型，请下载或修复运行库"
            } catch {
                notice =
                    Task.isCancelled
                    ? "已取消模型安装"
                    : ((error as? SensePack.Failure)?.localizedDescription ?? (error as? SenseModel.Failure)?
                        .localizedDescription ?? "安装失败，请检查网络和可用空间后重试")
            }
            guard let self else { return }
            self.modelTask = nil
            self.modelProgressItem?.title = notice
            self.modelProgressItem?.isEnabled = false
            self.modelProgressItem = nil
            self.modelNotice = notice
            if !self.isRecording && self.pending == nil { self.statusLine = notice }
            self.syncLocalEngine()
            self.verifyPendingModel()
            self.guide?.update()
            self.refreshSettings()
            self.invalidateMenu()
        }
    }
}
