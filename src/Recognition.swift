import Foundation

/// An extension receives only a complete 16 kHz mono WAV and public spelling hints.
/// Providers implement recognition. Vocabulary, history and pasting belong to the host.
protocol WAVRecognizer: Sendable {
    func recognize(wav: Data, hints: [String]) async throws -> String
}

/// A build may register one reviewed service per input. Registration does not
/// start a service. Activation is independent per source and lasts one launch.
struct ExtensionService: Sendable {
    let name: String
    let make: @Sendable () -> any WAVRecognizer
}

struct RecognitionExtensions {
    static let registered: [InputSource: ExtensionService] = [:]

    let services: [InputSource: ExtensionService]
    private(set) var enabled: Set<InputSource> = []

    init(services: [InputSource: ExtensionService] = Self.registered) {
        self.services = services
    }

    mutating func toggle(_ source: InputSource) {
        guard services[source] != nil else { return }
        if !enabled.insert(source).inserted { enabled.remove(source) }
    }

    func selected(for source: InputSource) -> ExtensionService? {
        enabled.contains(source) ? services[source] : nil
    }
}

/// This allow-list is deliberately independent of the user's vocabulary and corrections.
enum PublicSpelling {
    static let tools = [
        "Gemini", "QuickVoice", "Claude Code", "ChatGPT",
        "Codex", "OpenAI", "GitHub", "ComfyUI", "DeepSeek", "MCP", "Qwen",
    ]
}

struct RecognitionEvents: Sendable {
    var onPolish: @MainActor @Sendable (PolishOutcome) -> Void = { _ in }
    var allowRequest: @MainActor @Sendable () -> Bool = { true }
    var onOriginal: @MainActor @Sendable (_ raw: String, _ willPolish: Bool, _ recognizedAt: UInt64) -> Bool = {
        _, _, _ in true
    }
    var asrBudget: Duration?
    var toolHints = false
    var custom: ExtensionService?

    func accept(_ text: String, polish: Bool = false, recognizedAt: UInt64 = DispatchTime.now().uptimeNanoseconds)
        async throws
    {
        try Task.checkCancellation()
        guard !text.isEmpty else { return }
        guard await onOriginal(text, polish, recognizedAt) else { throw CancellationError() }
        try Task.checkCancellation()
    }

    func checkPermission() async throws {
        try Task.checkCancellation()
        guard await allowRequest() else { throw CancellationError() }
        try Task.checkCancellation()
    }
}
