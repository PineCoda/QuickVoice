import Cocoa

extension AppDelegate {
    func exerciseLearningPanel() throws {
        let parent = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 620, height: 530),
            styleMask: [.titled], backing: .buffered, defer: false)
        settingsWindow = parent
        bindLearning()
        learning.enabled = false
        let store = PersonalLexicon.shared
        precondition(store.active.isEmpty)
        func buttons(_ view: NSView) -> [NSButton] {
            ([view as? NSButton].compactMap { $0 }) + view.subviews.flatMap { buttons($0) }
        }
        func press(_ name: String, in view: NSView) {
            guard let button = buttons(view).first(where: { $0.title == name }) else {
                preconditionFailure("Missing learning button")
            }
            precondition(button.isEnabled)
            button.performClick(nil)
        }
        func begin() -> LearningForm {
            press("手动学习…", in: settingsPage(vocabularyRows()))
            let form = learningForm!
            precondition(form.source.stringValue.isEmpty && form.target.stringValue.isEmpty)
            precondition(learningForm === form && form.panel.initialFirstResponder === form.source)
            form.panel.contentView?.layoutSubtreeIfNeeded()
            let content = form.panel.contentView!
            for field in [form.source, form.target, form.feedback] {
                let rect = field.convert(field.bounds, to: content)
                precondition(rect.width >= 300 && rect.height >= 13 && content.bounds.contains(rect))
            }
            form.source.stringValue = "叶家军"
            form.target.stringValue = "岳家军"
            return form
        }
        let abandoned = begin()
        press("取消", in: abandoned.panel.contentView!)
        precondition(
            learningForm == nil && abandoned.source.stringValue.isEmpty && abandoned.target.stringValue.isEmpty)
        abandoned.save()
        precondition(store.active.isEmpty)
        let first = begin()
        checkingOption = true
        press("确认学习", in: first.panel.contentView!)
        precondition(learningForm === first && store.active.isEmpty && first.feedback.stringValue.contains("请等"))
        checkingOption = false
        first.target.stringValue = "测试密码"
        first.save()
        precondition(first.feedback.stringValue == LearningIssue.privacy.rawValue && store.active.isEmpty)
        first.target.stringValue = "岳家军"
        press("确认学习", in: first.panel.contentView!)
        precondition(!learning.enabled && learningForm == nil && store.active.count == 1 && store.reload())
        precondition(learnEvent?.contains("按语境") == true && first.source.stringValue.isEmpty)
        let second = begin()
        second.save()
        precondition(second.feedback.stringValue == LearningIssue.duplicate.rawValue && store.active.count == 1)
        second.source.stringValue = "益菌"
        second.target.stringValue = "义军"
        second.save()
        precondition(store.active.count == 2 && store.reload() && learningForm == nil)
        let words = VocabStore.load()
        precondition(words.applyDirectReplacements("北宋的益菌出征。益菌感染。") == "北宋的义军出征。益菌感染。")
        let cancelled = begin()
        privacyReset()
        precondition(learningForm == nil && learnEvent == nil && cancelled.target.stringValue.isEmpty)
        for pair in store.active { precondition(store.remove(pair)) }
        let orphan = begin()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: parent)
        orphan.save()
        precondition(learningForm == nil && orphan.source.stringValue.isEmpty && store.active.isEmpty)
        let locked = begin()
        secureInput = true
        locked.save()
        precondition(learningForm == nil && store.active.isEmpty && locked.source.stringValue.isEmpty)
        secureInput = false
        learning.enabled = true
        for failure in [LearningIssue.unavailable, .unsupported, .unverified, .unsuitable, .copied, .storage] {
            learning.unavailable(failure)
            precondition(learnEvent == failure.rawValue)
            let rows = vocabularyRows()
            let item = rows.first { $0.0 == "最近一次" }?.1.first as? NSTextField
            precondition(item?.stringValue == failure.rawValue)
            let page = settingsPage(rows)
            let size = page.subviews.compactMap { $0 as? NSGridView }.first!.fittingSize
            precondition(size.width <= 580 && size.height <= 456)
        }
        learning.enabled = false
        learnEvent = nil
        print(
            "PASS manual learning button, clear, repeat, storage, scope, secure input, lock and visible failure reasons"
        )
    }
}
