import AVFoundation
import CoreAudio

// MARK: - Local device selection; never change the user's default input.

enum Microphones {
    struct Device: Sendable {
        let name: String
        let uid: String
    }

    static func resolve(name: String, uid: String, devices: [Device]) -> String? {
        if !uid.isEmpty { return devices.first { $0.uid == uid }?.uid }
        let matches = devices.filter { $0.name == name }
        return matches.count == 1 ? matches[0].uid : nil
    }

    // Resolve once per keyboard turn. Never let an in-flight queue follow a new default.
    static func defaultUID() -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
            id != kAudioObjectUnknown
        else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout.size(ofValue: uid))
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &uid) == noErr,
            let value = uid?.takeRetainedValue() as String?, !value.isEmpty
        else { return nil }
        return value
    }

    // Missing name or an enumeration failure is not evidence that a device was removed.
    static func connected(_ uid: String) -> Bool? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var id = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: id))
        let value = uid as CFString
        var ref = Unmanaged.passUnretained(value)
        let length = UInt32(MemoryLayout.size(ofValue: ref))
        let status = withExtendedLifetime(value) {
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, length, &ref, &size, &id)
        }
        guard status == noErr else { return nil }
        return id != kAudioObjectUnknown
    }

    static func inputDevices() -> [Device] {
        var propAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &size) == noErr
        else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var ids = [AudioDeviceID](repeating: 0, count: count)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &propAddr, 0, nil, &size, &ids) == noErr
        else {
            return []
        }
        var result: [Device] = []
        for id in ids {
            var chAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreamConfiguration,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain
            )
            var chSize: UInt32 = 0
            if AudioObjectGetPropertyDataSize(id, &chAddr, 0, nil, &chSize) == noErr && chSize > 0 {
                let rawPtr = UnsafeMutableRawPointer.allocate(
                    byteCount: Int(chSize), alignment: MemoryLayout<AudioBufferList>.alignment)
                defer { rawPtr.deallocate() }
                if AudioObjectGetPropertyData(id, &chAddr, 0, nil, &chSize, rawPtr) == noErr {
                    let list = rawPtr.assumingMemoryBound(to: AudioBufferList.self).pointee
                    if list.mNumberBuffers == 0 { continue }
                }
            } else {
                continue
            }
            func stringProperty(_ selector: AudioObjectPropertySelector) -> String? {
                var addr = AudioObjectPropertyAddress(
                    mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                    mElement: kAudioObjectPropertyElementMain)
                var value: Unmanaged<CFString>?
                var length = UInt32(MemoryLayout.size(ofValue: value))
                guard AudioObjectGetPropertyData(id, &addr, 0, nil, &length, &value) == noErr else { return nil }
                return value?.takeRetainedValue() as String?
            }
            if let name = stringProperty(kAudioObjectPropertyName),
                let uid = stringProperty(kAudioDevicePropertyDeviceUID), !uid.isEmpty
            {
                result.append(Device(name: name, uid: uid))
            }
        }
        return result
    }
}

/// Notifications carry no route state. Always re-read the current devices on the main queue.
@MainActor
final class InputDeviceObserver {
    private let system = AudioObjectID(kAudioObjectSystemObject)
    private var addresses: [AudioObjectPropertyAddress] = []
    private var listener: AudioObjectPropertyListenerBlock?

    func start(_ changed: @escaping @MainActor @Sendable () -> Void) {
        stop()
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { changed() }
        }
        listener = block
        for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDevices] {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            if AudioObjectAddPropertyListenerBlock(system, &address, .main, block) == noErr {
                addresses.append(address)
            } else {
                QVLogger.log("Microphone change listener unavailable")
            }
        }
    }

    func stop() {
        guard let listener else { return }
        for var address in addresses {
            AudioObjectRemovePropertyListenerBlock(system, &address, .main, listener)
        }
        addresses.removeAll()
        self.listener = nil
    }
}

extension AppDelegate {
    func inputDevicesChanged(recheck: Bool = true) {
        refreshSettings()
        guard recording == .keyboard, !turn.micDisconnected, let uid = turn.micUID else { return }
        guard let connected = Microphones.connected(uid) else {
            if recheck {
                let seq = sessionSeq
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                    guard let self, self.sessionSeq == seq else { return }
                    self.inputDevicesChanged(recheck: false)
                }
            }
            return
        }
        checkMicrophone(available: connected, currentDefault: Microphones.defaultUID())
    }

    func checkMicrophone(available: Bool, currentDefault: String?) {
        guard recording == .keyboard, !turn.micDisconnected, let uid = turn.micUID else { return }
        if !available {
            // Keep the captured part. A device notification is never a submission gesture.
            turn.micDisconnected = true
            guard localMic.stop(disconnected: true) else {
                abortLocal(.device)
                return
            }
            statusLine = "麦克风已断开，结束后转写已录部分"
            hud.showInputNotice(tappingToRecord ? "已断开，按右 ⌥ 转写" : "已断开，松键转写", disconnected: true)
            updateIcon()
        } else if turn.followsDefault, let currentDefault {
            turn.defaultChanged = currentDefault != uid
            hud.showInputNotice(turn.defaultChanged ? "本句仍用原麦克风" : nil, disconnected: false)
        }
        invalidateMenu()
    }
}
