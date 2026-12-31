"""Optional macOS GUI session test of WebKit editability, independent of Safari and live paste."""
from pathlib import Path
import subprocess
import tempfile

from fixtures import module

source = module("Study")
source = source[:source.index("    private func text(")]
# Our own AppKit AX server runs on the main thread. Do not await a query to ourselves.
source = source.replace("private actor InsertedRange", "@MainActor private final class InsertedRange")
source += r'''
    func accepts(_ item: AXUIElement, role: String) -> Bool {
        precondition(!supportsReplacement(item), "Document controls must never rely on a setter receipt alone")
        return safe(item, role: role) && caret(item) != nil && attr(item, "AXNumberOfCharacters") is Int
    }
}

import WebKit

@MainActor final class Page: NSObject, WKNavigationDelegate {
    let window = NSWindow(contentRect: NSMakeRect(-8000, -8000, 540, 350),
                          styleMask: [.titled], backing: .buffered, defer: false)
    let web: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 540, height: 350), configuration: config)
        super.init()
    }

    func begin() {
        web.navigationDelegate = self
        window.contentView = web
        window.orderBack(nil)
        web.loadHTMLString("""
            <!doctype html><meta http-equiv="Content-Security-Policy" content="default-src 'none'">
            <textarea autofocus></textarea><textarea readonly></textarea>
            <input><input readonly><input type="password"><input disabled>
            """, baseURL: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
            print("Incomplete test. The six WebKit controls did not appear.")
            exit(2)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        inspect()
    }

    func inspect() {
        let app = AXUIElementCreateApplication(getpid())
        var nodes = 0
        var accepted = [Bool]()
        func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
            return value
        }
        func visit(_ item: AXUIElement, depth: Int) {
            guard depth <= 16, nodes < 120 else { return }
            nodes += 1
            let role = attribute(item, "AXRole") as? String ?? ""
            if ["AXTextArea", "AXTextField", "AXSecureTextField"].contains(role) {
                let probe = InsertedRange(getpid(), extended: true, policy: .safari)
                accepted.append(probe.accepts(item, role: role))
            }
            let key = depth == 0 ? "AXWindows" : "AXChildren"
            if let children = attribute(item, key) as? [AXUIElement] {
                for child in children { visit(child, depth: depth + 1) }
            }
        }
        visit(app, depth: 0)
        guard accepted.count == 6 else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.inspect() }
            return
        }
        window.orderOut(nil)
        print("textarea, readonly, input, readonly, password, disabled", accepted)
        guard accepted == [true, false, true, false, false, false] else { exit(1) }
        print("PASS own offscreen WebKit controls, no direct setter. No Safari or target delivery test.")
        exit(0)
    }
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
let page = Page()
page.begin()
application.run()
'''
with tempfile.TemporaryDirectory() as tmp:
    swift = Path(tmp) / "main.swift"
    swift.write_text(source)
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", swift, "-o", "check"],
                   cwd=tmp, check=True)
    subprocess.run(["./check"], cwd=tmp, check=True, timeout=20)
