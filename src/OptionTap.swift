import Cocoa

/// Gate a complete right Option gesture. No characters, key history or cursor locations.
struct OptionTap {
    static let key = 61
    static let preference = "QVRightOptionToggle"
    static let maximumDuration: TimeInterval = 0.7
    static let recordingLimit = 300

    enum Result: String {
        case waiting = "请轻按右 ⌥"
        case down = "已按下，请松开"
        case detected = "右 ⌥ 单击正常"
        case left = "收到左 ⌥"
        case chord = "同时按了其他键"
        case interrupted = "鼠标或前台变化"
        case long = "请轻按后松开"
        case missing = "未收到按下"
        case uncertain = "请检查辅助功能"
    }

    struct Context: Equatable {
        let frontmost: pid_t?
        let clicksAndScrolls: UInt32
        var keyChanges: UInt32 = 0

        @MainActor
        static func current() -> Context {
            func count(_ type: CGEventType) -> UInt32 {
                CGEventSource.counterForEventType(.combinedSessionState, eventType: type)
            }
            return Context(
                frontmost: NSWorkspace.shared.frontmostApplication?.processIdentifier,
                clicksAndScrolls: count(.leftMouseDown) &+ count(.rightMouseDown)
                    &+ count(.otherMouseDown) &+ count(.scrollWheel),
                keyChanges: count(.keyDown) &+ count(.keyUp))
        }
    }

    private var start: (time: TimeInterval, context: Context)?
    private(set) var result: Result = .waiting
    // Advisory only. A shortcut in another app can swallow a release.
    private var otherKeys = 0
    private var blockedUntilRelease = false

    mutating func otherKey(down: Bool, repeatKey: Bool) {
        interrupt()
        if repeatKey { otherKeys = max(1, otherKeys) } else { otherKeys = max(0, otherKeys + (down ? 1 : -1)) }
    }

    mutating func reset() {
        start = nil
        result = .waiting
        blockedUntilRelease = false
    }

    mutating func interrupt() {
        guard start != nil else { return }
        blockedUntilRelease = true
        start = nil
        result = .chord
    }

    private mutating func reject(_ reason: Result) -> Bool {
        start = nil
        result = reason
        return false
    }

    mutating func update(
        code: Int, flags: NSEvent.ModifierFlags, time: TimeInterval, context: Context, mouseDown: Bool,
        stillHeld: () -> Bool? = { nil }
    ) -> Bool {
        guard code == Self.key else {
            interrupt()
            return reject(code == 58 ? .left : .chord)
        }
        let sides = flags.rawValue & UInt(NX_DEVICELALTKEYMASK | NX_DEVICERALTKEYMASK)
        let down = sides == 0 ? flags.contains(.option) : sides & UInt(NX_DEVICERALTKEYMASK) != 0
        if blockedUntilRelease {
            if !down { blockedUntilRelease = false }
            return false
        }
        // Never re-arm after an interrupted chord until this physical press ends.
        blockedUntilRelease = down
        guard !mouseDown, time.isFinite else { return reject(.interrupted) }
        guard flags.intersection([.command, .control, .shift, .function]).isEmpty,
            sides & UInt(NX_DEVICELALTKEYMASK) == 0
        else { return reject(.chord) }
        if down {
            if otherKeys > 0 {
                guard let held = stillHeld() else { return reject(.uncertain) }
                guard !held else { return reject(.chord) }
                otherKeys = 0
            }
            blockedUntilRelease = false
            if start == nil { start = (time, context) }
            result = .down
            return false
        }
        guard let start else {
            if result == .waiting || result == .detected { result = .missing }
            return false
        }
        guard start.context.keyChanges == context.keyChanges else { return reject(.chord) }
        guard start.context == context else { return reject(.interrupted) }
        let elapsed = time - start.time
        // Distinct down/up events can share a timestamp. A release still needs
        // the matching down event in the same uninterrupted context.
        guard elapsed >= 0 && elapsed <= Self.maximumDuration else { return reject(.long) }
        self.start = nil
        result = .detected
        return true
    }
}
