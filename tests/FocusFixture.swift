import Synchronization

private struct FieldState: Sendable {
    var windowBounded = false
    var missingWindow = false
    var terminalChild = false
    var negative = ""
    var front = true
    var scenario = ""
    var window = "window"
    var field = "field"
    var subrole = "AXSearchField"
    var hidden = false
    var writable = true
    var busy = false
    var plural = false
    var ranges = 1
    var pos = 0
    var count: Int? = 0
    var length = 0
    var writes = 0
    var reads = 0
    var slice = ""
}

private let attributes = Mutex(FieldState())

private func fixtureTimeout(_ element: NSString, _ timeout: Double) {
    precondition(timeout == 0.08)
    if element == "window" { attributes.withLock { $0.windowBounded = true } }
}

private func pidFixture(_ element: NSString, _ pid: inout pid_t) -> AXError {
    pid = attributes.withLock {
        $0.scenario == "alternateForeign" || $0.negative == "foreign"
            || ($0.negative == "rootForeign"
                && element == (["windowChain", "nested"].contains($0.scenario) ? "container" : "root"))
            ? 43 : 42
    }
    return .success
}
private func hitFixture(_ app: NSString, _ x: Float, _ y: Float, _ hit: inout NSString?) -> AXError {
    hit = attributes.withLock { $0.field as NSString }
    return .success
}

private func namesFixture(_ field: NSString, _ names: inout CFArray?) -> AXError {
    let mode = attributes.withLock { $0.scenario }
    if mode == "unknownCapabilities" { return .cannotComplete }
    var keys = ["AXValue", "AXTextInputMarkedRange", "AXNumberOfCharacters", "AXSelectedTextRange"]
    if mode != "unlistedSetter" { keys.append("AXSelectedText") }
    if mode == "document" { keys += ["AXDOMIdentifier", "AXSelectedTextMarkerRange", "AXDOMClassList"] }
    names = keys as CFArray
    return .success
}

private func writeFixture(_ field: NSString, _ key: CFString, _ value: CFString) -> AXError {
    attributes.withLock {
        precondition(field == $0.field as NSString && key as String == "AXSelectedText" && value as String == "中🌲")
        $0.writes += 1
        return $0.scenario == "setterTimeout" ? .cannotComplete : .success
    }
}

private func canSetFixture(_ element: NSString, _ key: CFString, _ result: inout DarwinBoolean) -> AXError {
    let state = attributes.withLock { $0 }
    if state.scenario.hasPrefix("web") || state.scenario.hasPrefix("terminal") {
        switch key as String {
        case "AXValue": result = DarwinBoolean(state.scenario == "webEdit" || state.scenario == "webCold")
        case "AXSelectedText": result = DarwinBoolean(state.scenario.hasPrefix("web"))
        case "AXSelectedTextRange": result = DarwinBoolean(state.writable)
        default: fatalError("unexpected query")
        }
        return .success
    }
    if key as String == "AXSelectedText" && state.scenario == "unsupported" { return .attributeUnsupported }
    if key as String == "AXSelectedText" && state.scenario == "slowSetter" { return .cannotComplete }
    if key as String == "AXSelectedText" && state.scenario == "noReplacement" { return .attributeUnsupported }
    if key as String == "AXValue" || state.scenario == "selectableOnly" && key as String == "AXSelectedText" {
        result = DarwinBoolean(!["selectableOnly", "noReplacement", "selectionWritable"].contains(state.scenario))
        return .success
    }
    if key as String == "AXSelectedTextRange", state.scenario == "textOnly" { return .attributeUnsupported }
    precondition(
        key as String == "AXSelectedTextRange" || key as String == "AXSelectedText")
    result = DarwinBoolean(state.writable)
    return state.busy ? .cannotComplete : .success
}

