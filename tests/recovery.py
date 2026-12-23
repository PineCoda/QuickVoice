"""Test the real recovery logic and a memory-only substitute for every pasteboard object."""
from pathlib import Path
import subprocess
import tempfile

from fixtures import TESTS, module

clipboard = module("PasteHelper")
# Exercise the real key events in memory. Never dispatch to a live process.
posting = clipboard[clipboard.index("    static func paste("):clipboard.index("    static func commit(")]
assert ".post(tap:" not in posting, "Global paste can be routed to a different process"
assert posting.count(".postToPid(") == 2
posting = posting.replace(".postToPid(", ".capture(")
assert ".post" not in posting
posting = posting.replace("AXIsProcessTrusted()", "true").replace("IsSecureEventInputEnabled()", "secure")
posting = posting.replace("NSWorkspace.shared.frontmostApplication?.processIdentifier", "front")
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text("""
import Cocoa
import Carbon.HIToolbox
var events = [(pid_t, CGEvent)]()
extension CGEvent {
    @MainActor func capture(_ pid: pid_t) { events.append((pid, self)) }
}
@MainActor enum Probe {
    struct Plan {}
    enum Board { case general }
    static var front: pid_t = 42
    static var secure = false
    static func commit(_ text: String, plan: Plan?, board: Board, focused: () -> Bool, post: () -> Void) -> Bool {
        guard focused() else { return false }
        post()
        return true
    }
""" + posting + """
}
@MainActor func attempt(_ pid: pid_t?, _ stable: Bool = true) -> Bool {
    Probe.paste("fixture", plan: nil, targetPID: pid, stable: { stable })
}
precondition(!attempt(nil) && !attempt(0) && !attempt(7) && !attempt(42, false))
Probe.secure = true
precondition(!attempt(42) && events.isEmpty)
Probe.secure = false
precondition(attempt(42) && events.count == 2)
precondition(events.map { $0.1.type } == [.keyDown, .keyUp])
for (pid, event) in events {
    precondition(pid == 42 && event.flags == .maskCommand)
    precondition(event.getIntegerValueField(.keyboardEventKeycode) == Int64(kVK_ANSI_V))
    precondition(event.getIntegerValueField(.keyboardEventAutorepeat) == 0)
}
print("PASS targeted paste pair, no global dispatch, focus and secure vetoes")
""")
    subprocess.run(["swiftc","-swift-version","6",path,"-o","delivery"],cwd=tmp,check=True)
    subprocess.run(["./delivery"],cwd=tmp,check=True)

# Execute the production privacy gate with synthetic application and window focus chains.
gate = clipboard[clipboard.index("    static func unprotectedFocus("):clipboard.index("    static func prepare(restoreClipboard: Bool, targetPID:")]
gate = gate.replace("AXUIElementCopyAttributeValue", "read").replace("AXUIElementGetTypeID()", "CFStringGetTypeID()")
gate = gate.replace("AXUIElementSetMessagingTimeout(field, 0.05)", "").replace("AXUIElement","NSString")
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text("""
import Foundation
import ApplicationServices
enum Probe {
    static func read(_ e:NSString,_ key:CFString,_ value:inout CFTypeRef?) -> AXError {
        switch key as String {
        case "AXFocusedWindow": value = "window" as NSString
        case "AXFocusedUIElement":
            if e == "error" {return .cannotComplete}
            if e == "window" {value = "control" as NSString}
            else if e == "control" || e == "AXWebArea" {return .noValue}
            else if e == "protected" {value = "secret" as NSString}
            else if e == "secret" {return .noValue}
            else {value = "AXWebArea" as NSString}
        case "AXRole": value = e
        case "AXSubrole":
            guard e == "control" && password else {return .noValue}
            value = "AXSecureTextField" as NSString
        case "AXProtectedContent": value = (e == "secret") as NSNumber
        default: fatalError()
        }
        return .success
    }
    nonisolated(unsafe) static var password = false
""" + gate + """
}
precondition(Probe.unprotectedFocus("ordinary"))
precondition(!Probe.unprotectedFocus("protected"))
precondition(Probe.unprotectedFocus("error"))
Probe.password = true
precondition(!Probe.unprotectedFocus("ordinary"))
print("PASS web area fallback, window-only password, protected field and AX error")
""")
    subprocess.run(["swiftc","-swift-version","6",path,"-o","check"],cwd=tmp,check=True)
    subprocess.run(["./check"],cwd=tmp,check=True)
clipboard = (
    clipboard[:clipboard.index("    static func safeDestinationForCopy(")]
    + clipboard[clipboard.index("    static func prepare(restoreClipboard: Bool, board"):clipboard.index("    static func paste(")]
    + clipboard[clipboard.index("    static func commit("):]
)
clipboard = clipboard.replace("import Cocoa", "").replace("import ApplicationServices", "")
clipboard = clipboard.replace("NSPasteboard", "Board").replace("enum PasteHelper", "private enum PasteHelper")
assert not any(word in clipboard for word in ["AXIsProcessTrusted", "NSWorkspace", "CGEvent", "NSPasteboard"])

# Two independent copies simulate a relaunch, sharing only the board and the mock preference.
clipboard = clipboard.replace("UserDefaults.standard", "TestPreferences.standard")
assert "UserDefaults" not in clipboard
clipboard += "\n" + clipboard.replace("private enum PasteHelper", "private enum Relaunched")
for test, code in [("RecoveryFixture", module("RecentTranscripts")), ("ClipboardFixture", clipboard)]:
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        file = root / (test + ".swift")
        file.write_text(code + "\n" + (TESTS / file.name).read_text())
        subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
                        "-O", file, "-o", root / "check"], cwd=root, check=True)
        subprocess.run(["./check"], cwd=root, timeout=15, check=True)
