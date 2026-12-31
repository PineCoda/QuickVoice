import Foundation
import Network

enum Engine: String, CaseIterable, Sendable {
    case cloud, apple, sense
    var title: String {
        switch self {
        case .cloud: "联网识别"
        case .apple: "本机 · 苹果自带"
        case .sense: "本机 · 增强"
        }
    }
}

/// Which local engine "仅本机" uses. `.auto` prefers the enhanced model when it is installed
/// and otherwise uses Apple dictation, so choosing "仅本机" never blocks on a missing download.
enum LocalChoice: String, CaseIterable, Sendable {
    case auto, apple, sense
    static let key = "QVLocalChoice"
    var title: String {
        switch self {
        case .auto: "自动（推荐）"
        case .apple: "只用苹果自带"
        case .sense: "只用增强包"
        }
    }
    func resolve(senseInstalled: Bool) -> Engine {
        switch self {
        case .apple: .apple
        case .sense: .sense
        case .auto: senseInstalled ? .sense : .apple
        }
    }
}

@MainActor
final class Connectivity {
    private let monitor = NWPathMonitor()
    private(set) var offline = false
    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in self?.offline = path.status == .unsatisfied }
        }
        monitor.start(queue: .main)
    }
    deinit { monitor.cancel() }
}

extension VoiceInput {
    var samples: [Int16] {
        switch self {
        case .remote(let pcm), .keyboard(let pcm): pcm
        }
    }
}

struct RecognitionRoute: Sendable {
    // Show the actual cloud failure only when neither local engine can help.
    struct MissingLocalResources: Error {
        let reason: String

        func guidance(enhanced: Bool) -> String {
            let remedy = enhanced ? "安装听写资源或导入增强包" : "安装听写资源或恢复联网后重试"
            return "\(reason)，缺少中文听写资源。请\(remedy)"
        }
    }

    typealias Decode = @Sendable (Engine, [Int16]) async throws -> String
    let engine: Engine
    let offline: Bool
    /// A local engine to try after `engine` fails. Set only for the automatic local choice.
    var localFallback: Engine? = nil
    var decode: Decode = Self.decodeLocal
    var senseAvailable: @MainActor @Sendable () -> Bool = { SenseWorker.ready }
    let beginLocal: @MainActor @Sendable (Engine, String?) -> Bool

    static func budget(samples: Int) -> Duration {
        let extra = max(0, samples / 16_000 - 5)
        return .milliseconds(4500 + min(155, extra) * 100)
    }

    static func reason(_ error: Error) -> String? {
        if let network = error as? URLError {
            switch network.code {
            case .notConnectedToInternet: return "断网"
            case .timedOut: return "云端超时"
            case .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                .dataNotAllowed, .internationalRoamingOff, .callIsActive:
                return "网络不稳定"
            default: return nil
            }
        }
        let e = error as NSError
        guard e.domain == "QuickVoice" else { return nil }
        switch e.code {
        case 408, 429, 500...599: return "云端暂不可用"
        default: return nil
        }
    }

    func transcribe(_ input: VoiceInput, config: AppConfig, events: RecognitionEvents) async throws -> String {
        let reason: String?
        if engine == .cloud && !offline {
            var cloud = events
            cloud.asrBudget = Self.budget(samples: input.samples.count)
            do {
                return try await Transcriber.transcribe(input: input, config: config, events: cloud)
            } catch {
                try Task.checkCancellation()
                guard let why = Self.reason(error) else { throw error }
                reason = why
            }
        } else {
            try await events.checkPermission()
            reason = engine == .cloud ? "断网" : nil
        }
        // Use the same request ticket for every local attempt. Only a final
        // transcript crosses the publication boundary, outside the retry loop.
        let candidates: [Engine] =
            engine == .cloud ? [.apple, .sense] : [engine] + (localFallback.map { [$0] } ?? [])
        for candidate in candidates {
            try Task.checkCancellation()
            if candidate == .sense, !(await senseAvailable()) {
                try Task.checkCancellation()
                SenseWorker.releaseModel()
                if candidate != candidates.last { continue }
                throw SenseModel.Failure.missing
            }
            guard await beginLocal(candidate, reason) else { throw CancellationError() }
            let raw: String
            do {
                #if QV_SENSE_REUSE
                    raw = try await SenseWorker.$allowReuse.withValue(engine == .sense && candidate == .sense) {
                        try await decode(candidate, input.samples)
                    }
                #else
                    raw = try await decode(candidate, input.samples)
                #endif
                guard !raw.isEmpty else { throw LocalFailure.empty }
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || candidate == candidates.last { throw error }
                if candidates.last == .sense, !(await senseAvailable()) {
                    try Task.checkCancellation()
                    SenseWorker.releaseModel()
                    if let reason, (error as? LocalFailure) == .missing {
                        throw MissingLocalResources(reason: reason)
                    }
                    throw error
                }
                continue
            }
            try await events.accept(raw)
            return VocabStore.load().applyDirectReplacements(
                LocalCleanup.apply(LocalTypography.normalize(raw), mode: config.mode))
        }
        throw LocalFailure.interrupted
    }

    static func decodeLocal(_ engine: Engine, _ samples: [Int16]) async throws -> String {
        try Task.checkCancellation()
        switch engine {
        case .cloud: throw LocalFailure.unsupported
        case .sense: return try await SenseWorker().recognize(samples)
        case .apple:
            let session = LocalSession(
                speculate: false,
                hints: {
                    VocabStore.load().localHints(learned: PersonalLexicon.shared.active)
                })
            defer { session.cancel() }
            // SpeechPass.write feeds 200 ms packets. At most 300 queue entries for five minutes.
            for offset in stride(from: 0, to: samples.count, by: 16_000) {
                try Task.checkCancellation()
                if !session.push(Array(samples[offset..<min(samples.count, offset + 16_000)])) { break }
            }
            let response = try await session.end(deadline: .seconds(min(45, 4 + samples.count / 96_000)))
            guard response.frames == samples.count else { throw LocalFailure.overload }
            return response.original
        }
    }
}
