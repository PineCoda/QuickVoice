import Synchronization

struct CaseState: Sendable {
    var asr = "请把明天的会议安排发给我。"
    var polish = "请把明天的会议安排发给我。"
    var asrDelay = 1
    var polishDelay = 1
    var status = 200
    var polishStatus = 200
    var reason = "stop"
    var geminiPolish = false
    var geminiReason = "STOP"
    var tokenLimit = 0
    var chatModel = ""
    var wrapped = false
    var paths: [String] = []
    var bytes = 0
    var prompt = false
    var publicHint = false
    var privateHint = false
}
let state = Mutex(CaseState())
func observeMultipart(_ body: Data) {
    state.withLock { v in
        v.bytes = body.count
        v.publicHint = body.range(of: Data("Claude Code".utf8)) != nil
        v.privateHint = ["甲词", "义军", "益菌", "岳家军", "叶家军"].contains { body.range(of: Data($0.utf8)) != nil }
        v.prompt = body.range(of: Data(#"name="prompt""#.utf8)) != nil
    }
}
final class Stub: URLProtocol, @unchecked Sendable {
    let cancelled = Mutex(false)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let chat = url.path.hasSuffix("/chat/completions")
        let gemini = url.host == "generativelanguage.googleapis.com"
        precondition(chat || gemini || url.path.hasSuffix("/audio/transcriptions"))
        let s = state.withLock { v -> CaseState in
            v.paths.append(chat ? "chat" : gemini ? "gemini" : "asr")
            return v
        }
        if s.status == -1 {
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        let body: [String: Any] =
            chat
            ? ["choices": [["message": ["content": s.polish], "finish_reason": s.reason]]]
            : gemini
                ? ["candidates": [["finishReason": s.geminiReason, "content": ["parts": [["text": s.asr]]]]]]
                : ["text": s.asr]
        let data = try! JSONSerialization.data(withJSONObject: body)
        let response = HTTPURLResponse(
            url: url, statusCode: chat ? s.polishStatus : s.status, httpVersion: nil, headerFields: nil)!
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(chat ? s.polishDelay : s.asrDelay)) {
            [self] in
            guard !cancelled.withLock({ $0 }) else { return }
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { cancelled.withLock { $0 = true } }
}
func check(_ ok: Bool, _ line: Int = #line) {
    if !ok {
        print("FAILED line", line)
        exit(1)
    }
}
func snapshot() -> CaseState { state.withLock { $0 } }
func reset(_ edit: (inout CaseState) -> Void = { _ in }) {
    state.withLock {
        $0 = CaseState()
        edit(&$0)
    }
}
func ms(_ start: UInt64) -> Int { Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000) }

enum CloudHTTP {
    static func session(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration)
    }

    static func setJSON(_ body: [String: Any], on request: inout URLRequest) throws {
        let data = try JSONSerialization.data(withJSONObject: body)
        precondition(!String(decoding: data, as: UTF8.self).contains("LOCAL_ONLY_CANARY"))
        if let messages = body["messages"] as? [[String: String]] {
            state.withLock { v in
                v.tokenLimit = body["max_tokens"] as? Int ?? 0
                v.chatModel = body["model"] as? String ?? ""
                v.wrapped =
                    messages.last?["content"] == PolishGuard.delimited(v.asr)
                    && messages.first?["content"] == PolishGuard.instructions
            }
        }
        if let contents = body["contents"] as? [[String: Any]],
            let parts = contents.first?["parts"] as? [[String: Any]], let prompt = parts.first?["text"] as? String
        {
            state.withLock { $0.geminiPolish = prompt.contains(PolishGuard.instructions) }
        }
        request.httpBody = data
    }

    static func configuration() -> URLSessionConfiguration {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Stub.self]
        return cfg
    }

    static func setMultipart(_ body: Data, on request: inout URLRequest) {
        precondition(body.range(of: Data("LOCAL_ONLY_CANARY".utf8)) == nil)
        request.httpBody = body
        observeMultipart(body)
    }
}