private func readFixture(_ element: NSString, _ key: CFString, _ value: inout CFTypeRef?) -> AXError {
    let state = attributes.withLock { $0 }
    var range = CFRange(location: state.pos, length: state.length)
    if element == "container" && ["nestedSearch", "windowSearch"].contains(state.scenario) && key as String == "AXRole"
    {
        value = "AXButton" as NSString
        return .success
    }
    if element == "root" && state.scenario == "wrapGroup" && key as String == "AXRole" {
        value = "AXGroup" as NSString
        return .success
    }
    if element == (["windowChain", "nested"].contains(state.scenario) ? "container" : "root") {
        switch (state.negative, key as String) {
        case ("rootProtected", "AXProtectedContent"), ("rootReadonly", "AXReadOnly"): value = true as NSNumber
        case ("rootDisabled", "AXEnabled"), ("rootFixed", "AXEditable"): value = false as NSNumber
        case ("rootWindow", "AXWindow"): value = "other" as NSString
        case ("rootSecure", "AXSubrole"): value = "AXSecureTextField" as NSString
        default: break
        }
        if value != nil { return .success }
    }
    switch key as String {
    case "AXTextInputMarkedRange": return .attributeUnsupported
    case "AXFocusedApplication": return .noValue
    case "AXFrontmost": value = state.front as NSNumber
    case "AXFocusedWindow":
        if state.missingWindow || ["windowMetadataLost", "noWindow"].contains(state.negative) {
            return .cannotComplete
        }
        value = state.window as NSString
    case "AXFocusedUIElement":
        if state.scenario == "shellNoChild" {
            if element != "app" { return .noValue }
            value = "window" as NSString
            return .success
        }
        if state.scenario == "timeout" { return .cannotComplete }
        if ["nested", "nestedSearch"].contains(state.scenario) {
            value = (element == "app" ? "root" : element == "root" ? "container" : state.field) as NSString
            return .success
        }
        if state.scenario == "windowSearch" && element == "container" {
            if state.negative == "empty" { return .noValue }
            if state.negative == "self" {
                value = element
                return .success
            }
        }
        if ["windowChain", "windowSearch"].contains(state.scenario) {
            if element == "app" { return .noValue }
            value = (element == "window" ? "container" : state.field) as NSString
            return .success
        }
        if state.scenario == "webCold" {
            value = "root" as NSString
            return .success
        }
        if element == "app" && state.scenario.hasPrefix("alternate") { return .noValue }
        if element == "window" { precondition(state.windowBounded) }
        if element == "window" && ["alternateAbsent", "alternateHit"].contains(state.scenario) { return .noValue }
        if element == "app" && state.scenario.hasPrefix("wrap") {
            value = "root" as NSString
        } else if state.scenario == "wrapEmpty" {
            return .noValue
        } else {
            value = state.field as NSString
        }
    case "AXRole":
        if state.negative.hasPrefix("AX") {
            value = state.negative as NSString
            return .success
        }
        if state.terminalChild && element == state.field as NSString {
            value = "AXTextArea" as NSString
            return .success
        }
        if state.negative == "windowMetadataLost" { return .cannotComplete }
        if state.scenario == "noRole" { return .noValue }
        if state.scenario == "windowShell" || element == "otherWindow" || element == "window" {
            value = "AXWindow" as NSString
            return .success
        }
        if state.scenario == "button" {
            value = "AXButton" as NSString
            return .success
        }
        if element == "root" && ["nested", "nestedSearch"].contains(state.scenario) {
            value = "AXWebArea" as NSString
            return .success
        }
        if element == "container" {
            value = "AXGroup" as NSString
            return .success
        }
        if state.scenario.hasPrefix("web") || state.scenario.hasPrefix("terminal") {
            value =
                (element == "root" ? "AXWebArea" : (state.scenario == "terminalField" ? "AXTextField" : "AXTextArea"))
                as NSString
            return .success
        }
        if state.scenario == "cold" {
            value = "AXUnknown" as NSString
            return .success
        }
        value =
            (element == "root" ? (state.scenario == "wrapWeb" ? "AXWebArea" : "AXButton") : "AXTextField") as NSString
    case "AXReadOnly":
        if state.negative != "explicitReadOnly" { return .attributeUnsupported }
        value = true as NSNumber
    case "AXEnabled":
        if element == "container" && state.negative == "busyWrapper" { return .cannotComplete }
        value = (state.negative != "disabled" && state.scenario != "disabled") as NSNumber
    case "AXEditable":
        if state.scenario != "readonlySelection" { return .attributeUnsupported }
        value = false as NSNumber
    case "AXWindow":
        value =
            (state.negative == "window" || ["wrapWindow", "alternateWindow"].contains(state.scenario)
            ? "other" : state.window) as NSString
    case "AXFocused":
        if state.negative == "notReady" { return .noValue }
        if state.negative == "focusMoved" && element == "field" {
            value = false as NSNumber
            return .success
        }
        value = (state.negative != "blur" && !["wrapBlur", "alternateBlur"].contains(state.scenario)) as NSNumber
    case "AXSubrole":
        if state.negative == "hidden" {
            value = "AXSecureTextField" as NSString
            return .success
        }
        if state.scenario.hasPrefix("web") || state.scenario.hasPrefix("terminal") { return .noValue }
        value = state.subrole as NSString
    case "AXProtectedContent": value = state.hidden as NSNumber
    case "AXNumberOfCharacters": value = state.count.map { NSNumber(value: $0) }
    case "AXSelectedTextRange":
        if state.plural { return .noValue }
        value = AXValueCreate(.cfRange, &range)
    case "AXSelectedTextRanges":
        if state.scenario == "singleOnly" { return .attributeUnsupported }
        if state.scenario == "conflict" { range.location += 1 }
        value = Array(repeating: AXValueCreate(.cfRange, &range)!, count: state.ranges) as NSArray
    default: fatalError("Unexpected read")
    }
    return .success
}

