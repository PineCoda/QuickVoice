"""Run the production correction state machine, sampling cadence, persistence and lookup.
The only field is a scripted in-memory string; AX, pasteboard, defaults and home are isolated.
"""
from pathlib import Path
import subprocess, tempfile
src=Path(__file__).resolve().parent.parent/'src'
from fixtures import module
vocab=module("CommunityDirectory") + "\n" + module("Vocabulary")
s=(src/'Study.swift').read_text()
s=s.replace('import Foundation','''import Foundation
import Synchronization
struct Input: Sendable {
    var value = ""
    var location = 0
    var length = 0
    var focused = true
    var generation = 17
    var skipCount = 0
    var skipRange = 0
    var marked = false
    var reads = 0
    var highMark = 0
    var atCommit = ""
    var interrupted = false
    var allowed = true
    var missing = 0
    var checks = 0
    var observe = false
    var focusSignal: AsyncStream<Void>.Continuation?
    var displaced = false
    var anchored = false
    var selectionSeen = false
}
let fixture = Mutex(Input())
@MainActor enum PasteHelper { static var restoredGeneration: Int? }
''')
# Route the single setter to a local string with UTF-16 caret offsets.
setter = 'AXUIElementSetAttributeValue(field, "AXSelectedText" as CFString, text as CFString) == .success'
assert s.count(setter) == 1
s = s.replace(setter,"""fixture.withLock { state in
            guard state.focused, state.allowed, state.length == 0 else { return false }
            state.value = (state.value as NSString).replacingCharacters(
                in: NSRange(location:state.location, length:state.length), with:text)
            state.location += text.utf16.count
            return true
        }""")
assert "AXUIElementSetAttributeValue" not in s
# Keep the learning fixture isolated from live window notifications and AX calls.
s=s[:s.index("private final class WindowWatch")]+"private struct WindowWatch {}\n"+s[s.index("private actor InsertedRange"):]
s=s[:s.index('    private func attr(')]+'''    var retryable = false
    var canRecover: Bool { retryable }
    func listen(_ events: AsyncStream<Void>.Continuation) -> Bool {
        fixture.withLock {
            guard $0.observe else { return false }
            $0.focusSignal = events
            return true
        }
    }
    func destination() -> (verified: Bool, direct: DirectInsertion?) {
        guard stillFocused(), let field else { return (false, nil) }
        return (true, policy == .terminal ? nil : DirectInsertion(field,pid:pid))
    }
    func permitsUnconfirmed() -> Bool { false }
    func arm() -> Bool {
        let f = fixture.withLock { state in
            state.checks += 1
            return state
        }
        if f.displaced { displaced = true; retryable = false; return false }
        retryable = f.checks <= f.missing
        if retryable { return false }
        guard f.focused, f.allowed else { return false }
        field = AXUIElementCreateApplication(getpid()) // identity only, no AX query
        count = f.value.utf16.count
        selection = CFRange(location:f.location,length:f.length)
        return true
    }
    private func attr(_ e: AXUIElement, _ key: String) -> Any? {
        precondition(key == "AXNumberOfCharacters")
        return fixture.withLock {
            if $0.skipCount > 0 { $0.skipCount -= 1; return nil }
            return $0.value.utf16.count
        }
    }
    private func caret(_ e: AXUIElement) -> CFRange? {
        fixture.withLock { CFRange(location:$0.location,length:$0.length) }
    }
    func insertionObserved(_ units: Int) -> Bool { false }
    private func composing(_ e: AXUIElement) -> Bool? { fixture.withLock { $0.marked } }
    private func matches() -> Bool { fixture.withLock { $0.focused && $0.allowed } }
    func stillFocused() -> Bool {
        let f = fixture.withLock { $0 }
        return matches() && f.location == selection.location && f.length == selection.length && f.value.utf16.count == count
    }
    private func text(_ e: AXUIElement, range: CFRange) -> String? {
        fixture.withLock {
            $0.reads += 1
            $0.highMark = max($0.highMark, range.length)
            if $0.skipRange > 0 { $0.skipRange -= 1; return nil }
            let str = $0.value as NSString
            guard range.location >= 0 && range.location + range.length <= str.length else { return nil }
            return str.substring(with:NSRange(location:range.location,length:range.length))
        }
    }
'''+s[s.index('    enum Sample:'):]
# A scheduling seam only. Keep the actual snapshot, commit checks and disk writes.
hook = 'let receipt = await reader.commit(ready)'
assert s.count(hook) == 1
s = s.replace(hook, '''fixture.withLock { state in
                    guard !state.interrupted, !state.atCommit.isEmpty else { return }
                    state.interrupted = true
                    switch state.atCommit {
                    case "race": state.skipRange = 1
                    case "lost": state.focused = false
                    case "newCopy": state.generation += 1
                    case "moved", "reverted": state.location -= 2; state.length = 2
                    default: preconditionFailure()
                    }
                }
                ''' + hook)
