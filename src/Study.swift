import ApplicationServices
import Cocoa
import Foundation
import Synchronization

// All text positions reported by the Accessibility API are UTF-16 offsets.
struct InsertionAnchor: Sendable {
    let start: Int
    let prefixAndSuffix: Int
    let inserted: Int
    init?(selection: CFRange, total: Int, inserted: Int) {
        guard total >= 0, total <= 10_000_000, selection.location >= 0, selection.length >= 0,
            selection.location <= total, selection.length <= total - selection.location,
            selection.length <= 512, (2...512).contains(inserted)
        else { return nil }
        self.start = selection.location
        self.prefixAndSuffix = total - selection.length
        self.inserted = inserted
    }
    func region(total: Int, caret: CFRange, verified: Bool) -> CFRange? {
        guard total >= prefixAndSuffix, total <= 10_000_536 else { return nil }
        let n = total - prefixAndSuffix
        guard n > 0, abs(n - inserted) <= 24, caret.location >= start, caret.length >= 0,
            caret.location <= start + n, caret.length <= start + n - caret.location
        else { return nil }
        // Length changes elsewhere must not extend the read into unrelated suffix text.
        if verified && prefixAndSuffix > start && n > inserted { return nil }
        if !verified && (n != inserted || caret.location != start + n || caret.length != 0) { return nil }
        return CFRange(location: start, length: n)
    }
}

// All AX round trips run away from the recording, paste and HUD paths. Never
// request AXValue, scan a document or fall back to copying the whole field.
struct InitialSelection {
    enum State { case missing, ready, changed }
    private var position: CFRange?
    private var total: Int?

    func selectionMoved(_ selection: CFRange?) -> Bool {
        guard let position, let selection else { return false }
        return position.location != selection.location || position.length != selection.length
    }

    mutating func observe(_ selection: CFRange?, _ count: Int?) -> State {
        if let count, count < 0 { return .changed }
        if let selection {
            guard selection.location >= 0, selection.length >= 0 else { return .changed }
            if let count, selection.location > count || selection.length > count - selection.location {
                return .changed
            }
        }
        // Partial observations are not a baseline, even if their union looks complete.
        if position == nil {
            guard let selection, let count else { return .missing }
            position = selection
            total = count
            return .ready
        }
        if let position, let selection,
            position.location != selection.location || position.length != selection.length
        {
            return .changed
        }
        if let total, let count, total != count { return .changed }
        return selection != nil && count != nil ? .ready : .missing
    }
}

/// Native exceptions never enable another process's accessibility flags.
enum InputPolicy: Sendable {
    case standard, safari, terminal
    static func match(id: String?, path: String?) -> Self {
        switch (id, path) {
        case ("com.apple.Safari", "/Applications/Safari.app"),
            ("com.apple.Safari", "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app"),
            ("com.apple.Safari", "/System/Applications/Safari.app"):
            return .safari
        case ("com.apple.Terminal", "/System/Applications/Utilities/Terminal.app"): return .terminal
        default: return .standard
        }
    }

    func canSend(_ text: String) -> Bool {
        self != .terminal || text.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }
}

enum FocusFailure: Sendable { case missing, editing, metadata, none }

// AX can announce the same window when the accessibility tree first appears.
// Remember only a verified change, even if focus subsequently comes back.
private final class WindowWatch {
    private final class Target: @unchecked Sendable {
        let window: AXUIElement
        let application: AXUIElement
        let moved = Mutex(false)
        init(_ app: AXUIElement, _ window: AXUIElement) {
            self.application = app
            self.window = window
        }
        func check(_ notification: AXUIElement) {
            // A window reference supplied with the event survives a rapid return
            // to the original window. Otherwise ask the application again.
            var value: CFTypeRef?
            if !CFEqual(notification, application) {
                AXUIElementSetMessagingTimeout(notification, 0.08)
                if AXUIElementCopyAttributeValue(notification, "AXRole" as CFString, &value) == .success,
                    value as? String == "AXWindow"
                {
                    if !CFEqual(notification, window) { moved.withLock { $0 = true } }
                    return
                }
            }
            guard AXUIElementCopyAttributeValue(application, "AXFocusedWindow" as CFString, &value) == .success,
                let value, CFGetTypeID(value) == AXUIElementGetTypeID(), !CFEqual(window, value)
            else { return }
            moved.withLock { $0 = true }
        }
    }
    private struct Event: @unchecked Sendable { let element: AXUIElement }
    private let observer: AXObserver
    private let target: Target
    private var source: CFRunLoopSource { AXObserverGetRunLoopSource(observer) }
    var changed: Bool { target.moved.withLock { $0 } }