@main
struct FocusFixture {
    static func main() async {
        await learnableFields()
        for name in ["windowShell", "cold", "noRole", "alternateAbsent", "timeout", "shellNoChild"] {
            attributes.withLock { $0 = FieldState(scenario: name) }
            let probe = InsertedRange(42)
            let first = await probe.arm()
            _ = await probe.permitsUnconfirmed()
            let eligible = await probe.canRecover
            attributes.withLock { $0 = FieldState(field: "late-editor") }
            let recovered = await probe.arm()
            let current = await probe.destination()
            precondition(!first && eligible && recovered && current.direct?.pid == 42, name)
        }
        print("PASS bounded recovery of the first editor after missing focus, shell or timeout")
        for name in [
            "ready", "setterTimeout", "unsupported", "slowSetter", "selected", "webReadonly", "terminalPrompt",
            "blur", "foreign", "hidden", "disabled", "explicitReadOnly", "window", "selection", "changed",
            "multiple", "replaced", "notReady", "switchBack",
        ] {
            attributes.withLock {
                $0 = FieldState(scenario: name == "disabled" ? "ready" : name, count: 3)
                if name == "selected" { $0.length = 1 }
            }
            let probe = InsertedRange(42, policy: name == "terminalPrompt" ? .terminal : .standard)
            let pinned = await probe.arm()
            precondition(pinned, name)
            attributes.withLock {
                $0.negative = name
                if name == "selection" { $0.pos = 1 }
                if name == "changed" { $0.count = 4 }
                if name == "multiple" { $0.ranges = 2 }
                if name == "replaced" { $0.field = "different" }
            }
            let target = await probe.destination()
            if ["ready", "setterTimeout"].contains(name) {
                guard target.verified, let direct = target.direct else { fatalError(name) }
                let sent = direct.write("中🌲")
                precondition(sent == (name == "ready") && !direct.write("中🌲"))
                precondition(attributes.withLock { $0.writes } == 1)
            } else {
                precondition(target.direct == nil && attributes.withLock { $0.writes } == 0, name)
            }
        }
        for mode in ["document", "unknownCapabilities", "unlistedSetter"] {
            let p = InsertedRange(42)
            attributes.withLock { $0 = FieldState(scenario: mode) }
            let pinned = await p.arm()
            let dest = await p.destination()
            guard pinned && dest.verified && dest.direct == nil else {
                print("FAIL advertised replacement cannot guarantee document input", mode)
                exit(1)
            }
        }
        print("PASS document or indeterminate setter uses safe paste before any write attempt")
        print("PASS direct insertion needs a verified, editable single caret and never retries a timeout")
        for checkVerified in [false, true] {
            let a = InsertedRange(42)
            attributes.withLock { $0 = FieldState() }
            let pinned = await a.arm()
            attributes.withLock { $0 = FieldState(negative: "focusMoved", field: "sibling") }
            if checkVerified {
                let d = await a.destination()
                precondition(!d.verified && d.direct == nil)
            }
            let allowed = await a.permitsUnconfirmed()
            let moved = await a.displaced
            precondition(pinned && !allowed && moved)
        }
        for retry in [false, true] {
            let partial = InsertedRange(42)
            attributes.withLock { $0 = FieldState(count: nil) }
            let incomplete = await partial.arm()
            attributes.withLock { $0 = FieldState(negative: "focusMoved", field: "sibling") }
            if retry {
                _ = await partial.arm()
                let moved = await partial.displaced
                guard moved else {
                    print("FAIL partial editor retargeted during recovery")
                    exit(1)
                }
            }
            let redirected = await partial.permitsUnconfirmed()
            guard !incomplete && !redirected else {
                print("FAIL partial editor authorized sibling")
                exit(1)
            }
        }
        for reason in ["hidden", "disabled", "explicitReadOnly", "window", "foreign"] {
            let gap = InsertedRange(42)
            attributes.withLock { $0 = FieldState(scenario: "windowShell") }
            let first = await gap.arm()
            attributes.withLock { $0 = FieldState(negative: reason) }
            _ = await gap.arm()
            let event = await gap.permitsUnconfirmed()
            let canRecover = await gap.canRecover
            attributes.withLock { $0 = FieldState() }
            let later = await gap.permitsUnconfirmed()
            precondition(!first && !event && !later && !canRecover, reason)
        }
        print("PASS sibling focus shift and unsafe late editor revoke both input paths")
        var unexpected = [String]()
        // Browser preparation and the standard desktop path share the same gate.
        for extended in [false, true] {
            for missingWindow in [false, true] {
                for scenario in [
                    "alternateAbsent", "timeout", "webCold", "noRole", "cold", "wrapSearch", "nestedSearch", "button",
                    "wrapEmpty", "wrapBlur", "protected", "password", "disabled", "readonlySelection",
                ] {
                    let probe = InsertedRange(42, extended: extended)
                    attributes.withLock {
                        $0 = FieldState(scenario: "shellNoChild")
                        if missingWindow { $0.negative = "noWindow" }
                    }
                    let pinned = await probe.arm()
                    _ = await probe.permitsUnconfirmed()
                    attributes.withLock {
                        $0 = FieldState(scenario: scenario, count: nil)
                        if missingWindow { $0.negative = "noWindow" }
                        if scenario == "password" { $0.subrole = "AXSecureTextField" }
                        $0.hidden = scenario == "protected"
                    }
                    let allowed = await probe.permitsUnconfirmed()
                    let expected = [
                        "alternateAbsent", "timeout", "webCold", "noRole", "cold", "wrapSearch", "nestedSearch",
                    ].contains(scenario)
                    if pinned || allowed != expected { unexpected.append(scenario) }
                }
            }
        }
        for scenario in ["wrapSearch", "wrapGroup", "nested", "wrapWeb"] {
            let probe = InsertedRange(42)
            attributes.withLock { $0 = FieldState(missingWindow: true, negative: "rootWindow", scenario: scenario) }
            let allowed = await probe.permitsUnconfirmed()
            if allowed { unexpected.append("owner mismatch " + scenario) }
        }
        let terminalSearch = InsertedRange(42, policy: .terminal)
        attributes.withLock { $0 = FieldState(terminalChild: true, scenario: "wrapSearch") }
        let terminalSearchAllowed = await terminalSearch.permitsUnconfirmed()
        if terminalSearchAllowed { unexpected.append("late terminal search") }
        for role in ["AXStaticText", "AXMenuItem", "AXLink", "AXScrollBar", "AXUnknown"] {
            attributes.withLock { $0 = FieldState(negative: role, scenario: "terminalPrompt") }
            let cold = InsertedRange(42, policy: .terminal)
            let permitted = await cold.permitsUnconfirmed()
            precondition(permitted == (role == "AXUnknown"), role)
        }
        let terminalGap = InsertedRange(42, policy: .terminal)
        attributes.withLock { $0 = FieldState(scenario: "timeout") }
        let terminalAllowed = await terminalGap.permitsUnconfirmed()
        precondition(!terminalAllowed, "no blind terminal paste")
        if !unexpected.isEmpty {
            print("FAIL fallback", unexpected)
            exit(1)
        }
        print("PASS browser and desktop fallback, late search, privacy vetoes and terminal gap")
        for remembered in [false, true] {
            for scenario in [
                "shellNoChild", "cold", "noRole", "webCold", "timeout", "button", "password", "protected", "ready",
                "webEdit", "nested",
            ] {
                let probe = InsertedRange(42, extended: true)
                attributes.withLock { $0 = FieldState(scenario: "shellNoChild") }
                if remembered { _ = await probe.arm() }
                attributes.withLock {
                    $0 = FieldState(scenario: scenario)
                    $0.negative = scenario == "shellNoChild" ? "windowMetadataLost" : "noWindow"
                    $0.hidden = scenario == "protected"
                    if scenario == "password" { $0.subrole = "AXSecureTextField" }
                }
                let armed = await probe.arm()
                let allowed = await probe.permitsUnconfirmed()
                if armed || allowed == ["button", "password", "protected"].contains(scenario) {
                    unexpected.append("\(scenario) remembered=\(remembered)")
                }
                if ["shellNoChild", "cold", "noRole", "webCold"].contains(scenario) {
                    attributes.withLock {
                        $0 = FieldState(scenario: "ready")
                        $0.negative = "noWindow"
                    }
                    let recovered = await probe.permitsUnconfirmed()
                    precondition(recovered, "late first editor")
                }
            }
        }
        if !unexpected.isEmpty {
            print("FAIL no current window", unexpected)
            exit(1)
        }
        print("PASS missing window permits stable fallback without overriding vetoes")
        let shell = InsertedRange(42, extended: true)
        attributes.withLock { $0 = FieldState(scenario: "shellNoChild") }
        let shellPinned = await shell.arm()
        attributes.withLock { $0.negative = "windowMetadataLost" }
        let shellAllowed = await shell.permitsUnconfirmed()
        if shellPinned || !shellAllowed {
            print("FAIL remembered window without metadata")
            exit(1)
        }
        print("PASS remembered window without metadata is not a verified target")
        var failures = [String]()
        for name in ["alternateHit", "shellNoChild", "lost", "lostShell", "lostTimeout"] {
            let p = InsertedRange(42, extended: true)
            let locked = name.hasPrefix("lost")
            attributes.withLock { $0 = FieldState(scenario: locked ? "ready" : name) }
            let armed = await p.arm()
            if locked {
                attributes.withLock {
                    $0.scenario =
                        name == "lostShell" ? "shellNoChild" : name == "lostTimeout" ? "timeout" : "alternateHit"
                    $0.field = "other-field"
                }
            }
            let strict = await p.stillFocused()
            let fallback = await p.permitsUnconfirmed()
            print("focus-case", name, armed, strict, fallback)
            if armed != locked || strict || !fallback { failures.append(name) }
            if !locked {
                attributes.withLock { $0 = FieldState(scenario: "ready", field: "fresh-editor") }
                let first = await p.permitsUnconfirmed()
                precondition(first, "first explicit editor must remain available")
            }
        }
        if !failures.isEmpty {
            print("FAIL", failures)
            exit(1)
        }
        print("PASS empty focus allows fallback only; no pointer pinning")
        for scenario in ["wrapWeb", "wrapSearch", "wrapGroup", "nested", "windowChain"] {
            for mode in [
                "rootForeign", "rootWindow", "rootDisabled", "rootFixed", "rootReadonly", "rootSecure", "rootProtected",
            ] {
                for late in [false, true] {
                    attributes.withLock { $0 = FieldState(scenario: scenario) }
                    let f = InsertedRange(42)
                    if late {
                        let ready = await f.arm()
                        precondition(ready, scenario)
                    }
                    attributes.withLock { $0.negative = mode }
                    let strict = late ? await f.stillFocused() : await f.arm()
                    let protected = await f.protectedInput
                    let fallback = await f.permitsUnconfirmed()
                    precondition(!strict && !fallback, scenario + mode)
                    precondition(protected == ["rootSecure", "rootProtected"].contains(mode), scenario + mode)
                }
            }
        }
        print("PASS parent restrictions before and after focus, including nested and window references")
        for scenario in [
            "wrapSearch", "nestedSearch", "windowSearch", "wrapEmpty", "button", "wrapWindow", "wrapBlur", "wrapHidden",
        ] {
            attributes.withLock {
                $0 = FieldState(scenario: scenario)
                $0.count = nil
                $0.hidden = scenario == "wrapHidden"
            }
            let f = InsertedRange(42)
            let strict = await f.arm()
            let fallback = await f.permitsUnconfirmed()
            precondition(
                !strict && fallback == ["wrapSearch", "nestedSearch", "windowSearch"].contains(scenario), scenario)
        }
        for changed in ["swapped", "disabled", "explicitReadOnly", "hidden", "blur", "window", "foreign"] {
            attributes.withLock {
                $0 = FieldState(scenario: "wrapSearch")
                $0.count = nil
            }
            let f = InsertedRange(42)
            _ = await f.arm()
            attributes.withLock {
                $0.negative = changed
                if changed == "swapped" { $0.field = "different" }
            }
            let permitted = await f.permitsUnconfirmed()
            precondition(!permitted, changed)
        }
        for scenario in ["nestedSearch", "windowSearch", "wrapSearch"] {
            attributes.withLock { $0 = FieldState(scenario: scenario) }
            let f = InsertedRange(42, extended: true)
            let ready = await f.arm()
            let focused = await f.stillFocused()
            precondition(ready && focused, scenario)
        }
        for mode in ["empty", "self"] {
            attributes.withLock { $0 = FieldState(negative: mode, scenario: "windowSearch") }
            let f = InsertedRange(42, extended: true)
            let ready = await f.arm()
            let permitted = await f.permitsUnconfirmed()
            precondition(!ready && !permitted, mode)
        }
        print("PASS missing search count requires an explicit focused editable child")
        for scenario in [
            "alternateAbsent", "cold", "webCold", "readonlySelection", "disabled", "selectableOnly", "alternateForeign",
            "alternateWindow", "alternateBlur", "button", "password", "timeout", "protected",
        ] {
            let probe = InsertedRange(42)
            attributes.withLock {
                $0 = FieldState(scenario: scenario)
                $0.hidden = scenario == "protected"
                if scenario == "password" { $0.subrole = "AXSecureTextField" }
            }
            _ = await probe.arm()
            let allowed = await probe.permitsUnconfirmed()
            precondition(
                allowed == ["cold", "webCold", "selectableOnly", "alternateAbsent", "timeout"].contains(scenario),
                scenario)
            if scenario == "selectableOnly" {
                attributes.withLock { $0.negative = "explicitReadOnly" }
                let readOnlyAllowed = await probe.permitsUnconfirmed()
                precondition(!readOnlyAllowed)
            }
            attributes.withLock { $0.window = "new" }
            let changed = await probe.permitsUnconfirmed()
            precondition(!changed)
        }
        attributes.withLock { $0 = FieldState(scenario: "alternateAbsent") }
        for scenario in ["readonlySelection", "disabled", "button", "webReadonly", "terminalField"] {
            let p = InsertedRange(
                42, policy: scenario == "webReadonly" ? .safari : scenario == "terminalField" ? .terminal : .standard)
            attributes.withLock { $0 = FieldState(scenario: scenario) }
            _ = await p.arm()
            attributes.withLock { $0.scenario = "timeout" }
            let allowed = await p.permitsUnconfirmed()
            precondition(!allowed, scenario)
        }
        attributes.withLock { $0 = FieldState(scenario: "alternateAbsent") }
        let switched = InsertedRange(42)
        _ = await switched.arm()
        attributes.withLock { $0.negative = "switchBack" }
        let allowedAfterSwitch = await switched.permitsUnconfirmed()
        precondition(!allowedAfterSwitch)
        print("PASS unknown focus, timeout, cross-window, disabled, read-only, foreign, button and password veto")
        for scenario in [
            "alternateOK", "alternateAbsent", "alternateWindow", "alternateBlur", "readonlySelection", "disabled",
            "selectableOnly", "noReplacement", "alternateForeign", "alternateHit",
        ] {
            let probe = InsertedRange(42, extended: scenario == "alternateHit")
            attributes.withLock { $0 = FieldState(scenario: scenario) }
            let pinned = await probe.arm()
            precondition(pinned == (scenario == "alternateOK"), "alternate focus or readonly")
            if pinned {
                let valid = await probe.stillFocused()
                attributes.withLock { $0.field = "other" }
                let moved = await probe.stillFocused()
                precondition(valid && !moved)
            }
        }
        for scenario in ["windowChain", "webEdit", "webCold", "alternateAbsent"] {
            for changed in [false, true] {
                let safari = scenario.hasPrefix("web")
                let probe = InsertedRange(42, extended: safari, policy: safari ? .safari : .standard)
                attributes.withLock {
                    $0 = FieldState(scenario: scenario)
                    $0.negative = "notReady"
                }
                let first = await probe.arm()
                let retry = await probe.retryable
                let explicit = scenario == "windowChain" || scenario == "webEdit"
                precondition(!first && retry == explicit, scenario)
                if !retry { continue }
                attributes.withLock {
                    $0.negative = ""
                    if changed { $0.field = "new-field" }
                }
                let next = await probe.arm()
                precondition(next == !changed, scenario)
            }
        }
        for scenario in ["webReadonly", "webEdit"] {
            let probe = InsertedRange(42, extended: true, policy: .safari)
            attributes.withLock {
                $0 = FieldState(scenario: scenario)
                $0.negative = "notReady"
            }
            let first = await probe.arm()
            let retry = await probe.retryable
            precondition(!first && retry == (scenario == "webEdit"))
            if retry {
                attributes.withLock {
                    $0.negative = ""
                    $0.count = 3
                }
                let stale = await probe.arm()
                precondition(!stale)
            }
        }
        print("PASS late focus requires original explicit editor, not a pointer hit or missing identity")
        print("PASS independent window focus, cross-window, identity, readonly and disabled guard")
        for mode in ["", "blur", "window", "foreign", "disabled", "hidden"] {
            let nested = InsertedRange(42)
            attributes.withLock {
                $0 = FieldState(scenario: "nested")
                $0.negative = mode
            }
            let ready = await nested.arm()
            precondition(ready == mode.isEmpty, "nested focus chain")
            if ready {
                attributes.withLock { $0.field = "other" }
                let changed = await nested.stillFocused()
                precondition(!changed)
            }
        }
        let busyWrapper = InsertedRange(42, extended: true)
        attributes.withLock { $0 = FieldState(negative: "busyWrapper", scenario: "nested") }
        let readyWrapper = await busyWrapper.arm()
        let canRetryWrapper = await busyWrapper.retryable
        precondition(!readyWrapper && !canRetryWrapper, "no unpinned wrapper retry")
        print("PASS nested explicit focus chain checks ownership, identity and protection")
        for changed in [false, true] {
            let pinned = InsertedRange(42)
            attributes.withLock { $0 = FieldState(scenario: "missing", count: nil) }
            let initial = await pinned.arm()
            precondition(!initial)
            attributes.withLock {
                $0.scenario = "alternateAbsent"
                $0.count = 0
            }
            let gap = await pinned.arm()
            let retryGap = await pinned.retryable
            precondition(!gap && retryGap)
            attributes.withLock {
                $0.scenario = "ready"
                if changed { $0.field = "new" }
            }
            let restored = await pinned.arm()
            precondition(restored != changed)
        }
        print("PASS temporary missing reference only retries the original field")
        var bits = [Bool]()
        for scenario in ["webEdit", "webReadonly", "webCold", "terminalPrompt", "terminalField"] {
            attributes.withLock { $0 = FieldState(scenario: scenario) }
            let check = InsertedRange(42, extended: true, policy: scenario.hasPrefix("web") ? .safari : .terminal)
            let pinned = await check.arm()
            let matched = await check.stillFocused()
            if scenario == "webCold" {
                let fallback = await check.permitsUnconfirmed()
                precondition(!pinned && !matched && fallback, "wrapper can send once but never pin via pointer")
            }
            bits.append(pinned && matched)
        }
        print("web editable / readonly / wrapper and terminal area / field", bits)
        precondition(bits == [true, false, false, true, false])
        precondition(
            InputPolicy.match(id: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app")
                == .terminal)
        precondition(InputPolicy.match(id: "com.apple.Terminal", path: "/tmp/Terminal.app") == .standard)
        precondition(InputPolicy.match(id: "other", path: "/System/Applications/Utilities/Terminal.app") == .standard)
        precondition(InputPolicy.match(id: "com.apple.Safari", path: "/Applications/Safari.app") == .safari)
        precondition(InputPolicy.match(id: "com.apple.Safari", path: "/tmp/Safari.app") == .standard)
        precondition(InputPolicy.terminal.canSend("单行 abc") && InputPolicy.standard.canSend("一\n二"))
        for c in ["\n", "\r", "\t", "\u{1B}", "\u{2028}", "\u{0085}"] {
            precondition(!InputPolicy.terminal.canSend("测试" + c))
        }
        for mode in ["protected", "hidden", "blur", "window", "foreign", "selection", "disabled", "role"] {
            attributes.withLock {
                $0 = FieldState(scenario: "terminalPrompt")
                $0.negative = mode
                $0.hidden = mode == "protected"
                $0.writable = mode != "selection"
                if mode == "role" { $0.scenario = "terminalField" }
            }
            let terminal = InsertedRange(42, policy: .terminal)
            let accepted = await terminal.arm()
            precondition(!accepted, mode)
            let fallback = await terminal.permitsUnconfirmed()
            precondition(!fallback, mode)
            let cold = InsertedRange(42, policy: .terminal)
            let coldFallback = await cold.permitsUnconfirmed()
            precondition(!coldFallback, mode)
        }
        do {
            attributes.withLock { $0 = FieldState(scenario: "terminalPrompt") }
            let prompt = InsertedRange(42, policy: .terminal)
            let ready = await prompt.arm()
            precondition(ready)
            attributes.withLock { $0.writable = false }
            let late = await prompt.permitsUnconfirmed()
            precondition(!late)
        }
        for mode in ["blur", "window", "foreign", "disabled", "hidden", "protected"] {
            for after in [false, true] {
                attributes.withLock { $0 = FieldState(scenario: "webEdit") }
                let editable = InsertedRange(42, policy: .safari)
                if after {
                    let pinned = await editable.arm()
                    precondition(pinned)
                }
                attributes.withLock {
                    $0.negative = mode
                    $0.hidden = mode == "protected"
                }
                let ok = after ? await editable.stillFocused() : await editable.arm()
                precondition(!ok, mode)
            }
        }
        for mode in ["blur", "window", "foreign", "disabled", "hidden", "protected"] {
            for after in [false, true] {
                attributes.withLock { $0 = FieldState(scenario: "webEdit") }
                let editable = InsertedRange(42, policy: .standard)
                if after {
                    let pinned = await editable.arm()
                    precondition(pinned)
                }
                attributes.withLock {
                    $0.negative = mode
                    $0.hidden = mode == "protected"
                }
                let ok = after ? await editable.stillFocused() : await editable.arm()
                precondition(!ok, mode)
            }
        }
        attributes.withLock { $0 = FieldState(scenario: "webEdit") }
        let returnCase = InsertedRange(42)
        let readyReturn = await returnCase.arm()
        precondition(readyReturn)
        attributes.withLock { $0.negative = "switchBack" }
        let observed = await returnCase.inspectReturn()
        precondition(observed.0 && !observed.1)
        print("PASS direct Safari focus, window, owner and protection checked twice")
        print("PASS Safari readonly veto, native terminal only, controls and identity negatives")
        for role in ["cold", "windowShell", "noRole"] {
            for negative in ["", "blur"] {
                let ordinary = InsertedRange(42)
                attributes.withLock {
                    $0 = FieldState(scenario: role)
                    $0.negative = negative
                }
                let pinned = await ordinary.arm()
                let early = await ordinary.permitsUnconfirmed()
                attributes.withLock { $0 = FieldState(field: "editor") }
                let allowed = await ordinary.permitsUnconfirmed()
                precondition(!pinned && early && allowed, role)
            }
        }
        let cold = InsertedRange(42, extended: true)
        attributes.withLock { $0 = FieldState(scenario: "cold") }
        let absentRole = await cold.arm()
        let retry = await cold.retryable
        precondition(!absentRole && retry)
        attributes.withLock { $0.scenario = "ready" }
        let recovered = await cold.arm()
        precondition(recovered)
        let swapped = InsertedRange(42, extended: true)
        attributes.withLock { $0 = FieldState(scenario: "cold") }
        _ = await swapped.arm()
        attributes.withLock {
            $0.scenario = "ready"
            $0.field = "other"
        }
        let recoveredShell = await swapped.arm()
        let displaced = await swapped.displaced
        precondition(recoveredShell && !displaced)
        for scenario in ["partial", "value", "replacement", "length", "selection", "both", "sameWindow"] {
            let p = InsertedRange(42, extended: true)
            attributes.withLock {
                $0 = FieldState(scenario: scenario == "value" ? "webReadonly" : "ready")
                $0.count = ["partial", "value"].contains(scenario) ? nil : 3
            }
            let pinned = await p.arm()
            if !pinned {
                let early = await p.permitsUnconfirmed()
                precondition(early)
            }
            attributes.withLock {
                if scenario == "replacement" { $0.field = "new" }
                if ["partial", "length", "both"].contains(scenario) { $0.count = 4 }
                if ["partial", "selection", "both"].contains(scenario) { $0.pos = 1 }
                if scenario == "sameWindow" { $0.negative = "sameWindow" }
            }
            let strict = pinned ? await p.stillFocused() : await p.arm()
            precondition(strict == ["partial", "sameWindow"].contains(scenario), scenario)
            let fallback = await p.permitsUnconfirmed()
            precondition(fallback == !["selection", "both"].contains(scenario), scenario)
            attributes.withLock { $0.negative = "explicitReadOnly" }
            let blocked = await p.permitsUnconfirmed()
            precondition(!blocked)
        }
        print(
            "PASS shell replaced, complete baseline, selected-text replacement, same window, caret and explicit readonly"
        )
        for scenario in [
            "search", "plural", "multiple", "busy", "readOnly", "protected", "password", "missing", "field", "window",
            "count", "caret", "front", "switchSecure", "textOnly", "singleOnly", "conflict", "bothMultiple", "wrapWeb",
            "wrapSearch", "wrapWindow", "wrapBlur",
            "wrapEmpty", "wrapHidden",
        ] {
            let reader = InsertedRange(42)
            attributes.withLock {
                $0 = FieldState()
                $0.scenario = scenario
                $0.plural = ["plural", "multiple"].contains(scenario)
                if ["multiple", "bothMultiple"].contains(scenario) { $0.ranges = 2 }
                if scenario == "missing" || scenario == "field" { $0.count = nil }
                if scenario == "password" { $0.subrole = "AXSecureTextField" }
                $0.hidden = ["protected", "wrapHidden"].contains(scenario)
                $0.writable = scenario != "readOnly"
                $0.busy = scenario == "busy"
            }
            let first = await reader.arm()
            let retry = await reader.retryable
            let restricted = await reader.protectedInput
            if ["password", "protected", "readOnly", "wrapHidden"].contains(scenario) {
                precondition(!first && !retry && restricted == (scenario != "readOnly"))
                continue
            }
            if ["multiple", "bothMultiple", "conflict", "wrapWindow", "wrapBlur", "wrapEmpty"].contains(scenario) {
                precondition(!first && !retry)
                continue
            }
            if ["busy", "missing", "field"].contains(scenario) {
                precondition(!first && retry)
                attributes.withLock {
                    $0.count = 0
                    $0.busy = false
                    if scenario == "field" { $0.field = "other" }
                }
                let second = await reader.arm()
                precondition(second == (scenario != "field"))
                continue
            }
            precondition(first && !retry)
            attributes.withLock {
                if scenario == "window" { $0.window = "other" }
                if scenario == "count" { $0.count = 1 }
                if scenario == "caret" { $0.pos = 1 }
                if scenario == "switchSecure" {
                    $0.field = "secure"
                    $0.hidden = true
                }
                if scenario == "front" { $0.front = false }
            }
            let focused = await reader.stillFocused()
            let blocked = await reader.protectedInput
            precondition(blocked == (scenario == "switchSecure"))
            precondition(
                focused == ["search", "plural", "singleOnly", "textOnly", "wrapWeb", "wrapSearch"].contains(scenario))
            if focused {
                let unchanged = await reader.insertionObserved(3)
                attributes.withLock {
                    $0.pos = 3
                    $0.count = 3
                }
                let response = await reader.insertionObserved(3)
                attributes.withLock { $0.field = "other" }
                let moved = await reader.insertionObserved(3)
                precondition(!unchanged && response && !moved)
            }
        }
        print(
            "PASS explicit focused child, metadata response, mock fields, single and multiple ranges, protected, busy and changed targets"
        )
    }
}
