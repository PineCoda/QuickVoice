import CryptoKit
import Foundation
import Synchronization

final class OfflineHTTP: URLProtocol, @unchecked Sendable {
    static let calls = Mutex(0)
    static let mirrorCalls = Mutex(0)
    static let scenario = Mutex("ok")
    static let bytes = Data(repeating: 43, count: 8192)
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(
            [SenseModel.source, SenseModel.Mirror.modelScope.url].contains(request.url) && request.httpMethod == "GET")
        precondition(request.httpBody == nil && request.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(request.value(forHTTPHeaderField: "Cookie") == nil)
        Self.calls.withLock { $0 += 1 }
        if request.url == SenseModel.Mirror.modelScope.url { Self.mirrorCalls.withLock { $0 += 1 } }
        let mode = Self.scenario.withLock { $0 }
        if mode == "stall" { return }
        if mode == "offline" {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        var data = Self.bytes
        if mode == "corrupt" { data[0] = 1 }
        if mode == "short" { data.removeLast() }
        if mode == "oversized" { data.append(0) }
        let response = HTTPURLResponse(
            url: request.url!, statusCode: mode == "http" ? 404 : 200, httpVersion: nil,
            headerFields: ["Content-Length": String(data.count)])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main enum ModelFixture {
    static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: fm.currentDirectoryPath).resolvingSymlinksInPath()
        let dir = root.appendingPathComponent("Models", isDirectory: true)
        let digest = SHA256.hash(data: OfflineHTTP.bytes).map { String(format: "%02x", $0) }.joined()
        let model = SenseModel(directory: dir, length: Int64(OfflineHTTP.bytes.count), hash: digest)
        precondition(!model.available)
        let alternate = SenseModel.Mirror.modelScope.url
        precondition(ModelTransfer.allowed(alternate, mirror: .modelScope))
        precondition(!ModelTransfer.allowed(alternate))
        precondition(!ModelTransfer.allowed(SenseModel.source, mirror: .modelScope))
        precondition(ModelTransfer.allowed(URL(string: "https://cdn-lfs-cn-1.modelscope.cn/file"), mirror: .modelScope))
        precondition(
            !ModelTransfer.allowed(URL(string: "https://cdn-lfs-cn-1.modelscope.cn.invalid/file"), mirror: .modelScope))
        precondition(ModelTransfer.allowed(SenseModel.source))
        precondition(ModelTransfer.allowed(URL(string: "https://us.aws.cdn.hf.co/a")))
        for url in [
            "http://huggingface.co", "https://invalid.example", "https://huggingface.co.invalid.example",
            "https://user@huggingface.co/", "https://huggingface.co:9000",
        ] {
            precondition(!ModelTransfer.allowed(URL(string: url)))
        }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineHTTP.self]
        for mode in ["offline", "http", "short", "oversized", "corrupt"] {
            OfflineHTTP.scenario.withLock { $0 = mode }
            do {
                try await model.install(configuration: config)
                fatalError("invalid payload published")
            } catch {}
            let leftovers = try fm.contentsOfDirectory(atPath: dir.path)
            precondition(!model.available && leftovers.isEmpty)
        }
        OfflineHTTP.scenario.withLock { $0 = "stall" }
        let inflight = Task { try await model.install(configuration: config) }
        while OfflineHTTP.calls.withLock({ $0 }) < 6 { try await Task.sleep(for: .milliseconds(5)) }
        do {
            try await model.install(configuration: config)
            fatalError("duplicate transfer")
        } catch SenseModel.Failure.busy {}
        inflight.cancel()
        do {
            _ = try await inflight.value
            fatalError("ignored cancellation")
        } catch is CancellationError {}
        let leftovers = try fm.contentsOfDirectory(atPath: dir.path)
        precondition(!model.available && leftovers.isEmpty)
        OfflineHTTP.scenario.withLock { $0 = "ok" }
        let progress = Mutex<[Int]>([])
        try await model.install(configuration: config) { value in progress.withLock { $0.append(value) } }
        let file = try model.verifiedFile()
        precondition(model.available && progress.withLock({ $0.last }) == 100)
        try await model.install(configuration: config)
        precondition(OfflineHTTP.calls.withLock({ $0 }) == 7)
        var damaged = OfflineHTTP.bytes
        damaged[5] = 3
        // A cold reader must reject corrupt bytes even within one filesystem tick.
        let originalDate = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try damaged.write(to: file)
        let cold = SenseModel(directory: dir, length: Int64(damaged.count), hash: digest)
        do {
            _ = try cold.verifiedFile()
            fatalError("cold reader trusted corrupt bytes")
        } catch SenseModel.Failure.missing {}
        // The warm cache uses metadata. HFS+ timestamps may advance only once per second.
        let modified = try fm.attributesOfItem(atPath: file.path)[.modificationDate] as? Date
        if modified == originalDate {
            try await Task.sleep(for: .milliseconds(1100))
            try damaged.write(to: file)
        }
        precondition(model.status == .pending && !model.available)
        do {
            _ = try model.verifiedFile()
            fatalError("changed payload trusted")
        } catch SenseModel.Failure.missing {}
        precondition(!model.available)
        precondition(model.status == .missing)
        let old = root.appendingPathComponent("Legacy.app")
        let existing = old.appendingPathComponent("Contents/Resources/SenseVoice/model.int8.onnx")
        try fm.createDirectory(at: existing.deletingLastPathComponent(), withIntermediateDirectories: true)
        try OfflineHTTP.bytes.write(to: existing)
        let alias = root.appendingPathComponent("bad.onnx")
        try fm.createSymbolicLink(at: alias, withDestinationURL: existing)
        do {
            try await model.install(from: alias)
            fatalError("symlink accepted")
        } catch SenseModel.Failure.invalid {}
        try await model.install(from: old)
        let replacement = try model.verifiedFile()
        let original = try Data(contentsOf: existing)
        let retained = try Data(contentsOf: file)
        precondition(replacement != file && retained == damaged && original == OfflineHTTP.bytes)
        precondition(OfflineHTTP.calls.withLock({ $0 }) == 7)
        let other = SenseModel(
            directory: root.appendingPathComponent("mirror"), length: Int64(OfflineHTTP.bytes.count), hash: digest)
        OfflineHTTP.scenario.withLock { $0 = "corrupt" }
        do {
            try await other.install(mirror: .modelScope, configuration: config)
            fatalError("unverified mirror")
        } catch {}
        precondition(!other.available)
        OfflineHTTP.scenario.withLock { $0 = "ok" }
        try await other.install(mirror: .modelScope, configuration: config)
        precondition(other.available && OfflineHTTP.mirrorCalls.withLock { $0 } == 2)
        print("PASS separate ModelScope redirects and shared integrity checks")
        print(
            "PASS model GET, redirects, corrupt/truncated/oversized, offline, HTTP, cancel, single transfer, dedup, mutation, symlink, legacy import"
        )
    }
}
