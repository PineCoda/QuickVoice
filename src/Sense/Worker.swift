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
        guard CommandLine.arguments.count == 2 else { exit(2) }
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
}