    init?(_ pid: pid_t, _ app: AXUIElement, _ window: AXUIElement) {
        let target = Target(app, window)
        var result: AXObserver?
        guard
            AXObserverCreate(
                pid,
                { _, app, _, ref in
                    guard let ref else { return }
                    let target = Unmanaged<Target>.fromOpaque(ref).takeUnretainedValue()
                    let event = Event(element: app)
                    DispatchQueue.global(qos: .userInitiated).async { target.check(event.element) }
                }, &result) == .success, let result,
            AXObserverAddNotification(
                result, app, kAXFocusedWindowChangedNotification as CFString,
                Unmanaged.passUnretained(target).toOpaque()) == .success
        else { return nil }
        self.target = target
        observer = result
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
    }
    deinit {
        CFRunLoopSourceInvalidate(source)
        // Keep the refcon alive until any in-flight main-loop callback has returned.
        DispatchQueue.main.async { [target] in withExtendedLifetime(target) {} }
    }
}

private actor InsertedRange {
    private var watch: WindowWatch?
    private var triedWatch = false
    let policy: InputPolicy
    private(set) var failure = FocusFailure.missing
    private var initial = InitialSelection()
    private var needsOwnershipCheck = false
    private(set) var displaced = false
    private var veto = false
    private(set) var protectedInput = false
    let pid: pid_t
    private var app: AXUIElement?
    private var field: AXUIElement?
    private var window: AXUIElement?
    // A control may expose its owner even if AXFocusedWindow is unavailable.
    // Use it only to detect contradictions, never to select an input target.
    private var reportedOwner: AXUIElement?
    private var selection = CFRange()
    private var count = 0
    private var anchor: InsertionAnchor?
    private var seenInterior = false
    private var selectedWhole = false
    private var shrank = false
    private var changedAtEnd: String?

    private let extended: Bool
    init(_ pid: pid_t, extended: Bool = false, policy: InputPolicy = .standard) {
        self.policy = policy
        self.pid = pid
        self.extended = extended
    }

    private func attr(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }
    private func element(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        guard let ref = attr(e, name), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }
    private func caret(_ field: AXUIElement) -> CFRange? {
        // A primary range may hide additional cursors. Never select just the first one.
        let invalid = CFRange(location: -1, length: 0)
        func decode(_ ref: CFTypeRef) -> CFRange? {
            var range = CFRange()
            guard CFGetTypeID(ref) == AXValueGetTypeID(),
                AXValueGetValue(ref as! AXValue, .cfRange, &range)
            else { return nil }
            return range
        }
        var one: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(field, "AXSelectedTextRange" as CFString, &one)
        guard status == .success || status == .attributeUnsupported || status == .noValue else { return nil }
        let single = one.flatMap(decode)
        if status == .success && single == nil { return invalid }
        var many: CFTypeRef?
        let alternate = AXUIElementCopyAttributeValue(field, "AXSelectedTextRanges" as CFString, &many)
        if alternate == .attributeUnsupported || alternate == .noValue { return single }
        guard alternate == .success else { return nil }
        guard let ranges = many as? [AnyObject], ranges.count == 1, let only = decode(ranges[0]) else { return invalid }
        if let single, single.location != only.location || single.length != only.length { return invalid }
        return only
    }
    private static let containers: [String?] = ["AXGroup", "AXWebArea", "AXScrollArea", "AXButton"]

    private func checkOwnership(_ item: AXUIElement, window: AXUIElement?) {
        var owner: pid_t = 0
        if AXUIElementGetPid(item, &owner) == .success && owner != pid { displaced = true }
        guard let other = element(item, "AXWindow") else { return }
        if let expected = window ?? reportedOwner {
            if !CFEqual(expected, other) { displaced = true }
        } else {
            reportedOwner = other
        }
    }

    // A focused child cannot override explicit restrictions on its container.
    private func permitsContainer(_ item: AXUIElement, role: String?) -> Bool {
        let sub = attr(item, "AXSubrole") as? String
        if sub == "AXSecureTextField" { protectedInput = true }
        if role == "AXButton" && sub != "AXSearchField" { veto = true }
        if attr(item, "AXReadOnly") as? Bool == true { veto = true }
        return unprotected(item) && allowsEditing(item) && !protectedInput && !veto && !displaced
    }

    private func focusedField(_ app: AXUIElement, window: AXUIElement) -> (AXUIElement, String?)? {
        guard let root = element(app, "AXFocusedUIElement") else {
            return alternateFocus(window: window)
        }
        AXUIElementSetMessagingTimeout(root, 0.08)
        let role = attr(root, "AXRole") as? String
        guard Self.containers.contains(role) else {
            return verified(root, window: window, knownRole: role, direct: true)
        }
        // Only follow an explicit focus reference. Never pick a nearby editable descendant.
        checkOwnership(root, window: window)
        guard permitsContainer(root, role: role) else { return nil }
        guard let child = element(root, "AXFocusedUIElement"), !CFEqual(root, child) else {
            if role == "AXButton" { veto = true }
            return role != "AXButton" ? alternateFocus(window: window) : nil
        }
        return focusedDescendant(child, window: window)
    }

    // Follow at most one more explicit reference. Never enumerate children.
    private func focusedDescendant(_ child: AXUIElement, window: AXUIElement) -> (AXUIElement, String?)? {
        guard let result = verified(child, window: window) else { return nil }
        guard Self.containers.contains(result.1) else { return result }
        guard permitsContainer(child, role: result.1), !Task.isCancelled,
            let editor = element(child, "AXFocusedUIElement"), !CFEqual(child, editor)
        else { return nil }
        return verified(editor, window: window)
    }

    private func alternateFocus(window: AXUIElement) -> (AXUIElement, String?)? {
        AXUIElementSetMessagingTimeout(window, 0.08)
        if let direct = element(window, "AXFocusedUIElement") {
            AXUIElementSetMessagingTimeout(direct, 0.08)
            let role = attr(direct, "AXRole") as? String
            if !Self.containers.contains(role) {
                return verified(direct, window: window)
            }
            checkOwnership(direct, window: window)
            guard permitsContainer(direct, role: role) else { return nil }
            // Some windows expose the focused editor only through their own wrapper.
            if let child = element(direct, "AXFocusedUIElement"), !CFEqual(child, direct) {
                return focusedDescendant(child, window: window)
            }
            if role == "AXButton" {
                veto = true
                return nil
            }
        } else if let field, self.app == nil, !Task.isCancelled {
            // During a retry only, a still-focused pinned editor can survive a gap
            // in both focus references. Wait for the reference to return before use.
            if let (_, role) = verified(field, window: window, explicit: false), safe(field, role: role) {
                let pos = caret(field)
                let state = initial.observe(pos, attr(field, "AXNumberOfCharacters") as? Int)
                if state == .changed { return nil }
                retryable = !displaced && (policy != .terminal || (pos?.length ?? 0) == 0)
            } else {
                retryable = false
            }
            return nil
        }
        return nil
    }

    private func verified(
        _ child: AXUIElement, window: AXUIElement, knownRole: String? = nil, direct: Bool = false, explicit: Bool = true
    )
        -> (
            AXUIElement, String?
        )?
    {
        AXUIElementSetMessagingTimeout(child, 0.08)
        var ownerPID: pid_t = 0
        guard AXUIElementGetPid(child, &ownerPID) == .success else { return nil }
        guard ownerPID == pid else {
            if explicit { displaced = true }
            return nil
        }
        // A cold app can expose an unfocused shell before its editor exists.
        let shell = direct && (knownRole == nil || knownRole == "AXWindow" || knownRole == "AXUnknown")
        let focused = shell ? nil : attr(child, "AXFocused") as? Bool
        let owner = element(child, "AXWindow")
        guard focused != false, owner.map({ CFEqual($0, window) }) != false else {
            if explicit { displaced = true }
            return nil
        }
        // A direct focus reference may omit attributes. Explicit contradictions always win.
        if shell || (policy == .standard && direct && !needsOwnershipCheck) { return (child, knownRole) }
        guard focused == true, owner != nil else {
            // Pin only an explicit focus reference, never a pointer hit. A later
            // snapshot must prove focus and ownership on this exact object.
            if explicit, self.app == nil, self.field.map({ CFEqual($0, child) }) != false {
                let role = knownRole ?? (attr(child, "AXRole") as? String)
                guard safe(child, role: role) else {
                    retryable = false
                    return nil
                }
                let position = caret(child)
                if policy == .terminal, let position, position.length != 0 {
                    veto = true
                    return nil
                }
                guard initial.observe(position, attr(child, "AXNumberOfCharacters") as? Int) != .changed else {
                    return nil
                }
                needsOwnershipCheck = true
                self.field = child
                retryable = true
            }
            return nil
        }
        return (child, knownRole ?? (attr(child, "AXRole") as? String))
    }

    private func allowsEditing(_ field: AXUIElement) -> Bool {
        for name in ["AXEnabled", "AXEditable"] {
            var flag: CFTypeRef?
            let result = AXUIElementCopyAttributeValue(field, name as CFString, &flag)
            if result == .attributeUnsupported || result == .noValue { continue }
            if result == .cannotComplete { retryable = true }
            if result == .success && flag as? Bool == false { veto = true }
            guard result == .success, flag as? Bool == true else { return false }
        }
        return true
    }

    private func safe(_ field: AXUIElement, role: String?) -> Bool {
        if extended && (role == nil || role == "AXUnknown") { retryable = true }
        if role == "AXSecureTextField" { protectedInput = true }
        if role == "AXButton" { veto = true }
        guard role == "AXTextArea" || role == "AXTextField" else { return false }
        var sub: CFTypeRef?
        let subResult = AXUIElementCopyAttributeValue(field, "AXSubrole" as CFString, &sub)
        if subResult == .success {
            if sub as? String == "AXSecureTextField" { protectedInput = true }
            guard let role = sub as? String, ["AXSearchField", "AXStandardTextField"].contains(role) else {
                return false
            }
        } else if subResult != .attributeUnsupported && subResult != .noValue {
            retryable = subResult == .cannotComplete
            return false
        }
        guard unprotected(field), allowsEditing(field) else { return false }
        if attr(field, "AXReadOnly") as? Bool == true {
            veto = true
            return false
        }
        if policy == .terminal && role != "AXTextArea" {
            veto = true
            return false
        }
        var writable = DarwinBoolean(false)
        var status = AXUIElementIsAttributeSettable(field, "AXSelectedTextRange" as CFString, &writable)
        if policy == .terminal {
            // Terminal's buffer is read-only through AX. Only a live focused, selectable
            // native terminal area is eligible for the normal single paste event.
            if status == .cannotComplete { retryable = true }
            return status == .success && writable.boolValue
        }
        if status == .attributeUnsupported {
            // Ask about capability only. Never fetch the selected text.
            status = AXUIElementIsAttributeSettable(field, "AXSelectedText" as CFString, &writable)
        }
        if status == .cannotComplete { retryable = true }
        guard status == .success && writable.boolValue else { return false }
        // A selectable document can still be read-only. Ask about the ability
        // to edit, never the value. A read-only value requires explicit replacement support.
        var value = DarwinBoolean(false)
        let valueStatus = AXUIElementIsAttributeSettable(field, "AXValue" as CFString, &value)
        if valueStatus == .cannotComplete {
            retryable = true
            return false
        }
        // WebKit exposes selected-text replacement even on readonly HTML textareas.
        if policy == .safari {
            if valueStatus == .success && !value.boolValue { veto = true }
            return valueStatus == .success && value.boolValue
        }
        if valueStatus == .success && !value.boolValue {
            var selected = DarwinBoolean(false)
            let selection = AXUIElementIsAttributeSettable(field, "AXSelectedText" as CFString, &selected)
            if selection == .cannotComplete {
                retryable = true
                return false
            }
            guard selection == .success, selected.boolValue else { return false }
        }
        return true
    }
    private func unprotected(_ field: AXUIElement) -> Bool {
        var protected: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(field, "AXProtectedContent" as CFString, &protected)
        if result == .success {
            guard protected as? Bool == false else {
                if protected as? Bool == true { protectedInput = true }
                return false
            }
        } else if result != .attributeUnsupported && result != .noValue {
            retryable = result == .cannotComplete && self.field != nil
            return false
        }
        return true
    }
    private(set) var retryable = false

    // A search button must explicitly reference a focused, editable child.
    // Accept a late first editor, but never substitute a different pinned one.
    private func searchEditor(_ item: AXUIElement, window: AXUIElement?) -> Bool {
        if policy == .terminal && (field == nil || window == nil) { return false }
        guard let child = element(item, "AXFocusedUIElement"), !CFEqual(item, child),
            field.map({ CFEqual($0, child) }) != false
        else { return false }
        if let window {
            guard let (_, role) = verified(child, window: window, explicit: false) else { return false }
            return safe(child, role: role)
        }
        AXUIElementSetMessagingTimeout(child, 0.08)
        var owner: pid_t = 0
        guard AXUIElementGetPid(child, &owner) == .success, owner == pid,
            attr(child, "AXFocused") as? Bool == true
        else { return false }
        return safe(child, role: attr(child, "AXRole") as? String)
    }

    // An unresolved AX reference can authorize one event, never a correction sample.
    // Keep contrary evidence across retries, including a transient secure field.
    private func inspect(_ item: AXUIElement, currentWindow: AXUIElement?) -> Bool {
        AXUIElementSetMessagingTimeout(item, 0.08)
        let role = attr(item, "AXRole") as? String
        let sub = attr(item, "AXSubrole") as? String
        if role == "AXSecureTextField" || sub == "AXSecureTextField"
            || attr(item, "AXProtectedContent") as? Bool == true
        {
            protectedInput = true
        }
        if role == "AXButton" && (sub != "AXSearchField" || !searchEditor(item, window: currentWindow ?? window)) {
            veto = true
        }
        if attr(item, "AXEnabled") as? Bool == false
            || attr(item, "AXEditable") as? Bool == false || attr(item, "AXReadOnly") as? Bool == true
        {
            veto = true
        }
        checkOwnership(item, window: currentWindow ?? window)
        guard role == "AXTextField" || role == "AXTextArea" else {
            // Preserve the existing Terminal fallback for a known window.
            return currentWindow != nil && field == nil && role != "AXWindow"
        }
        if policy == .terminal && role != "AXTextArea" { veto = true }
        if attr(item, "AXFocused") as? Bool == false { displaced = true }
        var writable = DarwinBoolean(false)
        if policy == .safari, AXUIElementIsAttributeSettable(item, "AXValue" as CFString, &writable) == .success,
            !writable.boolValue
        {
            veto = true
        }
        let pos = caret(item)
        if policy == .terminal, let pos, pos.length != 0 { veto = true }
        if let field, CFEqual(field, item), initial.selectionMoved(pos) { displaced = true }
        if let pos, pos.location < 0 || pos.length < 0 { veto = true }
        return true
    }

    func permitsUnconfirmed() -> Bool {
        guard !Task.isCancelled, AXIsProcessTrusted() else { return false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.08)
        if let active = element(system, "AXFocusedApplication") {
            var actual: pid_t = 0
            if AXUIElementGetPid(active, &actual) == .success && actual != pid { displaced = true }
        }
        let target = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(target, 0.08)
        if attr(target, "AXFrontmost") as? Bool == false { displaced = true }
        let current = element(target, "AXFocusedWindow")
        if let current {
            AXUIElementSetMessagingTimeout(current, 0.08)
            if let window, !CFEqual(window, current) { displaced = true }
            if window == nil { rememberWindow(current, app: target) }
        }
        let knownWindow = current ?? window
        // Only Terminal requires positive target evidence. Elsewhere an AX gap
        // is neutral. The final interaction and clipboard checks still apply.
        var targetAllowed = policy != .terminal
        var visited: [AXUIElement] = []
        for root in [target, current].compactMap({ $0 }) {
            var node = root
            for _ in 0..<4 {
                guard !Task.isCancelled, let next = element(node, "AXFocusedUIElement"),
                    !visited.contains(where: { CFEqual($0, next) })
                else { break }
                visited.append(next)
                // Inspect every branch even after finding a candidate. A later veto wins.
                let candidate = inspect(next, currentWindow: current)
                if policy == .terminal && candidate && !CFEqual(next, target)
                    && knownWindow.map({ !CFEqual(next, $0) }) != false
                {
                    targetAllowed = true
                }
                node = next
            }
        }
        if watch?.changed == true { displaced = true }
        return targetAllowed && !veto && !displaced && !protectedInput && !Task.isCancelled
    }

    private func rememberWindow(_ window: AXUIElement, app: AXUIElement) {
        if let reportedOwner, !CFEqual(reportedOwner, window) { displaced = true }
        self.window = window
        if !triedWatch {
            triedWatch = true
            watch = WindowWatch(pid, app, window)
        }
    }

    func arm() -> Bool {
        retryable = false
        failure = .missing
        guard AXIsProcessTrusted(), !Task.isCancelled else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard attr(app, "AXFrontmost") as? Bool == true,
            let window = element(app, "AXFocusedWindow")
        else { return false }
        if let original = self.window, !CFEqual(original, window) {
            displaced = true
            return false
        }
        rememberWindow(window, app: app)
        guard let (field, role) = focusedField(app, window: window) else {
            if self.field == nil { retryable = false }
            return false
        }
        failure = .editing
        guard safe(field, role: role) else { return false }
        // Object replacement precludes verified insertion and learning, but may
        // still qualify for the single event with an unchanged user context.
        if let original = self.field, !CFEqual(original, field) {
            retryable = false
            return false
        }
        self.field = field
        failure = .metadata
        let position = caret(field)
        if policy == .terminal, let position, position.length != 0 {
            veto = true
            return false
        }
        let n = attr(field, "AXNumberOfCharacters") as? Int
        let state = initial.observe(position, n)
        if state == .changed { return false }
        retryable = state == .missing
        guard state == .ready, let position, let n else { return false }
        failure = .none
        self.app = app
        self.selection = position
        self.count = n
        return true
    }

    private func matches() -> Bool {
        if watch?.changed == true {
            displaced = true
            return false
        }
        guard let app, let field, let window, attr(app, "AXFrontmost") as? Bool == true,
            let w = element(app, "AXFocusedWindow")
        else { return false }
        if !CFEqual(w, window) { displaced = true }
        guard let (f, role) = focusedField(app, window: w) else { return false }
        // Check for a switch into a password field even when the identity comparison will fail.
        return safe(f, role: role) && CFEqual(f, field) && !displaced && !veto && !protectedInput
    }

    func stillFocused() -> Bool {
        guard let field, matches(), let pos = caret(field) else { return false }
        if watch?.changed == true { displaced = true }
        let n = attr(field, "AXNumberOfCharacters") as? Int
        if initial.selectionMoved(pos) { displaced = true }
        if initial.observe(pos, n) == .changed { return false }
        return !displaced && n == count
    }

    func insertionObserved(_ units: Int) -> Bool {
        guard !Task.isCancelled, (1...1_000_000).contains(units), count <= 10_000_000,
            let field, matches(), let pos = caret(field), pos.length == 0,
            pos.location == selection.location + units,
            let total = attr(field, "AXNumberOfCharacters") as? Int
        else { return false }
        return total == count - selection.length + units
    }

    private func text(_ field: AXUIElement, range: CFRange) -> String? {
        var copy = range
        guard let parameter = AXValueCreate(.cfRange, &copy) else { return nil }
        var value: CFTypeRef?
        guard
            AXUIElementCopyParameterizedAttributeValue(field, "AXStringForRange" as CFString, parameter, &value)
                == .success,
            let s = value as? String, s.utf16.count == range.length
        else { return nil }
        return s
    }

    enum Sample: Sendable, Equatable {
        case stop, waiting, verified
        case edit(TermEdit)
    }

    func check(_ original: String) -> Sample {
        guard !Task.isCancelled, matches(), let field, let pos = caret(field),
            let total = attr(field, "AXNumberOfCharacters") as? Int
        else { return .stop }
        if anchor == nil {
            guard let a = InsertionAnchor(selection: selection, total: count, inserted: original.utf16.count) else {
                return .stop
            }
            guard let range = a.region(total: total, caret: pos, verified: false) else { return .waiting }
            guard text(field, range: range) == original else { return .stop }
            anchor = a
            return .verified
        }
        guard let a = anchor, let range = a.region(total: total, caret: pos, verified: true) else { return .stop }
        if pos.location < a.start + range.length { seenInterior = true }
        if pos.location == a.start && pos.length == a.inserted { selectedWhole = true }
        if pos.length > 0 { return .verified }
        // Ordinary typing past the end must never grow the observed region.
        if pos.location == a.start + range.length && range.length > a.inserted && (!shrank || selectedWhole) {
            return .stop
        }
        if range.length < a.inserted { shrank = true }
        guard seenInterior || shrank else { return .verified }
        guard !Task.isCancelled, let current = text(field, range: range), !TermEdit.sensitive(current) else {
            return .stop
        }
        if current == original {
            selectedWhole = false
            shrank = false
            changedAtEnd = nil
            return .verified
        }
        if let previous = changedAtEnd, current != previous && current.hasPrefix(previous) { return .stop }
        guard let pair = TermEdit.between(original, current, selectedWhole: selectedWhole) else { return .verified }
        let cursor = pos.location - a.start
        let before = current as NSString
        let matches = before.range(
            of: pair.target, options: .backwards,
            range: NSRange(location: 0, length: min(range.length, cursor + pair.target.utf16.count)))
        guard matches.location != NSNotFound, cursor >= matches.location,
            cursor <= matches.location + matches.length
        else { return .verified }
        if pos.location == a.start + range.length { changedAtEnd = current }
        return .edit(pair)
    }
}

