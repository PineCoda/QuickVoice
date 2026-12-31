import Cocoa

// MARK: - Floating HUD (non-activating, Typeless-style capsule)

@MainActor
final class FloatingHUD {
    private let panel: NSPanel
    private let dotView = NSView()
    private let label = NSTextField(labelWithString: "")
    private let shortcut = NSTextField(labelWithString: "右 ⌥ 停止    Esc 取消")
    private var bars: [NSView] = []
    private var hideWork: DispatchWorkItem?
    private var animTimer: Timer?
    private var startTime: Date?
    private var transcribingStep = 0
    private var liveLabel: String?
    private var localRecording = false
    private var inputNotice: String?

    func showInputNotice(_ message: String?, disconnected: Bool) {
        inputNotice = message
        if let message { label.stringValue = message } else if let liveLabel { label.stringValue = liveLabel }
        if disconnected {
            if !shortcut.isHidden { shortcut.stringValue = "右 ⌥ 转写    Esc 取消" }
            dotView.layer?.backgroundColor = NSColor.systemOrange.cgColor
            for bar in bars { bar.isHidden = true }
        }
    }
    func preview(_ text: String, visible: Bool) {
        guard localRecording, !text.isEmpty else { return }
        liveLabel = visible ? String(text.suffix(24)) : "本机 · \(text.count) 字"
        label.lineBreakMode = visible ? .byTruncatingHead : .byTruncatingTail
        label.stringValue = inputNotice ?? liveLabel ?? ""
    }

    func hidePreview() {
        liveLabel = nil
        label.stringValue = "本机听写中"
        label.lineBreakMode = .byTruncatingTail
    }
    func finishRecording() {
        showShortcut(false)
        animTimer?.invalidate()
        liveLabel = nil
        inputNotice = nil
        localRecording = false
        label.lineBreakMode = .byTruncatingTail
    }

    init() {
        let width: CGFloat = 248
        let height: CGFloat = 52
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        let bg = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        bg.wantsLayer = true
        bg.layer?.backgroundColor = NSColor(calibratedWhite: 0.09, alpha: 0.90).cgColor
        bg.layer?.cornerRadius = height / 2
        bg.layer?.borderWidth = 1
        bg.layer?.borderColor = NSColor(calibratedWhite: 1.0, alpha: 0.16).cgColor

        dotView.frame = NSRect(x: 18, y: (height - 12) / 2, width: 12, height: 12)
        dotView.wantsLayer = true
        dotView.layer?.cornerRadius = 6
        bg.addSubview(dotView)

        label.frame = NSRect(x: 38, y: (height - 22) / 2 - 1, width: 146, height: 22)
        label.font = NSFont.systemFont(ofSize: 15, weight: .medium)
        label.textColor = .white
        label.lineBreakMode = .byTruncatingTail
        bg.addSubview(label)

        shortcut.frame = NSRect(x: 38, y: 6, width: 148, height: 16)
        shortcut.font = .systemFont(ofSize: 11.5, weight: .medium)
        shortcut.textColor = NSColor(white: 0.84, alpha: 1)
        shortcut.isHidden = true
        bg.addSubview(shortcut)

        for i in 0..<5 {
            let b = NSView(frame: NSRect(x: 192 + CGFloat(i) * 8, y: (height - 8) / 2, width: 4, height: 8))
            b.wantsLayer = true
            b.layer?.cornerRadius = 2
            b.layer?.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.36, blue: 0.32, alpha: 0.95).cgColor
            bg.addSubview(b)
            bars.append(b)
        }

