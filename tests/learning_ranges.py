"""Check the real range accessors without connecting to any process or pasteboard."""
import subprocess
import tempfile
from pathlib import Path
from fixtures import module

source = module("Study")
methods = source[source.index('    private func text('):source.index('    enum Sample:')]
assert all(name not in methods for name in ('"AXValue"', '"AXSelectedText"', 'NSPasteboard', 'AXUIElementCreate'))
assert methods.count("AXUIElementCopyParameterizedAttributeValue(") == 2
assert methods.count("AXUIElementCopyAttributeValue(") == 1
methods = methods.replace("AXUIElementCopyParameterizedAttributeValue", "slice")
methods = methods.replace("AXUIElementCopyAttributeValue", "composition")
methods = methods.replace("AXUIElement", "NSString")
source = r'''
import Cocoa
import ApplicationServices

final class Field {
    var calls = [String]()
    var mode = ""
    func slice(_ item: NSString, _ key: CFString, _ parameter: AXValue, _ result: inout CFTypeRef?) -> AXError {
        var range = CFRange()
        precondition(AXValueGetValue(parameter, .cfRange, &range))
        precondition(item == "own" && range.location == 9 && range.length == 3)
        calls.append(key as String)
        if key as String == "AXStringForRange" {
            switch mode {
            case "plain": result = "🧪军" as NSString; return .success
            case "wrong": result = "不应越界" as NSString; return .success
            case "timeout": return .cannotComplete
            case "missing": return .noValue
            case "invalid": return .invalidUIElement
            default: return .parameterizedAttributeUnsupported
            }
        }
        precondition(key as String == "AXAttributedStringForRange" && calls.count == 2)
        guard mode != "unsupported" else { return .parameterizedAttributeUnsupported }
        result = NSAttributedString(string: mode == "rich" ? "🧪军" : "长度不符")
        return .success
    }
    func composition(_ item: NSString,_ key: CFString, _ result: inout CFTypeRef?) -> AXError {
        precondition(item == "own" && key as String == "AXTextInputMarkedRange")
        switch mode {
        case "timeout": return .cannotComplete
        case "missing": return .noValue
        case "invalid": result = "bad" as NSString; return .success
        case "marked", "empty":
            var range = CFRange(location: 9, length: mode == "marked" ? 2 : 0)
            result = AXValueCreate(.cfRange,&range); return .success
        default: return .attributeUnsupported
        }
    }
''' + methods + r'''
    func run() {
        for scenario in ["plain","rich","wrong","unsupported","long","missing","timeout","invalid"] {
            mode = scenario
            calls.removeAll()
            let output = text("own",range: CFRange(location:9,length:3))
            let expected = ["plain","rich"].contains(mode) ? "🧪军" : nil
            precondition(output == expected && calls.count == (["rich","unsupported","long"].contains(mode) ? 2 : 1))
        }
        for (scenario, expected) in [("marked",true),("empty",false),("timeout",nil),("invalid",nil),("missing",false),("unsupported",false)] as [(String,Bool?)] {
            mode = scenario
            precondition(composing("own") == expected)
        }
        print("PASS same bounded UTF-16 range, attributed-only, size mismatch, unavailable and marked composition")
    }
}
Field().run()
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp) / "main.swift"
    path.write_text(source)
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", path, "-o", "check"],
                   cwd=tmp, check=True)
    subprocess.run(["./check"], cwd=tmp, check=True, timeout=10)
