import CoreBluetooth
import Foundation

@MainActor
final class MiRemoteATVV: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let svcUUID = CBUUID(string: "AB5E0001-5A21-4F05-BC7D-AF01F617B664")
    private let txUUID = CBUUID(string: "AB5E0002-5A21-4F05-BC7D-AF01F617B664")
    private let rxUUID = CBUUID(string: "AB5E0003-5A21-4F05-BC7D-AF01F617B664")
    private let ctlUUID = CBUUID(string: "AB5E0004-5A21-4F05-BC7D-AF01F617B664")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var service: CBService?
    private var txChar: CBCharacteristic?
    private var rxChar: CBCharacteristic?
    private var ctlChar: CBCharacteristic?
    private var queried = false
    private var suppressBounceUntil: UInt64 = 0
    private var link: UInt64 = 0
    private let stream = RemoteStream()
    private enum Command {
        case query
        case open(UInt64)
        case close
    }
    private var outstanding: [Command] = []
    private var tracked = true
    var onNotice: ((RemoteStream.Notice) -> Void)? {
        get { stream.onNotice }
        set { stream.onNotice = newValue }
    }
    func holdPrefix() { stream.holdPrefix() }

    // Responses share one TX characteristic. Attribute both success and failure
    // in issue order, scoped to this connection. Never guess after a missing ACK.
    private func send(_ command: Command, to p: CBPeripheral, via tx: CBCharacteristic) {
        if outstanding.count >= 32 {
            tracked = false
            outstanding.removeAll()
        }
        if tracked { outstanding.append(command) }
        let data: Data
        switch command {
        case .query: data = Data([0x0A, 0x00, 0x04, 0x00, 0x03])
        case .open: data = Data([0x0C, 0x00, 0x02])
        case .close: data = Data([0x0D])
        }
        p.writeValue(data, for: tx, type: .withResponse)
    }
    var isStreaming: Bool { stream.isStreaming }
    func protectCloudTail() { stream.extendCloudTail = true }
    var packetCount: Int { stream.packets }
    var audioMs: Int { stream.audioMs }
    var firstLateMs: Int? { stream.firstLateMs }
    var delayed: Bool { stream.delayed }
    var finishing: Bool { stream.isDraining }
    var onRelease: (() -> Void)?
    private(set) var isConnected = false
    var connectedIdentifier: UUID? { isConnected ? peripheral?.identifier : nil }
    var livePower: CGFloat { stream.livePower }
    var onStatusChange: (() -> Void)?
    var canStart: (() -> Bool)?
    var onVoiceStart: (() -> Void)?
    var onVoiceChunk: (([Int16]) -> Bool)? {
        get { stream.onChunk }
        set { stream.onChunk = newValue }
    }
    var onVoiceFinish: (([Int16], Bool, Elapsed, Int) -> Void)? {
        get { stream.onFinish }
        set { stream.onFinish = newValue }
    }

    override init() {
        super.init()
        stream.onTimeout = { [weak self] in self?.abortStream() }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    private func forgetLink() {
        link &+= 1
        isConnected = false
        peripheral?.delegate = nil
        peripheral = nil
        service = nil
        txChar = nil
        rxChar = nil
        ctlChar = nil
        outstanding.removeAll()
        tracked = true
        queried = false
        suppressBounceUntil = 0
        stream.finish(interrupted: true)
    }

    func reconnect() {
        guard central.state == .poweredOn, !isStreaming else { return }
        let list = central.retrieveConnectedPeripherals(withServices: [svcUUID])
        let matches = list.filter {
            let name = ($0.name ?? "").lowercased()
            return name.contains("小米") || name.hasPrefix("mi rc") || name.contains("xiaomi") || name.contains("rc003")
                || name.contains("mi bluetooth remote")
        }
        guard matches.count == 1, let p = matches.first else {
            forgetLink()
            onStatusChange?()
            return
        }
        if p === peripheral && isConnected && p.state == .connected { return }
        forgetLink()
        peripheral = p
        p.delegate = self
        central.connect(p, options: nil)
    }

    private func lost(_ p: CBPeripheral) {
        guard p === peripheral else { return }
        forgetLink()
        onStatusChange?()
        let ticket = link
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, self.link == ticket, self.peripheral == nil else { return }
            self.reconnect()
        }
    }

    func abortStream() {
        guard isStreaming else { return }
        if !stream.isDraining, let p = peripheral, p.state == .connected, let tx = txChar {
            self.send(.close, to: p, via: tx)
        }
        stream.finish(interrupted: true)
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let powered = central.state == .poweredOn
        MainActor.assumeIsolated {
            if powered {
                self.reconnect()
            } else {
                self.forgetLink()
                self.onStatusChange?()
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        nonisolated(unsafe) let p = peripheral
        MainActor.assumeIsolated {
            guard p === self.peripheral, p.state == .connected, self.service == nil else { return }
            p.discoverServices([self.svcUUID])
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?
    ) {
        nonisolated(unsafe) let p = peripheral
        MainActor.assumeIsolated { self.lost(p) }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?
    ) {
        nonisolated(unsafe) let p = peripheral
        MainActor.assumeIsolated { self.lost(p) }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        nonisolated(unsafe) let p = peripheral
        MainActor.assumeIsolated {
            guard p === self.peripheral, self.service == nil else { return }
            guard error == nil, let s = p.services?.first(where: { $0.uuid == self.svcUUID }) else {
                self.lost(p)
                return
            }
            self.service = s
            p.discoverCharacteristics([self.txUUID, self.rxUUID, self.ctlUUID], for: s)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?
    ) {
        nonisolated(unsafe) let p = peripheral
        nonisolated(unsafe) let s = service
        MainActor.assumeIsolated {
            guard p === self.peripheral, s === self.service, self.txChar == nil else { return }
            guard error == nil, let chars = s.characteristics,
                let tx = chars.first(where: { $0.uuid == self.txUUID }),
                let rx = chars.first(where: { $0.uuid == self.rxUUID }),
                let ctl = chars.first(where: { $0.uuid == self.ctlUUID })
            else {
                self.lost(p)
                return
            }
            self.txChar = tx
            self.rxChar = rx
            self.ctlChar = ctl
            p.setNotifyValue(true, for: rx)
            p.setNotifyValue(true, for: ctl)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?
    ) {
        nonisolated(unsafe) let p = peripheral
        nonisolated(unsafe) let c = characteristic
        MainActor.assumeIsolated {
            guard p === self.peripheral, c === self.rxChar || c === self.ctlChar else { return }
            guard error == nil, c.isNotifying else {
                self.lost(p)
                return
            }
            guard !self.queried, self.rxChar?.isNotifying == true, self.ctlChar?.isNotifying == true,
                let tx = self.txChar
            else { return }
            self.queried = true
            // Preserve the negotiated 0.4 wire format of the installed version.
            self.send(.query, to: p, via: tx)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        let failed = error != nil
        nonisolated(unsafe) let p = peripheral
        nonisolated(unsafe) let c = characteristic
        MainActor.assumeIsolated {
            guard p === self.peripheral, c === self.txChar, !self.outstanding.isEmpty else { return }
            let command = self.outstanding.removeFirst()
            guard failed else { return }
            switch command {
            case .query:
                if !self.isConnected { self.lost(p) }
            case .open(let ticket):
                guard ticket == self.stream.generation, self.isStreaming, !self.finishing,
                    self.packetCount == 0
                else { return }
                self.stream.finish(interrupted: true)
            case .close: break
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?
    ) {
        nonisolated(unsafe) let p = peripheral
        nonisolated(unsafe) let c = characteristic
        MainActor.assumeIsolated {
            guard p === self.peripheral, c === self.rxChar || c === self.ctlChar else { return }
            guard error == nil else {
                self.abortStream()
                return
            }
            guard let d = c.value, let op = d.first else { return }
            if c === self.rxChar {
                self.stream.receive(d)
                return
            }
            if op == 0x0B, self.queried {
                self.isConnected = true
                QVLogger.log("MiRemote connected (16kHz continuous ADPCM)")
                self.onStatusChange?()
                return
            }
            guard self.isConnected else { return }
            switch op {
            case 0x04, 0x08:
                guard let tx = self.txChar else { return }
                let now = DispatchTime.now().uptimeNanoseconds
                if self.stream.isDraining {
                    self.suppressBounceUntil = now + RemoteStream.drainNanos
                    self.stream.finish(interrupted: false)
                }
                if now < self.suppressBounceUntil {
                    self.send(.close, to: p, via: tx)
                    return
                }
                guard !self.isStreaming else { return }
                guard self.canStart?() == true else {
                    self.send(.close, to: p, via: tx)
                    return
                }
                self.stream.begin()
                if op == 0x08 { self.send(.open(self.stream.generation), to: p, via: tx) }
                self.onVoiceStart?()
            case 0x00:
                guard self.stream.isStreaming, !self.stream.isDraining else { return }
                self.stream.released()
                if self.stream.isDraining { self.onRelease?() }
            case 0x0F: self.stream.finish(interrupted: true)
            default: break
            }
        }
    }
}
