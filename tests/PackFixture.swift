import Foundation
import Synchronization

final class PackHTTP: URLProtocol, @unchecked Sendable {
    static let files = Mutex([String]())
    static let mode = Mutex("invalid")
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let url = request.url!
        let lib = url == SenseModel.Mirror.runtime.url
        precondition(lib || url == SenseModel.source || url == SenseModel.Mirror.modelScope.url)
        precondition(
            request.httpMethod == "GET" && request.httpBody == nil
                && request.value(forHTTPHeaderField: "Authorization") == nil)
        let name = lib ? "runtime.tar.bz2" : "model.int8.onnx"
        Self.files.withLock { $0.append(name) }
        let state = Self.mode.withLock { $0 }
        if state == "stall" { return }
        let data =
            state == "invalid"
            ? Data(repeating: 0, count: Int(SenseRuntime.archiveBytes))
            : try! Data(
                contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent(name),
                options: .mappedIfSafe)
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(
                url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Length": String(data.count)])!,
            cacheStoragePolicy: .notAllowed)
        for offset in stride(from: 0, to: data.count, by: 1_048_576) {
            client?.urlProtocol(self, didLoad: data.subdata(in: offset..<min(data.count, offset + 1_048_576)))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
@main enum TestPack {
    static func main() async throws {
        if CommandLine.arguments.count == 2 {
            precondition(!SenseWorker.supported)
        }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PackHTTP.self]
        let runtime = SenseRuntime.shared
        #if QV_SIGNED_RUNTIME
            precondition(SenseRuntime.archiveBytes == 9_169_064)
            precondition(SenseModel.Mirror.runtime.url.lastPathComponent == "QuickVoice-runtime-2.0.4-arm64.tar.bz2")
        #else
            precondition(SenseRuntime.archiveBytes == 9_360_453)
        #endif
        let fm = FileManager.default
        precondition(ModelTransfer.allowed(SenseModel.Mirror.runtime.url, mirror: .runtime))
        precondition(
            ModelTransfer.allowed(URL(string: "https://release-assets.githubusercontent.com/file"), mirror: .runtime))
        for url in [
            "https://github.com/untrusted", "http://release-assets.githubusercontent.com",
            "https://release-assets.githubusercontent.com.example.com", "https://huggingface.co/",
        ] {
            precondition(!ModelTransfer.allowed(URL(string: url), mirror: .runtime))
        }
        precondition(!SenseWorker.ready)
        do {
            try await runtime.install(from: nil, configuration: cfg) { _ in }
            fatalError("bad hash accepted")
        } catch SenseModel.Failure.invalid {}
        PackHTTP.mode.withLock { $0 = "stall" }
        let job = Task { try await runtime.install(from: nil, configuration: cfg) { _ in } }
        for _ in 0..<200 where PackHTTP.files.withLock({ $0.count }) < 2 { try await Task.sleep(for: .milliseconds(5)) }
        do {
            try await runtime.install(from: nil, configuration: cfg) { _ in }
            fatalError("parallel install")
        } catch SenseModel.Failure.busy {}
        job.cancel()
        do {
            try await job.value
            fatalError("cancel ignored")
        } catch is CancellationError {}
        let left = try fm.contentsOfDirectory(atPath: runtime.base.path)
        precondition(left.isEmpty && !runtime.available)
        print("PASS pinned runtime host, invalid archive, cancellation, duplicate install and staging cleanup")
        guard CommandLine.arguments.count > 2 else { return }
        PackHTTP.mode.withLock { $0 = "ok" }
        PackHTTP.files.withLock { $0 = [] }
        let pack = URL(fileURLWithPath: CommandLine.arguments[2])
        let mode = CommandLine.arguments[3]
        if mode == "reuse" {
            try await SensePack.install(
                from: pack.appendingPathComponent("model.int8.onnx"), mirror: .huggingFace, configuration: cfg
            ) { _ in }
            precondition(!SenseWorker.ready && SenseModel.shared.available)
        }
        try await SensePack.install(from: mode == "offline" ? pack : nil, mirror: .modelScope, configuration: cfg) {
            _ in
        }
        precondition(SenseWorker.ready)
        let requests = PackHTTP.files.withLock { $0 }
        precondition(
            requests
                == (mode == "offline"
                    ? [] : mode == "reuse" ? ["runtime.tar.bz2"] : ["runtime.tar.bz2", "model.int8.onnx"]))
        let cold = SenseRuntime(base: runtime.base, contents: runtime.contents)
        precondition(cold.pending && cold.available)
        let root = try runtime.verifiedRoot()
        let coldRoot = try cold.verifiedRoot()
        precondition(root == coldRoot && !cold.pending && cold.available)
        let model = try SenseModel.shared.verifiedFile()
        let raw = FileHandle.standardInput.readDataToEndOfFile()
        var pcm = [Int16](repeating: 0, count: raw.count / 2)
        _ = pcm.withUnsafeMutableBytes { raw.copyBytes(to: $0) }
        let answer = try await SenseWorker().recognize(pcm)
        precondition(answer.contains("明天") && answer.contains("开会"))
        let lib = root.appendingPathComponent("Frameworks/libonnxruntime.dylib")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lib.path)
        let f = try FileHandle(forWritingTo: lib)
        try f.write(contentsOf: Data([0]))
        try f.close()
        do {
            _ = try runtime.verifiedRoot()
            fatalError("mutation")
        } catch SenseModel.Failure.missing {}
        precondition(!runtime.available)
        let fresh = SenseRuntime(base: runtime.base, contents: runtime.contents)
        do {
            _ = try fresh.verifiedRoot()
            fatalError("corrupt first use")
        } catch SenseModel.Failure.missing {}
        precondition(!fresh.available && !fresh.pending)
        try await runtime.install(from: pack.appendingPathComponent("runtime.tar.bz2")) { _ in }
        let reused = try SenseModel.shared.verifiedFile()
        precondition(reused == model)
        let helper = root.appendingPathComponent("Helpers/QuickVoiceSense")
        try fm.removeItem(at: helper)
        try fm.createSymbolicLink(
            at: helper, withDestinationURL: SenseWorker.contents.appendingPathComponent("Helpers/QuickVoiceSense"))
        precondition(!runtime.available)
        print("PASS", mode, "pack, native synthetic speech, mutation, repair, model reuse and helper symlink")
    }
}