@MainActor
struct FocusRecovery {
    var extended = false
    var policy = InputPolicy.standard
    var initialValid: () -> Bool = { true }
    var delays: [Int] {
        extended ? [20, 40, 80, 100, 160, 250, 300, 350, 400, 400, 400, 350] : [20, 40, 80, 100]
    }
    let valid: () -> Bool
    let prepare: () -> Void
}

@MainActor
final class CorrectionMonitor {
    private var probe: InsertedRange?
    private var recovering = false
    private(set) var failure = FocusFailure.missing
    private(set) var uncertainTarget = false
    private(set) var changedTarget = false
    private(set) var neededRetry = false
    private(set) var protectedInput = false
    private var primed: Task<Bool, Never>?
    private var task: Task<Void, Never>?
    var enabled = UserDefaults.standard.bool(forKey: "QVStudyEnabled")
    var onChange: ((PersonalLexicon.Event) -> Void)?
    func stop() {
        primed?.cancel()
        primed = nil
        recovering = false
        failure = .missing
        uncertainTarget = false
        changedTarget = false
        neededRetry = false
        protectedInput = false
        stopObserving()
        probe = nil
    }
    func stopObserving() {
        task?.cancel()
        task = nil
    }
    func arm(pid: pid_t?, recovery: FocusRecovery? = nil) {
        stop()
        // Keep the target metadata check even when all post-paste learning is off.
        guard let pid, pid > 0, pid != getpid() else { return }
        let reader = InsertedRange(pid, extended: recovery?.extended == true, policy: recovery?.policy ?? .standard)
        probe = reader
        primed = Task { [weak self] in
            let ready = await reader.arm()
            if !ready { _ = await reader.permitsUnconfirmed() }
            guard let self, self.probe === reader, !Task.isCancelled else { return false }
            guard let recovery else { return ready }
            if !recovery.initialValid() {
                self.changedTarget = true
                self.uncertainTarget = true
                return false
            }
            if ready {
                self.failure = .none
                return true
            }
            let canRetry = await reader.retryable
            let reason = await reader.failure
            guard !Task.isCancelled, self.probe === reader else { return false }
            self.failure = reason
            if recovery.extended || recovery.policy != .standard { self.uncertainTarget = true }
            guard canRetry else { return false }
            self.neededRetry = true
            // While the initial target is unresolved it may already have become a secure field.
            self.uncertainTarget = true
            guard recovery.valid() else { return false }
            self.recovering = true
            defer { if self.probe === reader { self.recovering = false } }
            recovery.prepare()
            for delay in recovery.delays {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, recovery.valid() else { return false }
                let recovered = await reader.arm()
                if !recovered, await !reader.retryable { _ = await reader.permitsUnconfirmed() }
                if recovered {
                    guard !Task.isCancelled, self.probe === reader, recovery.valid() else { return false }
                    self.failure = .none
                    self.uncertainTarget = false
                    return true
                }
                let latest = await reader.failure
                guard !Task.isCancelled, self.probe === reader else { return false }
                self.failure = latest
                if await !reader.retryable {
                    let changed = await reader.displaced
                    if self.probe === reader && changed { self.changedTarget = true }
                    return false
                }
            }
            if !recovery.extended && recovery.policy == .standard && self.probe === reader && recovery.valid() {
                self.uncertainTarget = false
            }
            return false
        }
    }
    func stillFocused() async -> Bool {
        guard !recovering, let probe, let primed else { return false }
        let ready = await primed.value
        if ready {
            if await probe.stillFocused(), self.probe === probe { return true }
            if self.probe === probe {
                uncertainTarget = true
                changedTarget = await probe.displaced
            }
        }
        let blocked = await probe.protectedInput
        if self.probe === probe { protectedInput = blocked }
        return false
    }
    func unconfirmedAllowed() async -> Bool {
        guard let probe else { return false }
        let permitted = await probe.permitsUnconfirmed()
        let protectedField = await probe.protectedInput
        let moved = await probe.displaced
        guard self.probe === probe, !Task.isCancelled else { return false }
        protectedInput = protectedField
        changedTarget = changedTarget || moved
        return permitted && !changedTarget
    }
    // A matching movement is evidence of a response, not proof of the text.
    func deliveryCheck(units: Int) -> (@Sendable () async -> Bool)? {
        guard let reader = probe else { return nil }
        return { await reader.insertionObserved(units) }
    }

