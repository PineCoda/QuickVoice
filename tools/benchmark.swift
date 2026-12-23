import Foundation

// PCM only. No microphone, preferences, dictionary, clipboard, or network client.
@main enum AppleBenchmark {
    static func main() async {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        guard !data.isEmpty, data.count.isMultiple(of: 2), data.count <= 300 * 32000 else { exit(2) }
        var pcm = [Int16](repeating: 0, count: data.count / 2)
        _ = pcm.withUnsafeMutableBytes { data.copyBytes(to: $0) }
        let session = LocalSession(speculate: false)
        defer { session.cancel() }
        for offset in stride(from: 0, to: pcm.count, by: 16000) {
            guard session.push(Array(pcm[offset..<min(offset + 16000, pcm.count)])) else { exit(4) }
        }
        do {
            let result = try await session.end(deadline: .seconds(60))
            guard result.frames == pcm.count else { exit(4) }
            FileHandle.standardOutput.write(Data(result.original.utf8))
        } catch LocalFailure.empty {
            exit(3)
        } catch {
            exit(4)
        }
    }
}
