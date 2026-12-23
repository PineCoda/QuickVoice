import Foundation

/// Model metadata and save rules have no dependency on the settings window.
struct CloudModel: Sendable {
    enum Provider: String, Sendable { case openai, gemini }

    let id: String
    let label: String
    let provider: Provider
    var usesServiceFields: Bool { provider == .openai }

    static let presets = [
        CloudModel(id: "Qwen/Qwen3-ASR-1.7B", label: "Qwen3-ASR-1.7B（推荐 · 按时长计费）", provider: .openai),
        CloudModel(id: "FunAudioLLM/SenseVoiceSmall", label: "联网语音识别（高峰可能排队）", provider: .openai),
        CloudModel(id: "TeleAI/TeleSpeechASR", label: "TeleSpeechASR（硅基流动备选）", provider: .openai),
        CloudModel(id: "XingChenAGI/XingChenASR-V3.2", label: "XingChenASR-V3.2（硅基流动备选）", provider: .openai),
        CloudModel(id: "whisper-large-v3-turbo", label: "Whisper Large v3 Turbo（Groq）", provider: .openai),
        CloudModel(id: "gemini-3.5-flash-lite", label: "Gemini 3.5 Flash Lite（Google）", provider: .gemini),
    ]

    static func choices(for config: AppConfig) -> [Self] {
        let provider = Provider(rawValue: config.apiProvider) ?? .openai
        let id = provider == .gemini ? config.geminiModel : config.openaiModel
        guard !id.isEmpty, !presets.contains(where: { $0.id == id }) else { return presets }
        return presets + [Self(id: id, label: "\(id)（当前自定义）", provider: provider)]
    }

    // Presets never silently change the host associated with the saved credential.
    static func compatible(model: String, base: String) -> Bool {
        guard let url = URL(string: base), url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
            url.query == nil, url.fragment == nil, let host = url.host?.lowercased()
        else { return false }
        if model == "whisper-large-v3-turbo" { return host == "api.groq.com" }
        if presets.contains(where: { $0.id == model && $0.provider == .openai }) {
            return Transcriber.isSiliconFlowHost(url)
        }
        return true
    }

    func validationError(base: String, credential: String, current: AppConfig) -> String? {
        guard provider == .openai else { return nil }
        guard Self.compatible(model: id, base: base) else { return "模型与服务地址不匹配，请检查服务地址。" }
        let old = URL(string: current.openaiBaseURL)
        let next = URL(string: base)
        if old?.host != next?.host || old?.scheme != next?.scheme || old?.port != next?.port {
            if credential.isEmpty || credential == current.openaiApiKey {
                return "服务地址已改变，请填写新服务对应的密钥。"
            }
        }
        return nil
    }

    func apply(to config: inout AppConfig, base: String, credential: String, google: String) {
        config.apiProvider = provider.rawValue
        config.geminiApiKey = google
        switch provider {
        case .gemini:
            config.geminiModel = id
            config.apiKey = google
        case .openai:
            config.openaiApiKey = credential
            config.openaiModel = id
            config.openaiBaseURL = base
            config.apiKey = credential
        }
    }
}
