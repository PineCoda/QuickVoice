import AVFoundation
import ApplicationServices
import Cocoa
import CoreBluetooth

extension AppDelegate {
    @objc func requestPermissions() {
        guard !settingsLocked, inputAllowed, !secureInput else { return }
        let missing = missingPermissions
        refreshKeyboardIfNeeded(missing: missing)
        let next = missing.first
        let alert = NSAlert()
        alert.messageText = "QuickVoice Community · 权限检查"
        alert.informativeText = Self.permissionSummary(
            missing,
            refreshFailed: keyboardRefreshFailed)
        if let next { alert.addButton(withTitle: next.title) }
        alert.addButton(withTitle: next == nil ? "完成" : "稍后设置")
        guard alert.runModal() == .alertFirstButtonReturn, let next else { return }
        handlePermission(next.pane)
    }

    static func permissionSummary(_ missing: [MissingPermission], refreshFailed: Bool = false) -> String {
        let mic = missing.contains { $0.pane == "Privacy_Microphone" }
        let ax = missing.contains { $0.pane == "Privacy_Accessibility" }
        var lines = ["麦克风 · " + (mic ? "未允许" : "已允许"), "辅助功能 · " + (ax ? "未允许" : "已允许")]
        if let remote = missing.first(where: { $0.pane == "Privacy_Bluetooth" }) {
            lines.append("蓝牙 · 未允许，" + remote.purpose)
        }
        lines.append(
            mic || ax
                ? "请在系统提示或隐私与安全性中选择 QuickVoice Community，授权后重新打开菜单检查。" : "键盘输入权限已齐。请在空白文档中点出光标，再试一句。"
        )
        if refreshFailed {
            lines.removeLast()
            lines.append("按键监听刷新失败，请退出并重新打开社区版。")
        }
        return lines.joined(separator: "\n")
    }

    func updateIcon() {
        guard let btn = statusItem.button else { return }
        let style: (String, String)
        if checkingOption {
            style = ("keyboard", statusLine)
        } else if isBindingKey {
            style = ("keyboard", "绑定按键")
        } else if miRemote?.finishing == true {
            style = ("hourglass", "正在收尾")
        } else if recording == .keyboard && turn.micDisconnected {
            style = ("mic.slash", "麦克风已断开，结束后只转写已录部分")
        } else if isRecording {
            style = ("record.circle.fill", tappingToRecord ? "录音中 · 右 Option 停止 · Esc 取消" : "录音中")
        } else if pending != nil || statusLine == "转写中…" {
            style = ("hourglass", "转写中")
        } else {
            if lastMissing.contains(where: { $0 != "Privacy_Bluetooth" }) {
                style = ("exclamationmark.circle", "点击菜单设置语音输入权限")
            } else {
                style = ("mic.fill", optionToggleEnabled ? "准备好了 · 按一下右 Option 说话" : "准备好了")
            }
        }
        btn.toolTip = ProductInfo.headline + " · " + style.1
        let icon = NSImage(systemSymbolName: style.0, accessibilityDescription: style.1)
        btn.title = icon == nil ? "🎙" : ""
        btn.image = icon
        btn.contentTintColor = isRecording ? (turn.micDisconnected ? .systemOrange : .systemRed) : nil
        btn.setAccessibilityLabel(ProductInfo.headline)
        btn.setAccessibilityValue(style.1)
    }

    // Finder can reopen this menu-only app even when the status item is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard let menu = statusItem?.menu, !isRecording || tappingToRecord, !isBindingKey else { return false }
        let position = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(position) } ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return false }
        let point = NSPoint(x: area.midX - min(menu.size.width, area.width) / 2, y: area.maxY - 12)
        menu.popUp(positioning: nil, at: point, in: nil)
        return false
    }
}
