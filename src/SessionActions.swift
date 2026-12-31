import Cocoa

extension AppDelegate {
    func events(for seq: Int, elapsed: Elapsed, custom: ExtensionService?) -> RecognitionEvents {
        RecognitionEvents(
            onPolish: { [weak self] outcome in
                guard let self, self.sessionSeq == seq, self.inputAllowed, !self.secureInput else { return }
                self.diagnostics.polish[outcome, default: 0] += 1
            },
            allowRequest: { [weak self] in
                guard let self, self.inputAllowed, !self.secureInput else { return false }
                return self.recent.startRequest(seq)
            },
            onOriginal: { [weak self] text, willPolish, recognizedAt in
                self?.received(text, for: seq, elapsed: elapsed, polishing: willPolish, recognizedAt: recognizedAt)
                    ?? false
            },
            toolHints: toolHints, custom: custom)
    }

    func received(
        _ original: String, for seq: Int, elapsed: Elapsed, polishing: Bool,
        recognizedAt: UInt64 = DispatchTime.now().uptimeNanoseconds
    ) -> Bool {
        guard inputAllowed else {
            if seq == sessionSeq { privacyReset() }
            return false
        }
        let active = recent.capture(original, for: seq)
        if !active {
            if seq != sessionSeq { invalidateMenu() }
            return false
        }
        turn.phases?.original = elapsed.ms(at: recognizedAt)
        turn.phases?.chat = polishing
        turn.originalUnits = original.utf16.count
        if polishing {
            statusLine = "原文已暂存，正在整理…"
            hud.showTranscribing("原文已留，整理中")
            updateIcon()
            invalidateMenu()
        }
        return true
    }

    func resetRecent() {
        turn.delivery?.cancel()
        turn.delivery = nil
        turn.cancelPrevious()
        recent.clear()
        turn.phases = nil
        turn.originalUnits = nil
        learning.stop()
    }

    /// Plain-language label for a recovery option. Menu actions still carry only IDs.
    func recoveryTitle(_ option: RecentTranscripts.Option, among options: [RecentTranscripts.Option]) -> String {
        let current = option.id == sessionSeq
        switch option.kind {
        case .unsent:
            return current ? "复制这句话" : "复制上一句没填进去的话"
        case .original:
            if !current { return "复制上一句原话" }
            let hasUnsent = options.contains { $0.id == option.id && $0.kind == .unsent }
            return hasUnsent ? "复制整理前的原话" : "复制刚才说的原话"
        }
    }

    /// Recovery actions carry only session IDs and the requested variant.
    func addRecoveryItems(to menu: NSMenu) {
        let available = recent.options
        for option in available {
            let title = recoveryTitle(option, among: available)
            let button = NSMenuItem(title: title, action: #selector(copyRecent(_:)), keyEquivalent: "")
            if option.kind == .unsent && option.id == sessionSeq {
                button.attributedTitle = NSAttributedString(
                    string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)])
            }
            button.target = self
            button.representedObject = option
            menu.addItem(button)
            if option.kind == .unsent && option.id == sessionSeq {
                addNote("回到输入框，按 ⌘V 粘贴", to: menu)
            }
        }
    }

    func addCancelProcessing(to menu: NSMenu) {
        guard pending != nil && !isRecording else { return }
        let stop = NSMenuItem(title: "取消", action: #selector(cancelProcessing(_:)), keyEquivalent: "")
        stop.target = self
        stop.representedObject = sessionSeq
        menu.addItem(stop)
    }

    @objc func copyRecent(_ sender: NSMenuItem) {
        guard let option = sender.representedObject as? RecentTranscripts.Option else { return }
        let ok = recent.copy(option.id, kind: option.kind, using: PasteHelper.copy)
        if ok && option.id == sessionSeq {
            cancelPending()
            learning.stop()
            if !isRecording { hud.showResult("已复制") }
        }
        if !isRecording && pending == nil { statusLine = ok ? "已复制文字" : "文字已过期或复制失败" }
        updateIcon()
        invalidateMenu()
    }

    @objc func forgetRecent(_ sender: NSMenuItem) {
        guard sender.representedObject as? Int == sessionSeq, !isRecording, pending == nil else { return }
        // A deliberate clear also revokes outstanding work that could refill the slots.
        SenseWorker.releaseModel()
        resetRecent()
        statusLine = "已清除暂存文字"
        hud.hide()
        updateIcon()
        invalidateMenu()
    }

    @objc func cancelProcessing(_ sender: NSMenuItem) {
        guard !isRecording, pending != nil, sender.representedObject as? Int == sessionSeq else { return }
        cancelPending()
        SenseWorker.releaseModel()
        _ = recent.finish(sessionSeq)
        learning.stop()
        statusLine = "已取消处理"
        hud.showResult("已取消")
        updateIcon()
        invalidateMenu()
    }

    @objc func toggleToolHints() {
        guard !isRecording, pending == nil else { return }
        toolHints.toggle()
        UserDefaults.standard.set(toolHints, forKey: "QVPublicToolHints")
        invalidateMenu()
    }

    @objc func toggleClipboard() {
        guard !isRecording, pending == nil else { return }
        config.restoreClipboard.toggle()
        UserDefaults.standard.set(config.restoreClipboard, forKey: "QVRestoreClipboard")
        UserDefaults.standard.set(true, forKey: "QVHasClipboardOverride")
        invalidateMenu()
    }
}
