"""Run real peripheral callbacks with in-memory doubles, with no CoreBluetooth import."""
import tempfile,subprocess
from pathlib import Path
src=Path(__file__).resolve().parent.parent/'src'
from fixtures import combine
body=combine("ADPCMDecoder RemoteStream Timing MiRemoteATVV").replace("import CoreBluetooth", "")
body=r'''
import Foundation
struct CBUUID:Equatable {let string:String}
enum State { case connected,poweredOn }
enum Method { case withResponse }
protocol CBCentralManagerDelegate: AnyObject {}
protocol CBPeripheralDelegate: AnyObject {}
final class CBPeripheral {
    let identifier = UUID()
    var state=State.connected
    var name:String?="MI RC"
    var services:[CBService]?
    var delegate:CBPeripheralDelegate?
    var writes=[UInt8]()
    func discoverServices(_ ids:[CBUUID]) {}
    func discoverCharacteristics(_ ids:[CBUUID],for service:CBService) {}
    func setNotifyValue(_ v:Bool,for c:CBCharacteristic) {c.isNotifying=v}
    func writeValue(_ data:Data, for c:CBCharacteristic,type:Method){writes.append(data[0])}
}
final class CBService {
    let uuid=CBUUID(string:"AB5E0001-5A21-4F05-BC7D-AF01F617B664")
    var characteristics:[CBCharacteristic]?=[CBCharacteristic(2),CBCharacteristic(3),CBCharacteristic(4)]
}
final class CBCharacteristic {
    var value:Data?
    var isNotifying=false
    let uuid:CBUUID
    init(_ n:Int){uuid=CBUUID(string:"AB5E000\(n)-5A21-4F05-BC7D-AF01F617B664")}
}
final class CBCentralManager {
    @MainActor static let target=CBPeripheral()
    var state=State.poweredOn
    init(delegate:CBCentralManagerDelegate,queue:DispatchQueue){}
    @MainActor func retrieveConnectedPeripherals(withServices:[CBUUID])->[CBPeripheral]{[Self.target]}
    func connect(_ p:CBPeripheral,options:[String:Any]?){}
}
enum QVLogger {static func log(_ s:String){}}
'''+body+r'''
@main struct Verify {
    @MainActor static func main() async throws {
        let r=MiRemoteATVV(),p=CBCentralManager.target,s=CBService(),old=CBPeripheral()
        let central=CBCentralManager(delegate:r,queue:.main)
        p.services=[s]
        let rx=s.characteristics![1],ctl=s.characteristics![2]
        var starts=0,releases=0
        var ended=[(Int,Bool,Int)]()
        r.canStart={true}
        r.onVoiceStart={starts+=1}
        r.onRelease={releases+=1}
        r.onVoiceFinish={x,failed,_,late in ended.append((x.count,failed,late))}
        r.reconnect()
        r.centralManager(central,didConnect:p)
        r.peripheral(p,didDiscoverServices:nil)
        r.peripheral(p,didDiscoverCharacteristicsFor:s,error:nil)
        r.peripheral(p,didUpdateNotificationStateFor:rx,error:nil)
        r.peripheral(p,didUpdateNotificationStateFor:rx,error:nil)
        r.peripheral(p,didUpdateNotificationStateFor:ctl,error:nil)
        precondition(p.writes==[10])
        func emit(_ c:CBCharacteristic,_ bytes:Data,_ device:CBPeripheral) {
            c.value=bytes
            r.peripheral(device,didUpdateValueFor:c,error:nil)
        }
        func control(_ op:UInt8) {emit(ctl,Data([op]),p)}
        let chunk=Data(repeating:0x34,count:320)
        control(11)
        precondition(r.isConnected)
        emit(ctl,Data([8]),old)
        precondition(starts==0)
        control(8)
        control(4)
        emit(rx,chunk,p)
        control(0)
        control(0)
        emit(rx,chunk,p)
        emit(rx,chunk,old)
        try await Task.sleep(for:.milliseconds(115))
        precondition(ended.count==1 && ended[0].0==1280 && !ended[0].1 && ended[0].2==1)
        precondition(p.writes==[10,12] && starts==1 && releases==1)
        control(4)
        emit(rx,chunk,p)
        control(0)
        control(8)
        control(4)
        emit(rx,chunk,p)
        control(0)
        try await Task.sleep(for:.milliseconds(100))
        precondition(starts==2 && ended.count==2 && ended[1].0==640 && !ended[1].1)
        control(4)
        emit(rx,Data([1]),p)
        control(0)
        try await Task.sleep(for:.milliseconds(100))
        precondition(ended.count==3 && ended[2].1 && ended[2].0==0)
        control(8)
        emit(rx,chunk,p)
        control(0)
        r.centralManager(central,didDisconnectPeripheral:old,error:nil)
        precondition(r.isStreaming)
        r.centralManager(central,didDisconnectPeripheral:p,error:nil)
        try await Task.sleep(for:.milliseconds(85))
        precondition(!r.isConnected && !r.isStreaming && ended.count==4 && ended[3].1 && ended[3].0==0)
        let tx=s.characteristics![0]
        enum Fault:Error {case late}
        func ack(_ device:CBPeripheral, _ failed:Bool) {
            r.peripheral(device,didWriteValueFor:tx,error:failed ? Fault.late : nil)
        }
        r.reconnect()
        r.centralManager(central,didConnect:p)
        r.peripheral(p,didDiscoverServices:nil)
        r.peripheral(p,didDiscoverCharacteristicsFor:s,error:nil)
        r.peripheral(p,didUpdateNotificationStateFor:rx,error:nil)
        control(11)
        ack(p,false)
        control(8)
        ack(p,false)
        emit(rx,chunk,p)
        r.abortStream()
        control(8)
        emit(rx,chunk,p)
        emit(rx,chunk,p)
        ack(old,true)
        ack(p,true) // A's close error must not cancel B.
        precondition(r.isStreaming && ended.count==5)
        ack(p,false)
        control(0)
        try await Task.sleep(for:.milliseconds(120))
        precondition(ended.count==6 && ended[5].0==1280 && !ended[5].1)
        control(8)
        ack(old,false)
        ack(p,true)
        precondition(!r.isStreaming && ended.count==7 && ended[6].1)
        control(8)
        r.abortStream()
        control(8)
        ack(p,true) // A's delayed open error before B's first packet.
        precondition(r.isStreaming)
        ack(p,false)
        emit(rx,chunk,p)
        ack(p,true) // Valid B audio already proves that its MIC_OPEN took effect.
        control(0)
        try await Task.sleep(for:.milliseconds(115))
        precondition(ended.count==9 && ended[8].0==640 && !ended[8].1)
        print("PASS per-connection open and close ACKs, delayed failures, current failure and packet proof")
        print("PASS simulated ATVV negotiation, events 08/04/00, late frames, no re-open, bounce, raw minimum, wrong device and disconnect")
    }
}
'''
assert 'import CoreBluetooth' not in body
with tempfile.TemporaryDirectory() as tmp:
 d=Path(tmp)
 (d/'Remote.swift').write_text(body)
 subprocess.run(['swiftc','-swift-version','6','-warnings-as-errors','-parse-as-library','Remote.swift','-o','check'],cwd=d,check=True)
 subprocess.run(['./check'],cwd=d,check=True,timeout=10)
