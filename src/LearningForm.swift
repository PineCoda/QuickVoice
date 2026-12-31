import Cocoa

/// A deliberate, local correction. Never import a selection or read the clipboard.
@MainActor
final class LearningForm: NSObject, NSTextFieldDelegate {
    let panel = NSPanel(
        contentRect: NSRect(x: 0, y: 0, width: 446, height: 250), styleMask: [.titled],
        backing: .buffered, defer: false)
    let source = NSTextField()
    let target = NSTextField()
    let feedback = NSTextField(wrappingLabelWithString: "")
    private weak var owner: AppDelegate?

    init(owner: AppDelegate) {
        self.owner = owner
        super.init()
        panel.title = "手动学习"
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.isExcludedFromWindowsMenu = true
        let title = owner.label("确认后立即记住这一对词")
        title.font = .boldSystemFont(ofSize: 15)
        let fields = NSGridView(views: [[owner.label("识别成"), source], [owner.label("应改为"), target]])
        fields.column(at: 0).xPlacement = .trailing
        fields.columnSpacing = 12
        fields.rowSpacing = 10
        for field in [source, target] {
            field.placeholderString = "输入短词"
            field.usesSingleLineMode = true
            field.delegate = self
            field.widthAnchor.constraint(equalToConstant: 324).isActive = true
        }
        source.setAccessibilityLabel("识别成")
        target.setAccessibilityLabel("应改为")
        source.nextKeyView = target
        let submit = NSButton(title: "确认学习", target: self, action: #selector(save))
        let close = NSButton(title: "取消", target: self, action: #selector(cancel))
        submit.keyEquivalent = "\r"
        close.keyEquivalent = "\u{1b}"
        let actions = owner.hstack([close, submit])
        let stack = NSStackView(views: [title, fields, feedback])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        feedback.stringValue = "只保存在本机。易混词按语境替换，可在「已经学会」中删除。"
        feedback.textColor = .secondaryLabelColor
        feedback.preferredMaxLayoutWidth = 398
        feedback.font = .systemFont(ofSize: 12)
        let content = panel.contentView!
        for view in [stack, actions] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 22),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -20),
            actions.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            actions.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
        ])
        panel.initialFirstResponder = source
        if let parent = owner.settingsWindow {
            NotificationCenter.default.addObserver(
                self, selector: #selector(parentWillClose(_:)), name: NSWindow.willCloseNotification, object: parent)
        }
    }

    @objc private func parentWillClose(_ note: Notification) {
        cancel()
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField,
            let editor = field.currentEditor() as? NSTextView
        else { return }
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextCompletionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
    }

    @objc func save() {
        guard let owner, owner.learningForm === self else { return }
        guard owner.inputAllowed, !owner.secureInput else {
            cancel()
            return
        }
        guard !owner.settingsLocked else {
            feedback.stringValue = "请等语音输入完成再确认。"
            return
        }
        let wrong = source.stringValue
        let right = target.stringValue
        if let issue = VocabStore.confirm(source: wrong, target: right) {
            feedback.stringValue = issue.rawValue
            feedback.textColor = .labelColor
            return
        }
        owner.learnEvent =
            TermEdit(source: wrong, target: right).context == nil
            ? "已学会 1 条纠错" : "已学会 1 条纠错，按语境替换。"
        cancel()
        owner.invalidateMenu()
        owner.refreshSettings()
    }

    @objc func cancel() {
        guard let owner, owner.learningForm === self else { return }
        NotificationCenter.default.removeObserver(self)
        owner.learningForm = nil
        _ = panel.makeFirstResponder(nil)
        source.stringValue = ""
        target.stringValue = ""
        panel.undoManager?.removeAllActions()
        panel.sheetParent?.endSheet(panel)
        panel.orderOut(nil)
    }
}

extension AppDelegate {
    @objc func openManualLearning() {
        guard !settingsLocked, inputAllowed, !secureInput, learningForm == nil,
            let parent = settingsWindow, parent.isVisible, parent.attachedSheet == nil
        else { return }
        learning.stopObserving()
        let form = LearningForm(owner: self)
        learningForm = form
        parent.beginSheet(form.panel) { [weak form] _ in form?.cancel() }
    }

    func bindLearning() {
        learning.barrier = { [weak self] in
            guard let self, self.inputAllowed, !self.secureInput else { return .privacy }
            return self.turn.targetEpoch == self.inputEpoch ? nil : .focus
        }
        learning.onIssue = { [weak self] issue in
            guard let self, self.inputAllowed else { return }
            self.learnEvent = issue.rawValue
            if [.unsuitable, .conflict, .full, .unreadable, .dictionary].contains(issue),
                !self.settingsLocked, !self.secureInput
            {
                self.hud.showResult("未计入，请看我的词库", isError: true)
            }
            self.invalidateMenu()
            self.refreshSettings()
        }
        learning.onChange = { [weak self] event in
            guard let self else { return }
            let message: String
            switch event {
            case .counted, .promoted:
                message = self.learning.progress.hud
                self.learnEvent = self.learning.progress.message
            case .failed:
                message = "未保存，请查看我的词库"
                self.learnEvent = LearningIssue.storage.rawValue
            case .ignored: return
            }
            if self.inputAllowed && !self.secureInput && !self.settingsLocked {
                self.hud.showResult(message, isError: event == .failed)
            }
            self.invalidateMenu()
            self.refreshSettings()
        }
    }
}
