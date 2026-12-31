"""Exercise the production BLE timeline using synthetic ADPCM packets. No Bluetooth APIs."""
import tempfile,subprocess
from pathlib import Path
src=Path(__file__).resolve().parent.parent/'src'
from fixtures import combine
body=combine("ADPCMDecoder RemoteStream Timing").replace("import CoreBluetooth", "")
body='import Foundation\n'+body+r'''
@MainActor final class Clock { var instant:UInt64=0 }
@main struct Test {
    @MainActor static func main() async throws {
        let clock=Clock()
        let session=RemoteStream(now:{clock.instant})
        var output=[([Int16],Bool,Int)]()
        var times=[Int]()
        session.onFinish={samples,failed,timer,late in
            output.append((samples,failed,late))
            times.append(timer.ms)
        }
        let first=Data(Array(repeating:[UInt8(0x10),0x23,0x45,0x76],count:64).flatMap{$0})
        let tail=Data([0x08,0x01,0xfe])
        var decoder=ADPCMDecoder.StreamDecoder()
        let a=decoder.decode(first),b=decoder.decode(tail)
        session.receive(tail)
        session.released()
        precondition(output.isEmpty)
        session.begin()
        let firstID=session.generation
        session.receive(first)
        session.released()
        clock.instant+=55_000_000
        session.released()
        session.receive(tail)
        precondition(output.isEmpty && session.isDraining)
        clock.instant+=5_000_000
        session.receive(tail)
        precondition(!session.isStreaming && output.count==1)
        precondition(output[0].0==a+b && !output[0].1 && output[0].2==1)
        session.receive(first)
        session.expire(ticket:firstID)
        precondition(output.count==1)
        session.begin()
        session.receive(first)
        session.released()
        let previous=session.generation
        session.begin()
        precondition(session.generation==previous && session.isDraining)
        session.expire(ticket:previous)
        session.begin()
        session.receive(first)
        session.expire(ticket:previous)
        precondition(output.count==2 && output[1].0==a && session.isStreaming)
        session.finish(interrupted:true)
        precondition(output.count==3 && output[2].0.isEmpty && output[2].1)
        session.begin()
        session.released()
        session.expire(ticket:session.generation)
        precondition(output.count==4 && output[3].1)
        var streamPCM=[Int16]()
        session.onChunk={chunk in streamPCM+=chunk; return true}
        session.begin()
        session.receive(first)
        session.released()
        session.receive(tail)
        try await Task.sleep(for:.milliseconds(150))
        precondition(output.count==5 && output[4].0.isEmpty && !output[4].1 && output[4].2==1)
        precondition(streamPCM==a+b && times.last!>=55 && times.last!<150)
        let drainMS=times.last!
        session.begin()
        session.receive(tail)
        session.released()
        session.expire(ticket:session.generation)
        precondition(output.last!.1 && output.last!.0.isEmpty)
        precondition(RemoteAudio.protected([18,-18]) == [18,-18])
        session.begin()
        session.receive(Data(repeating:0,count:720))
        session.finish(interrupted:false)
        precondition(output.last!.1 && output.last!.0.isEmpty)
        // 45 seconds of active audio is not a loss of signal. Never submit on a timer.
        let timerClock = Clock()
        let long = RemoteStream(now: { timerClock.instant })
        var notices=[RemoteStream.Notice]()
        var finishes=[(Int,Bool)]()
        long.onNotice={ notices.append($0) }
        long.onFinish={pcm,bad,_,_ in finishes.append((pcm.count,bad))}
        long.begin()
        let ticket=long.generation
        for t in stride(from:0,through:290,by:10) {
            timerClock.instant=UInt64(t)*1_000_000_000
            long.receive(first)
            precondition(long.checkDeadline(ticket:ticket) != nil && finishes.isEmpty)
        }
        precondition(notices==[.nearLimit] && long.audioMs==960)
        timerClock.instant=300_000_000_000
        precondition(long.checkDeadline(ticket:ticket)==45_000_000_000)
        long.receive(first)
        precondition(notices==[.nearLimit,.incomplete] && finishes.isEmpty && long.packets==30)
        long.released()
        long.expire(ticket:ticket)
        precondition(finishes.count==1 && finishes[0].0==a.count*30 && !finishes[0].1)
        long.begin()
        long.receive(first)
        timerClock.instant+=45_000_000_000
        precondition(long.checkDeadline(ticket:ticket)==nil && long.isStreaming)
        precondition(long.checkDeadline(ticket:long.generation)==45_000_000_000 && finishes.count==1)
        timerClock.instant+=45_000_000_000
        precondition(long.checkDeadline(ticket:long.generation)==nil && finishes.count==2 && finishes.last!.1)
        long.begin()
        timerClock.instant+=45_000_000_000
        precondition(long.checkDeadline(ticket:long.generation)==nil && finishes.last!.1 && !long.isStreaming)
        long.begin()
        long.receive(first)
        long.finish(interrupted:false)
        precondition(finishes.last!.1 && finishes.last!.0==0)
        for timerFirst in [true,false] {
            for offset:UInt64 in [89_999_999_999,90_000_000_000,90_000_000_001] {
                let start=timerClock.instant
                let previousCount=finishes.count
                long.begin()
                long.receive(first)
                timerClock.instant=start+45_000_000_000
                if timerFirst { _=long.checkDeadline(ticket:long.generation) }
                timerClock.instant=start+offset
                if timerFirst { _=long.checkDeadline(ticket:long.generation) }
                long.released()
                long.expire(ticket:long.generation)
                precondition(finishes.count==previousCount+1 && finishes.last!.1 == (offset>=90_000_000_000))
            }
        }
        print("PASS release and timer orders at confirmation deadline ±1 ns")
        print("PASS active long stream, frozen prefix, real release only, expiry, missing audio, stale clock")
        let silent=[Int16](repeating:0,count:16000)
        let loud=[Int16](repeating:13000,count:16000)
        let soft=[Int16](repeating:18,count:6400)
        let input=loud+Array(silent.prefix(4800))+soft
        let unprotected=ADPCMDecoder.trimSilence(input)
        let held=RemoteAudio.protected(input)
        precondition(unprotected.count==20000 && !unprotected.contains(18))
        precondition(held.starts(with:input) && held.count==input.count+3840)
        precondition(held.suffix(3840).allSatisfy{$0==0})
        for x in [Int16.min,-35,-1,1,8,18,34,99,101,Int16.max] {
            var sample=silent+loud+silent
            sample.append(x)
            sample+=silent
            let out=RemoteAudio.protected(sample)
            let wanted=Array(silent.prefix(4800))+loud+silent+[x]+Array(silent.prefix(4000))
            precondition(out==wanted)
        }
        precondition(RemoteAudio.protected([])==[] && RemoteAudio.protected(silent)==silent)
        // Test both callback orders at the half-open boundary down to one nanosecond.
        for delta:UInt64 in [59_999_999,60_000_000,60_000_001] {
            for timerFirst in [false,true] where delta>=60_000_000 || !timerFirst {
                let edge=RemoteStream(now:{clock.instant})
                var done=0
                edge.onFinish={data,failed,_,late in
                    let admitted=delta<60_000_000
                    precondition(!failed && data==(admitted ? a+b:a) && late==(admitted ? 1:0))
                    done+=1
                }
                edge.begin()
                edge.receive(first)
                edge.released()
                clock.instant+=delta
                if timerFirst { edge.expire(ticket:edge.generation) }
                edge.receive(tail)
                edge.expire(ticket:edge.generation)
                precondition(done==1)
            }
        }
        print("PASS half-open 60 ms deadline, ±1 ns and both timer/packet orders")
        for i in 0...400 {
            let seq = RemoteStream(now:{clock.instant})
            var done=0
            seq.onFinish={data,failed,_,late in
                precondition(!failed && data==(i<60 ? a+b:a) && late==(i<60 ? 1:0))
                done+=1
            }
            seq.begin()
            seq.receive(first)
            seq.released()
            let id=seq.generation
            clock.instant+=UInt64(i)*1_000_000
            seq.receive(tail)
            seq.expire(ticket:id)
            seq.expire(ticket:id)
            precondition(done==1)
        }
        // First tail at 90 ms should survive only if the transport had fallen behind.
        for cloud in [true,false] {
            for lag in [0, 31, 32, 70] {
                for offset in [59,60,90,119,120] {
                    let probe = RemoteStream(now:{clock.instant})
                    var delivered = -1
                    probe.onFinish = { _,failed,_,late in precondition(!failed && delivered == -1); delivered=late }
                    probe.begin()
                    probe.extendCloudTail = cloud
                    probe.receive(first)
                    clock.instant += 32_000_000
                    probe.receive(first)
                    clock.instant += UInt64(32 + lag) * 1_000_000
                    probe.released()
                    let limit = cloud && lag >= 32 ? 120 : 60
                    precondition(probe.delayed == (limit==120) && probe.audioMs==64 && probe.packets==2)
                    let origin = clock.instant
                    if offset >= 60 {
                        clock.instant = origin + 60_000_000
                        probe.expire(ticket:probe.generation)
                    }
                    clock.instant = origin + UInt64(offset)*1_000_000
                    probe.receive(tail)
                    clock.instant = origin + 180_000_000
                    probe.expire(ticket:probe.generation)
                    precondition(delivered == (offset < limit ? 1:0), "first delayed packet")
                    precondition(probe.firstLateMs == (offset < limit ? offset:nil))
                    probe.begin()
                    precondition(!probe.delayed && probe.firstLateMs == nil && probe.audioMs==0)
                    probe.onFinish = nil
                    probe.finish(interrupted:true)
                }
            }
        }
        print("PASS predicted BLE backlog, 60/90/119/120 ms first tail, local and healthy controls")
        // A 160 ms BLE queue, then a burst starting 90 ms after key-up.
        for silence in [0, 8000] {
            let s = RemoteStream(now:{clock.instant})
            var model = ADPCMDecoder.StreamDecoder()
            var reference = [Int16]()
            var completed = 0
            s.onFinish = { samples, failed, _, late in
                precondition(!failed && late == 5 && samples == reference)
                completed += 1
            }
            s.begin()
            s.extendCloudTail = true
            let lead = first + Data(repeating:0, count:silence/2)
            s.receive(lead)
            reference += model.decode(lead)
            clock.instant += UInt64(lead.count)*125_000 + 160_000_000
            let origin = clock.instant
            s.released()
            for i in [60,90,106,120,122,138,154,180] {
                clock.instant = origin + UInt64(i)*1_000_000
                s.expire(ticket:s.generation)
                if [90,106,122,138,154].contains(i) {
                    reference += model.decode(first)
                    s.receive(first)
                }
            }
            precondition(completed == 1 && s.firstLateMs == 90 && s.latePackets == 5)
        }
        print("PASS 160 ms backlog, first tail at 90 ms and all five 32 ms packets retained")
        // A stable run of packets lets us measure both a stream deficit and a recent stall.
        // Compare the actual unbroken decoder output, not just the count or the stop receipt.
        let cases: [(Int, Int, [Int], Int)] = [
            (0, 32, [], 60), (0, 32, [32], 80), (0, 32, [47], 95), (0, 32, [48], 112),
            (15, 32, [60], 60), (16, 32, [76], 76),
            (28, 32, [65, 79], 143), (18, 20, [72, 85, 98], 146),
            (3, 32, [51, 104, 116], 180), (95, 32, [120, 132, 152], 180),
            (150, 32, [121, 133, 148, 161, 172, 180, 181], 180),
        ]
        for (lag, packetMS, arrivals, endMS) in cases {
            for cloud in [false, true] {
                for timerFirst in [true, false] {
                    let end = cloud ? endMS : 60
                    let admitted = arrivals.filter { $0 < end }
                    let run = RemoteStream(now:{clock.instant})
                    let packet = first.prefix(packetMS * 8)
                    var ref = ADPCMDecoder.StreamDecoder()
                    var expected = [Int16]()
                    var result: [Int16]?
                    run.onFinish = { pcm, failed, _, _ in
                        precondition(result == nil && !failed)
                        result = pcm
                    }
                    run.begin()
                    run.extendCloudTail = cloud
                    for _ in 0..<60 {
                        run.receive(packet)
                        expected += ref.decode(packet)
                        clock.instant += UInt64(packetMS) * 1_000_000
                    }
                    clock.instant += UInt64(lag) * 1_000_000
                    let start = clock.instant
                    run.released()
                    for offset in 0...182 {
                        clock.instant = start + UInt64(offset) * 1_000_000
                        if timerFirst && (cloud || offset >= 60) { run.expire(ticket:run.generation) }
                        if arrivals.contains(offset) {
                            if admitted.contains(offset) { expected += ref.decode(packet) }
                            run.receive(packet)
                        }
                        if !timerFirst && (cloud || offset >= 60) { run.expire(ticket:run.generation) }
                        if (result != nil) != (offset >= end) {
                            print("FAIL drain", lag, packetMS, offset, "expected",end,cloud,timerFirst)
                            exit(1)
                        }
                    }
                    precondition(result == expected && run.latePackets == admitted.count)
                }
            }
        }
        print("PASS established packet cadence, residual stall, delayed burst, 180 ms cap and local controls")
        // Cloud turns retain bursts but do not extend ordinary, idle or local turns.
        for arrivals in [[], [5], [55, 90, 130, 170, 179], [57, 100, 147]] as [[Int]] {
            let s=RemoteStream(now:{clock.instant})
            var count=0
            var model=ADPCMDecoder.StreamDecoder()
            var expected=model.decode(first)
            s.onFinish={data,failed,_,late in
                precondition(!failed && data==expected && late==arrivals.count)
                count+=1
            }
            s.begin()
            s.extendCloudTail=true
            s.receive(first)
            s.released()
            let origin=clock.instant
            for offset in arrivals {
                clock.instant=origin+UInt64(offset)*1_000_000
                s.expire(ticket:s.generation)
                precondition(s.isStreaming)
                expected+=model.decode(tail)
                s.receive(tail)
            }
            let end=min(180,max(60,(arrivals.last ?? 0)+48))
            clock.instant=origin+UInt64(end)*1_000_000-1
            s.expire(ticket:s.generation)
            precondition(count==0)
            clock.instant+=1
            s.receive(tail)
            s.expire(ticket:s.generation)
            precondition(count==1)
            s.begin()
            precondition(!s.extendCloudTail)
            s.onFinish=nil
            s.finish(interrupted:true)
        }
        print("PASS adaptive cloud drain 60..180 ms, idle, burst, timer race, late packet exclusion and reset")
        print("PASS BLE ADPCM, duplicate stop, interruption, empty input, immediate restart, old timer rejection, streamed PCM, 401 arrival times")
        print("drain timer",drainMS,"ms; soft 400ms tail retained",held.filter{$0==18}.count,"/6400; old retained",unprotected.filter{$0==18}.count,"/6400; full-scale and ±1 preserved")
    }
}
'''
assert 'CBPeripheral' not in body
with tempfile.TemporaryDirectory() as tmp:
    d=Path(tmp)
    (d/'Tail.swift').write_text(body)
    subprocess.run(['swiftc','-swift-version','6','-warnings-as-errors','-O','-parse-as-library','Tail.swift','-o','tailtest'],cwd=d,check=True)
    subprocess.run(['./tailtest'],cwd=d,check=True,timeout=12)
