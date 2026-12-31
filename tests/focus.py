"""Exercise real field pinning and caret checks with in-memory accessibility attributes."""
from pathlib import Path
import subprocess
import tempfile

from fixtures import module, TESTS

source = module("Study")
source = source[:source.index("@MainActor\nstruct FocusRecovery")]
# Only replace registration. Exercise the shipping notification comparison.
source = source[:source.index("    private struct Event:")] + """
    func listen(_ events: AsyncStream<Void>.Continuation) -> Bool { false }
    private let target: Target
    init(_ pid:pid_t,_ app:NSString,_ window:NSString) { target = Target(app, window) }
    var changed: Bool {
        let event = attributes.withLock { $0.negative }
        if event == "switchBack" { target.check("otherWindow") }
        if event == "sameWindow" { target.check("window"); target.check("app") }
        return target.moved.withLock { $0 }
    }
}
""" + source[source.index("private actor InsertedRange"):]
source = source.replace("    func stillFocused() -> Bool {", """
    func inspectReturn() -> (Bool,Bool) { (watch?.changed == true, matches()) }
    func stillFocused() -> Bool {""")
source = source.replace("AXUIElementCreateSystemWide()", '"system" as NSString')
source = source.replace("AXIsProcessTrusted()", "true")
source = source.replace("AXUIElementCreateApplication(pid)", '"app" as NSString')
source = source.replace("AXUIElementGetTypeID()", "CFStringGetTypeID()")
source = source.replace("AXUIElementCopyAttributeValue", "readFixture")
source = source.replace("AXUIElementCopyParameterizedAttributeValue", "boundedFixture")
source = source.replace("AXUIElementCopyAttributeNames", "namesFixture")
source = source.replace("AXUIElementIsAttributeSettable", "canSetFixture")
assert source.count("AXUIElementSetAttributeValue(") == 1
source = source.replace("AXUIElementSetAttributeValue", "writeFixture")
source = source.replace("AXUIElementSetMessagingTimeout", "fixtureTimeout")
source = source.replace("CGEvent(source: nil)?.location", "Optional(CGPoint.zero)").replace("CGEvent(source:nil)?.location", "Optional(CGPoint.zero)")
source = source.replace("AXUIElementCopyElementAtPosition", "hitFixture")
source = source.replace("AXUIElementGetPid", "pidFixture")
assert "CGEvent(" not in source
source = source.replace("AXUIElement", "NSString")
assert "AXUIElement" not in source and "AXIsProcessTrusted" not in source
source += (TESTS / "FocusFixture.swift").read_text()
source += "\n" + (TESTS / "FocusLearning.swift").read_text()
assert "NSPasteboard" not in source and "UserDefaults" not in source
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "Probe.swift"
    path.write_text(source)
    production = []
    for name in ("Correction", "LearningEdits", "Vocabulary", "CommunityDirectory", "Product"):
        file = path.parent / (name + ".swift")
        file.write_text(module(name))
        production.append(file)
    subprocess.run(["swiftc", "-parse-as-library", "-swift-version", "6", "-warnings-as-errors",
                    *production, path, "-o", "check"], cwd=tmp, check=True)
    subprocess.run(["./check"], cwd=tmp, check=True, timeout=10)