s=s.replace('NSPasteboard.general.changeCount','generationOfFixture()').replace('UserDefaults.standard.bool(forKey: "QVStudyEnabled")','true')
# At a chosen retry boundary hold the actor until the test has actually
# interrupted or replaced the target. Preserve production sleeps and guards.
loop = 'for delay in recovery.delays {'
tick = '                    events.yield(())'
assert s.count(loop) == 1 and s.count(tick) == 1
s = s.replace(loop, 'for (step, delay) in recovery.delays.enumerated() {')
s = s.replace(tick, '''                    await waitForEvent("previous focus attempt") {
                        Task.isCancelled || fixture.withLock { $0.checks >= step + 1 }
                    }
                    await RetryBarrier.pauseIfRequested(delay)
                    if Task.isCancelled { return }
''' + tick)
for marker, flag in [('anchor = a\n','anchored'), ('return .selecting\n','selectionSeen')]:
    assert s.count(marker) == 1
    s = s.replace(marker, 'fixture.withLock { $0.' + flag + ' = true }; ' + marker)
s+='''
@MainActor func waitForEvent(_ name: String, _ ready: () -> Bool) async {
    let deadline = ContinuousClock.now.advanced(by: .seconds(3))
    while !ready() {
        precondition(ContinuousClock.now < deadline, "Missing fixture event: " + name)
        try? await Task.sleep(for: .milliseconds(2))
    }
}
@MainActor enum RetryBarrier {
    static var target: Int?
    static var blocked: CheckedContinuation<Void, Never>?
    static func pauseIfRequested(_ delay: Int) async {
        guard target == delay, !Task.isCancelled else { return }
        target = nil
        await withCheckedContinuation { blocked = $0 }
    }
    static func wait() async {
        await waitForEvent("retry " + String(describing: target)) { blocked != nil }
    }
    static func release() {
        let pending = blocked
        blocked = nil
        pending!.resume()
    }
}
func generationOfFixture() -> Int { fixture.withLock { $0.generation } }
'''+vocab+r'''
// Only the fixture can join the original task. Submission must still return
// immediately during recovery, so keep the mid-retry checks below separate.
extension CorrectionMonitor {
    var pendingFocus: Task<Bool, Never> { primed! }
    func awaitSample(_ flag: KeyPath<Input, Bool>) async {
        await waitForEvent(String(describing: flag)) { fixture.withLock { $0[keyPath:flag] } }
    }
    func finishRecovery(_ expected: Bool, checks: Int, line: UInt = #line) async {
        guard let primed else { preconditionFailure("Missing focus task", line: line) }
        let ready = await primed.value
        let count = fixture.withLock { $0.checks }
        precondition(ready == expected && !recovering && count == checks,
            "ready=\(ready), recovering=\(recovering), checks=\(count), expected=\(expected)/\(checks)", line: line)
    }
}

@main struct Check {
    static func nap(_ ms:Int) async { try? await Task.sleep(for:.milliseconds(ms)) }
    @MainActor static func main() async throws {
        let monitor = CorrectionMonitor()
        if CommandLine.arguments.contains("--recovery") {
            await recovery(monitor, CommandLine.arguments.last!)
            return
        }
        if CommandLine.arguments.contains("--sequence") {
            try await verifySequence(monitor)
            return
        }
        fixture.withLock { $0 = Input() }
        monitor.arm(pid:999999, recovery:FocusRecovery(policy:.terminal, valid:{true}, prepare:{}))
        let terminalReady = await monitor.stillFocused()
        precondition(terminalReady && monitor.enabled)
        let response = monitor.deliveryCheck(units:2)
        monitor.pasted("测试", restore:false)
        precondition(response != nil && monitor.deliveryCheck(units:2) == nil)
        print("PASS terminal permits metadata response but never starts learning")
        var pin = InitialSelection()
        let start = CFRange(location:1,length:0)
        precondition(pin.observe(start,nil) == .missing)
        precondition(pin.observe(nil,3) == .missing)
        precondition(pin.observe(start,3) == .ready)
        precondition(pin.observe(CFRange(location:2,length:0),3) == .changed)
        precondition(pin.observe(CFRange(location:1,length:1),3) == .changed)
        precondition(pin.observe(start,4) == .changed)
        precondition(pin.observe(start,3) == .ready)
        print("PASS only complete snapshots pin caret, selection and length")
        var malformed = InitialSelection()
        precondition(malformed.observe(CFRange(location:-1,length:0),0) == .changed)
        precondition(malformed.observe(CFRange(location:1,length:1),1) == .changed)
        precondition(malformed.observe(nil,-1) == .changed)
        var valid = true
        var prepared = 0
        let recovery = FocusRecovery(valid: { valid }, prepare: { prepared += 1 })
        func delayed(_ n: Int) {
            fixture.withLock { $0 = Input(missing:n) }
            monitor.arm(pid:999999, recovery:recovery)
        }
        fixture.withLock { $0 = Input() }
        monitor.arm(pid:999999, recovery:FocusRecovery(initialValid:{ false }, valid:{ true }, prepare:{ fatalError() }))
        let replaced = await monitor.stillFocused()
        precondition(!replaced && monitor.changedTarget && monitor.uncertainTarget)
        print("PASS changed context before first snapshot and invalid selections rejected")
        precondition(recovery.delays == [20, 40, 80, 100])
        delayed(2)
        await monitor.finishRecovery(true, checks:3)
        let resolved = await monitor.stillFocused()
        precondition(resolved && !monitor.uncertainTarget && prepared == 1 && fixture.withLock { $0.checks == 3 })
        RetryBarrier.target = 40
        delayed(10)
        await RetryBarrier.wait()
        let notReady = await monitor.stillFocused()
        precondition(!notReady && monitor.uncertainTarget)
        valid = false
        RetryBarrier.release()
        await monitor.finishRecovery(false, checks:2)
        let refused = await monitor.stillFocused()
        precondition(!refused && monitor.uncertainTarget && fixture.withLock { $0.checks < 5 })
        valid = true
        RetryBarrier.target = 40
        delayed(10)
        await RetryBarrier.wait()
        let oldFocus = monitor.pendingFocus
        delayed(0)
        RetryBarrier.release()
        let stale = await oldFocus.value
        precondition(!stale)
        await monitor.finishRecovery(true, checks:1)
        let fresh = await monitor.stillFocused()
        precondition(fresh && !monitor.uncertainTarget && fixture.withLock { $0.checks == 1 })
        delayed(10)
        await monitor.finishRecovery(false, checks:5)
        let expired = await monitor.stillFocused()
        precondition(!expired && fixture.withLock { $0.checks == 5 })
        monitor.stop()
        print("PASS delayed field, no waiting at submission, interruption, superseded recovery and bounded retry")
        for interrupt in [false, true] {
            valid = true
            fixture.withLock { $0 = Input(missing:8,observe:true) }
            monitor.arm(pid:999999,recovery:recovery)
            await waitForEvent("last timed poll") {
                fixture.withLock { $0.checks == 5 && $0.focusSignal != nil }
            }
            valid = !interrupt
            let pulse = fixture.withLock { state in
                precondition(state.checks==5)
                state.missing=0
                return state.focusSignal
            }
            guard let pulse else { fatalError("missing focus subscription") }
            pulse.yield(())
            await monitor.finishRecovery(!interrupt, checks:interrupt ? 5:6)
            let recovered = await monitor.stillFocused()
            precondition(recovered == !interrupt && fixture.withLock{$0.checks == (interrupt ? 5:6)})
            monitor.stop()
            guard case .terminated = pulse.yield(()) else { fatalError("stale signal accepted") }
            precondition(fixture.withLock{$0.checks == (interrupt ? 5:6)})
        }
        print("PASS late focus notification, bounded idle poll count, cancellation and stale events")
        valid = true
        fixture.withLock { $0 = Input(missing:6) }
        let cold = FocusRecovery(extended:true,valid:{valid},prepare:{})
        precondition(cold.delays == [20, 40, 80, 100, 160, 250, 300, 350, 400, 400, 400, 350])
        RetryBarrier.target = 160
        monitor.arm(pid:999999,recovery:cold)
        await RetryBarrier.wait()
        let early = await monitor.stillFocused()
        precondition(!early && monitor.uncertainTarget)
        RetryBarrier.release()
        await monitor.finishRecovery(true, checks:7)
        let late = await monitor.stillFocused()
        precondition(late && monitor.neededRetry && !monitor.uncertainTarget && fixture.withLock{$0.checks==7})
        fixture.withLock { $0 = Input(missing:8) }
        RetryBarrier.target = 160
        monitor.arm(pid:999999,recovery:cold)
        await RetryBarrier.wait()
        valid = false
        RetryBarrier.release()
        await monitor.finishRecovery(false, checks:5)
        let cancelled = await monitor.stillFocused()
        precondition(!cancelled && monitor.uncertainTarget)
        monitor.stop()
        valid = true
        fixture.withLock { $0 = Input(focused:false) }
        monitor.arm(pid:999999,recovery:cold)
        await monitor.finishRecovery(false, checks:1)
        fixture.withLock { $0.focused=true }
        let lateTarget = await monitor.stillFocused()
        precondition(!lateTarget && monitor.uncertainTarget && !monitor.neededRetry)
        monitor.stop()
        fixture.withLock { $0 = Input(missing:8) }
        RetryBarrier.target = 80
        monitor.arm(pid:999999,recovery:cold)
        await RetryBarrier.wait()
        fixture.withLock { $0.displaced = true }
        RetryBarrier.release()
        await monitor.finishRecovery(false, checks:4)
        let movedDuringRetry = await monitor.stillFocused()
        precondition(!movedDuringRetry && monitor.changedTarget && monitor.uncertainTarget)
        monitor.stop()
        print("PASS unanchored target rejected and focus switch classified during retry")
        print("PASS bounded cold editor recovery during capture only and cancellation")
        var events = [PersonalLexicon.Event]()
        monitor.onChange = { events.append($0) }
        let pair = TermEdit(source:"蓝皮",target:"蓝瓶")
        let base = "🍎"
        let old = "请换成蓝皮"
        let changed = "请换成蓝瓶"
        let loc = base.utf16.count
        let end = loc + old.utf16.count
        func set(_ text:String,_ at:Int,_ length:Int=0) {
            fixture.withLock { $0.value = text; $0.location = at; $0.length = length }
        }
        func prepare(_ key:String) async {
            monitor.stop()
            fixture.withLock { $0 = Input(value:base,location:loc,allowed:key != "secure") }
            monitor.enabled = key != "disabled"
            monitor.arm(pid:999999)
            let focus = await monitor.stillFocused()
            precondition(focus == (key != "secure"))
            if key == "movedBefore" {
                set(base,0)
                let moved = await monitor.stillFocused()
                precondition(!moved)
                monitor.stop()
                return
            }
            if key == "direct" {
                guard let target = monitor.direct else { fatalError("direct insertion unavailable") }
                precondition(target.write(old) && !target.write(old))
                precondition(fixture.withLock { $0.value == base + old && $0.generation == 17 })
            } else {
                set(base + (key == "notOurText" ? changed : old),end)
            }
            monitor.pasted(old,restore:key == "restore")
            let observes = !["disabled","secure","notOurText"].contains(key)
            if observes { await monitor.awaitSample(\.anchored) }
            if key == "restore" {
                PasteHelper.restoredGeneration = 18
                fixture.withLock { $0.generation = 18 }
            }
            if key == "append" { set(base+old+"吧",end+1); return }
            if key == "leave" { fixture.withLock { $0.focused = false } }
            if key == "clipboard" { fixture.withLock { $0.generation = 19 } }
            if key == "cut" { set(base+String(old.dropLast(2)),end-2); return }
            if key == "outside" { set(base+old,0); return }
            set(base+old,end-2,2)
            if observes && key != "clipboard" && key != "leave" {
                await monitor.awaitSample(\.selectionSeen)
            }
            set(base+changed,end)
            if key == "undo" { await nap(480); set(base+old,end) }
            if key == "next" { await nap(420); monitor.arm(pid:999998) }
            if key == "off" { await nap(420); monitor.enabled = false; monitor.stop() }
        }
        for key in ["movedBefore","disabled","secure","notOurText","append","leave","clipboard","cut","outside","undo","next","off"] {
            await prepare(key)
            await nap(1760)
            precondition(events.isEmpty, "Unexpected learning during \(key)")
        }
        for key in ["normal","restore","normal"] {
            let count = events.count
            await prepare(key)
            await waitForEvent("confirmed correction") { events.count == count + 1 }
            monitor.stop()
        }
        precondition(events == [.counted,.counted,.promoted], "3 distinct edits not promoted")
        precondition(PersonalLexicon.shared.reload())
        precondition(PersonalLexicon.shared.active == [pair])
        precondition(VocabStore.load().applyDirectReplacements(old) == changed)
        precondition(VocabStore.load().localHints(learned: [pair]).contains(pair.target))
        precondition(PersonalLexicon.shared.remove(pair))
        precondition(VocabStore.load().applyDirectReplacements(old) == old)
        events.removeAll()
        for n in 1...3 {
            await prepare("direct")
            await waitForEvent("direct correction") { events.count == n }
            monitor.stop()
            precondition(events.count == n && events.last == (n == 3 ? .promoted : .counted))
            precondition(VocabStore.load().applyDirectReplacements(old) == (n < 3 ? old : changed))
        }
        precondition(PersonalLexicon.shared.reload() && PersonalLexicon.shared.active == [pair])
        precondition(PersonalLexicon.shared.remove(pair))
        print("PASS direct input leaves board untouched, three distinct corrections, next phrase corrected")
        try "蓝皮 => 手动".write(to:VocabStore.vocabURL,atomically:true,encoding:.utf8)
        var dictionaryConflict = false
        monitor.onIssue = { if $0 == .dictionary { dictionaryConflict = true } }
        await prepare("normal")
        await waitForEvent("manual rule took priority") { dictionaryConflict }
        monitor.stop()
        precondition(events.count == 3 && VocabStore.load().applyDirectReplacements(old) == "请换成手动")
        print("PASS synthetic focus, selection, clipboard restore, 3 sessions, promotion, persisted lookup, removal, manual priority and 12 negative scenarios")
    }
}
'''
s += (src.parent / 'tests/LearningConversation.swift').read_text()
s += (src.parent / 'tests/LearningRecovery.swift').read_text()
assert 'AXUIElementCopy' not in s and 'NSPasteboard' not in s and 'UserDefaults' not in s
with tempfile.TemporaryDirectory() as folder:
    p=Path(folder)
    for name,sample in [('StudyFixture.swift',s),('Product.swift',(src/'Product.swift').read_text()),('Correction.swift',(src/'Correction.swift').read_text()),('LearningEdits.swift',module('LearningEdits'))]:
        (p/name).write_text(sample.replace('FileManager.default.homeDirectoryForCurrentUser','URL(fileURLWithPath:FileManager.default.currentDirectoryPath)'))
    subprocess.run(['swiftc','-swift-version','6','-warnings-as-errors','StudyFixture.swift','Correction.swift','LearningEdits.swift','Product.swift','-o','fixture'],cwd=p,check=True)
    from concurrent.futures import ThreadPoolExecutor
    import sys
    def run_case(key):
        work=p/key
        work.mkdir()
        result=subprocess.run([p/'fixture','--recovery',key],cwd=work,timeout=12)
        return (key,result.returncode)
    cases="sameSelection latePaste unknown sensitive fastSix inside ime marked end transient unsupported race moved reverted lost newCopy cursor undo barrier append foreign outside".split()
    with ThreadPoolExecutor(max_workers=4) as pool:
        outcomes=list(pool.map(run_case,cases))
    errors=[name for name,code in outcomes if code != 0]
    if errors: raise RuntimeError("Recovery failures: " + ", ".join(errors))
    print('PASS',len(cases),'bounded selection, timing, composition, privacy and commit scenarios')
    if "--recovery-only" in sys.argv: sys.exit(0)
    subprocess.run(['./fixture'],cwd=p,check=True,timeout=55)
    other=p/'sequence'
    other.mkdir()
    subprocess.run([p/'fixture','--sequence'],cwd=other,check=True,timeout=33)