        panel.contentView = bg
    }

    private func positionBottomCenter() {
        let screen = NSScreen.main ?? NSScreen.screens.first
        guard let vf = screen?.visibleFrame else { return }
        let x = vf.midX - panel.frame.width / 2
        let y = vf.minY + 72
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private func showShortcut(_ enabled: Bool) {
        shortcut.isHidden = !enabled
        label.frame.origin.y = enabled ? 22 : 14
        if enabled {
            shortcut.stringValue = "右 ⌥ 停止    Esc 取消"
            shortcut.textColor = NSColor(white: 0.84, alpha: 1)
        }
    }

    private func updateShortcut(_ elapsed: TimeInterval) {
        guard bars.first?.isHidden != true else { return }
        let remaining = max(0, OptionTap.recordingLimit - Int(elapsed))
        if remaining <= 30 {
            shortcut.textColor = .systemOrange
            shortcut.stringValue = "右 ⌥ 停止 · \(remaining) 秒后转写"
        }
    }

    func showRecording(local: Bool = false, toggle: Bool = false, powerProvider: @escaping @MainActor () -> CGFloat) {
        finishRecording()
        localRecording = local
        hideWork?.cancel()
        animTimer?.invalidate()
        showShortcut(toggle)
        startTime = Date()
        dotView.layer?.backgroundColor = NSColor(calibratedRed: 1.0, green: 0.28, blue: 0.24, alpha: 1.0).cgColor
        label.stringValue = local ? "本机听写 0.0s" : "云端录音 0.0s"
        for bar in bars { bar.isHidden = false }
        positionBottomCenter()
        panel.orderFrontRegardless()

        animTimer = Timer.scheduledTimer(withTimeInterval: 0.07, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                let elapsed = Date().timeIntervalSince(self.startTime ?? Date())
                if self.liveLabel == nil && self.inputNotice == nil {
                    self.label.stringValue = String(format: self.localRecording ? "本机听写 %.1fs" : "云端录音 %.1fs", elapsed)
                }
                if toggle { self.updateShortcut(elapsed) }
                let p = powerProvider()
                let weights: [CGFloat] = [0.55, 0.85, 1.0, 0.8, 0.5]
                for (idx, b) in self.bars.enumerated() {
                    let jitter = CGFloat.random(in: 0.85...1.15)
                    let h = max(6, min(28, 6 + p * 22 * weights[idx] * jitter))
                    b.frame = NSRect(x: b.frame.origin.x, y: (52 - h) / 2, width: 4, height: h)
                }
            }
        }
    }

    func showTranscribing(_ title: String = "正在转写") {
        showShortcut(false)
        hideWork?.cancel()
        animTimer?.invalidate()
        transcribingStep = 0
        dotView.layer?.backgroundColor = NSColor(calibratedRed: 0.95, green: 0.70, blue: 0.35, alpha: 1.0).cgColor
        for bar in bars { bar.isHidden = true }
        label.stringValue = title + "…"
        positionBottomCenter()
        panel.orderFrontRegardless()

        animTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.transcribingStep = (self.transcribingStep + 1) % 4
                self.label.stringValue = title + String(repeating: ".", count: self.transcribingStep)
            }
        }
    }

    func showOptionCheck(_ message: String) {
        hideWork?.cancel()
        animTimer?.invalidate()
        showShortcut(true)
        for bar in bars { bar.isHidden = true }
        dotView.layer?.backgroundColor = NSColor.systemBlue.cgColor
        label.stringValue = message
        shortcut.stringValue = "不开麦 · Esc 退出检测"
        positionBottomCenter()
        panel.orderFrontRegardless()
    }

    func showResult(_ text: String, isError: Bool = false) {
        finishRecording()
        hideWork?.cancel()
        for bar in bars { bar.isHidden = true }
        dotView.layer?.backgroundColor =
            isError
            ? NSColor(calibratedRed: 1.0, green: 0.42, blue: 0.36, alpha: 1.0).cgColor
            : NSColor(calibratedRed: 0.42, green: 0.82, blue: 0.52, alpha: 1.0).cgColor
        label.stringValue = text
        positionBottomCenter()
        panel.orderFrontRegardless()

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.panel.orderOut(nil) }
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (isError ? 2.2 : 1.1), execute: work)
    }

    func hide() {
        finishRecording()
        label.stringValue = ""
        hideWork?.cancel()
        panel.orderOut(nil)
    }
}
