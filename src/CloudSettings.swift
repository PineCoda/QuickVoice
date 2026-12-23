import Cocoa

extension AppDelegate {
    @objc func openCloudSettings() {
        guard !settingsLocked else { return }
        reloadConfigIfChanged()
        cloudSettingsWindow?.close()
        cloudSettingsWindow = nil
        let w = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 356),
            styleMask: [.titled, .closable],
            backing: .buffered, defer: false
        )
        w.isReleasedWhenClosed = false
        w.title = "联网识别设置"
        w.center()
        let v = NSView(frame: w.contentView!.bounds)

        let modelLabel = NSTextField(labelWithString: "识别模型：")
        modelLabel.frame = NSRect(x: 24, y: 302, width: 108, height: 22)
        let modelPop = NSPopUpButton(frame: NSRect(x: 134, y: 298, width: 322, height: 26))
        for model in CloudModel.choices(for: config) {
            modelPop.addItem(withTitle: model.label)
            modelPop.lastItem?.representedObject = model
            if model.id == currentModelId { modelPop.select(modelPop.lastItem) }
        }

        let sfKeyLabel = NSTextField(labelWithString: "服务密钥：")
        sfKeyLabel.frame = NSRect(x: 24, y: 256, width: 108, height: 22)
        let sfKeyField = NSSecureTextField(frame: NSRect(x: 134, y: 254, width: 322, height: 24))
        sfKeyField.stringValue = config.openaiApiKey
        sfKeyField.placeholderString = "填写识别服务提供的密钥"

        let gemKeyLabel = NSTextField(labelWithString: "Google 密钥：")
        gemKeyLabel.frame = NSRect(x: 24, y: 212, width: 108, height: 22)
        let gemKeyField = NSSecureTextField(frame: NSRect(x: 134, y: 210, width: 322, height: 24))
        gemKeyField.stringValue = config.geminiApiKey
        gemKeyField.placeholderString = "填写 Google 提供的密钥"

        let baseLabel = NSTextField(labelWithString: "服务地址：")
        baseLabel.frame = NSRect(x: 24, y: 168, width: 108, height: 22)
        let baseField = NSTextField(frame: NSRect(x: 134, y: 166, width: 322, height: 24))
        baseField.stringValue = config.openaiBaseURL
        baseField.placeholderString = "https://api.siliconflow.cn/v1"

        let polishLabel = NSTextField(labelWithString: "硅基整理模型：")
        polishLabel.frame = NSRect(x: 24, y: 124, width: 110, height: 22)
        let polishField = NSTextField(string: config.polishModel)
        polishField.frame = NSRect(x: 134, y: 122, width: 322, height: 24)
        let limitLabel = NSTextField(labelWithString: "智能时限：")
        limitLabel.frame = NSRect(x: 24, y: 80, width: 108, height: 22)
        let limitField = NSTextField(string: String(config.adaptiveTimeoutMs))
        limitField.frame = NSRect(x: 134, y: 78, width: 88, height: 24)
        let units = NSTextField(labelWithString: "毫秒（300–5000）")
        units.frame = NSRect(x: 230, y: 80, width: 220, height: 22)
        let tipLabel = NSTextField(labelWithString: "保存不会切换到联网识别。")
        tipLabel.font = NSFont.systemFont(ofSize: 11)
        tipLabel.textColor = .secondaryLabelColor
        tipLabel.frame = NSRect(x: 24, y: 30, width: 330, height: 18)

        let saveBtn = NSButton(title: "保存", target: nil, action: nil)
        saveBtn.frame = NSRect(x: 366, y: 22, width: 90, height: 32)
        saveBtn.bezelStyle = .rounded
        cloudSaveButton = saveBtn

        let selection = SettingsSaver { [weak modelPop] in
            let active = (modelPop?.selectedItem?.representedObject as? CloudModel)?.usesServiceFields == true
            sfKeyField.isEnabled = active
            baseField.isEnabled = active
        }
        objc_setAssociatedObject(w, "provider", selection, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        modelPop.target = selection
        modelPop.action = #selector(SettingsSaver.run)
        selection.run()
        let actionBox = SettingsSaver { [weak self, weak w] in
            guard let self, let w, !self.settingsLocked else { return }
            guard let model = modelPop.selectedItem?.representedObject as? CloudModel else { return }
            let base = baseField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let credential = sfKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let google = gemKeyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if let error = model.validationError(base: base, credential: credential, current: self.config) {
                tipLabel.stringValue = error
                return
            }
            let polish = polishField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard AppConfig.validPolishModel(polish), let limit = Int(limitField.stringValue),
                AppConfig.adaptiveRange.contains(limit)
            else {
                tipLabel.stringValue = "请检查整理模型和智能时限（300–5000 毫秒）"
                return
            }
            let saved = self.updateConfig { next in
                next.polishModel = polish
                next.adaptiveTimeoutMs = limit
                model.apply(to: &next, base: base, credential: credential, google: google)
            }
            guard saved else {
                tipLabel.stringValue = self.statusLine
                return
            }
            w.close()
            self.cloudSettingsWindow = nil
            self.refreshSettings()
        }
        objc_setAssociatedObject(w, "saver", actionBox, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        saveBtn.target = actionBox
        saveBtn.action = #selector(SettingsSaver.run)

        for field in [
            modelLabel, modelPop, sfKeyLabel, sfKeyField, gemKeyLabel, gemKeyField, baseLabel, baseField, tipLabel,
            polishLabel, polishField, limitLabel, limitField, units, saveBtn,
        ] { v.addSubview(field) }
        w.contentView = v
        cloudSettingsWindow = w
        w.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}

@MainActor
final class SettingsSaver: NSObject {
    let cb: () -> Void
    init(_ cb: @escaping () -> Void) { self.cb = cb }
    @objc func run() { cb() }
}
