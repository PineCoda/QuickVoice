import AVFAudio
import Foundation
import Speech

// Each pass owns one analyzer. Only final segments are eligible for insertion.
// Volatile ranges can be revised or retracted and are used for the HUD only.
final class SpeechPass: Sendable {
    private let analyzer: SpeechAnalyzer
    private let feed: AsyncStream<AnalyzerInput>.Continuation
    private let results: Task<Hypothesis, Error>
    private static let locale = Locale(identifier: "zh_CN")

    static func installed() async -> Bool {
        return await DictationTranscriber.installedLocales.contains {
            $0.language.languageCode?.identifier == "zh" && $0.region?.identifier == "CN"
        }
    }

    private init(
        analyzer: SpeechAnalyzer, feed: AsyncStream<AnalyzerInput>.Continuation,
        results: Task<Hypothesis, Error>
    ) {
        self.analyzer = analyzer
        self.feed = feed
        self.results = results
    }

    static func open(hints: [String], preview: @escaping @Sendable (String) -> Void) async throws -> SpeechPass {
        try Task.checkCancellation()
        let preset = DictationTranscriber.Preset.progressiveShortDictation
        let module = DictationTranscriber(
            locale: locale, contentHints: preset.contentHints,
            transcriptionOptions: preset.transcriptionOptions,
            reportingOptions: preset.reportingOptions.union([.alternativeTranscriptions]),
            attributeOptions: preset.attributeOptions)
        let analyzer = SpeechAnalyzer(
            modules: [module],
            options: .init(priority: .userInitiated, modelRetention: .lingering))
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: 16000,
                channels: 1, interleaved: false)
        else { throw LocalFailure.unsupported }
        let (stream, feed) = AsyncStream<AnalyzerInput>.makeStream(bufferingPolicy: .bufferingOldest(1536))
        let reader = Task.detached(priority: .userInitiated) {
            var committed = ""
            var first: UInt64?
            var updated: UInt64 = 0
            for try await result in module.results {
                try Task.checkCancellation()
                var piece = String(result.text.characters)
                if result.isFinal && piece.localizedCaseInsensitiveContains("cloud code") {
                    // Prefer an actual competing hypothesis only in AI-tool context.
                    // Never rewrite unqualified "cloud code" or unrelated source text.
                    let context = (String(committed.suffix(40)) + piece).lowercased()
                    let markers = ["chatgpt", "codex", "claude", "anthropic", "gemini", "编程工具", "编程助手"]
                    if markers.contains(where: context.contains) {
                        let expected = piece.lowercased().replacingOccurrences(of: "cloud code", with: "claude code")
                        if let better = result.alternatives.prefix(6).first(where: {
                            String($0.characters).lowercased() == expected
                        }) {
                            piece = String(better.characters)
                        }
                    }
                }
                let now = DispatchTime.now().uptimeNanoseconds
                if first == nil && !piece.isEmpty { first = now }
                if result.isFinal { committed += piece }
                if result.isFinal || now - updated >= 55_000_000 {
                    updated = now
                    preview(result.isFinal ? committed : committed + piece)
                }
            }
            return Hypothesis(text: committed, first: first)
        }
        let pass = SpeechPass(analyzer: analyzer, feed: feed, results: reader)
        do {
            if !hints.isEmpty {
                let context = AnalysisContext()
                context.contextualStrings[.general] = hints
                try? await analyzer.setContext(context)
                try Task.checkCancellation()
            }
            try await analyzer.prepareToAnalyze(in: format)
            try Task.checkCancellation()
            try await analyzer.start(inputSequence: stream)
            return pass
        } catch {
            await pass.cancel()
            throw error
        }
    }

    func write(_ samples: [Int16]) throws {
        let rate = 16000.0
        guard
            let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16, sampleRate: rate,
                channels: 1, interleaved: false)
        else { throw LocalFailure.unsupported }
        // Replay uses 200 ms packets and never queues an entire long recording as one frame.
        try samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            for i in stride(from: 0, to: samples.count, by: 3200) {
                try Task.checkCancellation()
                let n = min(3200, samples.count - i)
                guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(n)),
                    let dst = buffer.int16ChannelData?[0]
                else { throw LocalFailure.unsupported }
                dst.update(from: base.advanced(by: i), count: n)
                buffer.frameLength = AVAudioFrameCount(n)
                guard case .enqueued = feed.yield(AnalyzerInput(buffer: buffer)) else { throw LocalFailure.overload }
            }
        }
    }

    func finish() async throws -> Hypothesis {
        // Supply end-of-utterance context to the model without sleeping or
        // extending capture. This retains short final syllables on tight stops.
        try write([Int16](repeating: 0, count: 1920))
        feed.finish()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await analyzer.finalizeAndFinishThroughEndOfInput()
            let h = try await results.value
            try Task.checkCancellation()
            return h
        } onCancel: {
            self.results.cancel()
            Task { await self.analyzer.cancelAndFinishNow() }
        }
    }

    func cancel() async {
        feed.finish()
        results.cancel()
        await analyzer.cancelAndFinishNow()
    }
}
