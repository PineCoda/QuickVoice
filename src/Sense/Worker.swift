import Foundation

@main
enum Worker {
    static let rate = 16_000

    // Bound attention memory. Split near quiet pauses without dropping frames.
    static func boundary(_ pcm: [Int16], from start: Int) -> Int {
        guard pcm.count - start > rate * 28 else { return pcm.count }
        let window = rate / 25
        var best = Int.max
        var split = start + 24 * rate
        for i in stride(from: start + rate * 18, to: start + rate * 25, by: window) {
            let energy = pcm[i..<(i + window)].reduce(0) { $0 + abs(Int($1)) }
            if energy <= best {
                best = energy
                split = i + window / 2
            }
        }
        return split
    }

    static func main() {
        guard CommandLine.arguments.count == 2 else { sessionOrExit() }
        // dyld has already loaded both libraries. Do not open a model or audio stream.
        if CommandLine.arguments[1] == "--check-runtime" { return }
        alarm(65)
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard !input.isEmpty, input.count.isMultiple(of: 2) else { exit(2) }
        var pcm = [Int16](repeating: 0, count: input.count / 2)
        _ = pcm.withUnsafeMutableBytes { input.copyBytes(to: $0) }
        let gate = Gate(0.50, 0.12)
        var model: SenseVoice?
        var parts = [String]()
        var start = 0
        while start < pcm.count {
            let end = boundary(pcm, from: start)
            let segment = Array(pcm[start..<end])
            start = end
            guard gate.containsSpeech(segment) else { continue }
            if model == nil { model = SenseVoice() }
            let text = model!.decode(segment).replacingOccurrences(
                of: #"<\|[^|]*\|>"#, with: "", options: .regularExpression)
            if text.rangeOfCharacter(from: .alphanumerics) != nil { parts.append(text) }
        }
        guard !parts.isEmpty else { exit(3) }
        FileHandle.standardOutput.write(Data(parts.joined(separator: " ").utf8))
    }

    // Only the experimental build accepts framed input. Older callers keep EOF semantics.
    private static func sessionOrExit() -> Never {
        #if QV_SENSE_REUSE
            if CommandLine.arguments.count == 3, CommandLine.arguments[2] == "--session-v1" {
                try? serve()
            }
        #endif
        exit(2)
    }

    #if QV_SENSE_REUSE
        private static func decode(_ pcm: [Int16], model: inout SenseVoice?) -> String {
            let gate = Gate(0.50, 0.12)
            var parts = [String]()
            var start = 0
            while start < pcm.count {
                let end = boundary(pcm, from: start)
                let segment = Array(pcm[start..<end])
                start = end
                guard gate.containsSpeech(segment) else { continue }
                if model == nil { model = SenseVoice() }
                let text = model!.decode(segment).replacingOccurrences(
                    of: #"<\|[^|]*\|>"#, with: "", options: .regularExpression)
                if text.rangeOfCharacter(from: .alphanumerics) != nil { parts.append(text) }
            }
            return parts.joined(separator: " ")
        }

        private static func serve() throws {
            let output = FileHandle.standardOutput
            guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw SenseFrames.Failure.invalid }
            try output.write(contentsOf: SenseFrames.hello)
            var model: SenseVoice?
            var ticket: UInt32 = 0
            while true {
                // The host drops idle workers after 60 s. EOF and this alarm bound orphan lifetime.
                alarm(65)
                ticket &+= 1
                try autoreleasepool {
                    var bytes = try SenseFrames.receive(.standardInput, id: ticket, limit: SenseFrames.maxAudio)
                    defer { bytes.resetBytes(in: bytes.indices) }
                    guard !bytes.isEmpty && bytes.count.isMultiple(of: 2) else { throw SenseFrames.Failure.invalid }
                    alarm(65)
                    var pcm = [Int16](repeating: 0, count: bytes.count / 2)
                    defer { pcm.withUnsafeMutableBytes { _ = $0.initializeMemory(as: UInt8.self, repeating: 0) } }
                    _ = pcm.withUnsafeMutableBytes { bytes.copyBytes(to: $0) }
                    let result = Data(decode(pcm, model: &model).utf8)
                    guard result.count <= SenseFrames.maxText else { throw SenseFrames.Failure.invalid }
                    try SenseFrames.send(result, to: output, id: ticket)
                }
            }
        }
    #endif
}