    func pasted(_ original: String, restore: Bool) {
        // Never sample terminal output, including when the user has enabled learning.
        guard enabled, let reader = probe, reader.policy != .terminal, let primed,
            (2...512).contains(original.utf16.count),
            !TermEdit.sensitive(original)
        else {
            stop()
            return
        }
        let id = UUID()
        let begin = ContinuousClock.now
        let initialGeneration = NSPasteboard.general.changeCount
        task = Task { [weak self] in
            guard await primed.value, !Task.isCancelled else { return }
            var confirmed = false
            var previous: TermEdit?
            var since = begin
            var expected = initialGeneration
            while !Task.isCancelled && begin.duration(to: .now) < .seconds(24) {
                try? await Task.sleep(for: .milliseconds(confirmed ? 170 : 75))
                guard !Task.isCancelled, self?.enabled == true else { return }
                let generation = NSPasteboard.general.changeCount
                if generation != expected {
                    // Only QuickVoice's own delayed clipboard restoration is exempt.
                    guard restore, PasteHelper.restoredGeneration == generation,
                        begin.duration(to: .now) < .seconds(1)
                    else { return }
                    expected = generation
                }
                let sample = await reader.check(original)
                guard !Task.isCancelled else { return }
                switch sample {
                case .stop: return
                case .waiting:
                    if begin.duration(to: .now) > .milliseconds(900) { return }
                case .verified:
                    confirmed = true
                    previous = nil
                case .edit(let pair):
                    if previous != pair {
                        previous = pair
                        since = .now
                        continue
                    }
                    guard since.duration(to: .now) >= .milliseconds(1200) else { continue }
                    guard !Task.isCancelled, self?.enabled == true, NSPasteboard.general.changeCount == expected else {
                        return
                    }
                    guard !VocabStore.load().manualConflict(pair) else { return }
                    let event = PersonalLexicon.shared.record(pair, session: id)
                    self?.onChange?(event)
                    return
                }
            }
        }
    }
}
