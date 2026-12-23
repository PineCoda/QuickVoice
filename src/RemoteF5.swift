import Carbon.HIToolbox
import Foundation
import IOKit.hid

/// A single physical F5 element. It cannot start or stop a voice session.
@MainActor
final class RemoteF5 {
    static let key: UInt16 = 96
    struct State {
        var generation: UInt64 = 0
        var held = false
        var downs: UInt32 = 0
        var ups: UInt32 = 0
        mutating func edge(_ down: Bool) {
            guard down != held else { return }
            held = down
            if down { downs &+= 1 } else { ups &+= 1 }
        }
    }

    struct Turn {
        let start: State
        let down: UInt32
        let up: UInt32
        // BLE, device callbacks and Quartz counters can straddle the start in
        // either order. Compare each stream against its own initial state.
        let systemHeld: Bool
        var interrupted = false
        var released = false

        // Retain metadata while the three event streams catch up. This never
        // discounts a key. Only credit() can account for the finished gesture.
        func permitsSnapshot(_ now: State?, changes: UInt32) -> Bool {
            guard !interrupted, let now, now.generation == start.generation else { return false }
            return changes <= (systemHeld ? 1 : 2)
                && now.downs &- start.downs <= (start.held ? 0 : 1)
                && now.ups &- start.ups <= 1
        }

        func credit(_ now: State?, downs: UInt32, ups: UInt32) -> UInt32 {
            guard !interrupted, released, let now, now.generation == start.generation, !now.held,
                now.ups == start.ups &+ 1, ups == up &+ 1
            else { return 0 }
            let expected: UInt32 = systemHeld ? 0 : 1
            guard now.downs == start.downs &+ (start.held ? 0 : 1), downs == down &+ expected else { return 0 }
            return expected + 1
        }
    }

    private var device: IOHIDDevice?
    private var state = State()
    var snapshot: State? { device == nil ? nil : state }

    func stop() {
        if let device {
            IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDDeviceRegisterInputValueCallback(device, nil, nil)
            IOHIDDeviceClose(device, 0)
        }
        device = nil
        state = State(generation: state.generation &+ 1)
    }

    func bind(_ identifier: UUID?) {
        stop()
        guard let identifier, IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) == kIOHIDAccessTypeGranted,
            let remote = Self.findRemote(identifier)
        else { return }
        let match = [kIOHIDElementUsagePageKey: 7, kIOHIDElementUsageKey: 62] as CFDictionary
        guard let elements = IOHIDDeviceCopyMatchingElements(remote, match, 0) as? [IOHIDElement],
            !elements.isEmpty,
            elements.allSatisfy({ IOHIDElementGetUsagePage($0) == 7 && IOHIDElementGetUsage($0) == 62 })
        else { return }
        IOHIDDeviceSetInputValueMatching(remote, match)
        guard IOHIDDeviceOpen(remote, 0) == 0 else { return }
        device = remote
        IOHIDDeviceRegisterInputValueCallback(
            remote,
            { context, result, _, value in
                guard let context, result == 0 else { return }
                let element = IOHIDValueGetElement(value)
                guard IOHIDElementGetUsagePage(element) == 7, IOHIDElementGetUsage(element) == 62 else { return }
                let owner = Unmanaged<RemoteF5>.fromOpaque(context).takeUnretainedValue()
                let down = IOHIDValueGetIntegerValue(value) != 0
                let service = IOHIDDeviceGetService(IOHIDElementGetDevice(element))
                MainActor.assumeIsolated {
                    guard let current = owner.device, IOHIDDeviceGetService(current) == service else { return }
                    if IsSecureEventInputEnabled() {
                        owner.state = State(generation: owner.state.generation &+ 1)
                    } else {
                        owner.state.edge(down)
                    }
                }
            }, Unmanaged.passUnretained(self).toOpaque())
        IOHIDDeviceScheduleWithRunLoop(remote, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
    }
    private static func findRemote(_ id: UUID) -> IOHIDDevice? {
        guard let service = IOServiceMatching("IOHIDDevice") else { return nil }
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, service, &it) == 0 else { return nil }
        defer { IOObjectRelease(it) }
        var found = [IOHIDDevice]()
        while true {
            let s = IOIteratorNext(it)
            if s == 0 { break }
            defer { IOObjectRelease(s) }
            func prop(_ k: String) -> String? {
                IORegistryEntryCreateCFProperty(s, k as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
                    as? String
            }
            guard prop("Transport") == "Bluetooth Low Energy", let name = prop("Product")?.lowercased(),
                name.contains("小米") || name.hasPrefix("mi rc") || name.contains("xiaomi") || name.contains("rc003")
                    || name.contains("mi bluetooth remote"),
                let raw = prop("PhysicalDeviceUniqueID"), UUID(uuidString: raw) == id,
                let dev = IOHIDDeviceCreate(kCFAllocatorDefault, s)
            else { continue }
            found.append(dev)
        }
        return found.count == 1 ? found[0] : nil
    }
}
