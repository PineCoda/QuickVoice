import CryptoKit
import Foundation
import Synchronization

/// Model data is installed independently so existing verified weights survive engine upgrades.
final class SenseModel: Sendable {
    static let shared = SenseModel(
        directory: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(
                "Library/Application Support/QuickVoice Community/Models/SenseVoice-20240717", isDirectory: true))
    static let source = URL(
        string:
            "https://huggingface.co/csukuangfj/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/2365baeacb507f821a0c8120fcee3d484dba7a07/model.int8.onnx"
    )!
    enum Mirror: Sendable {
        case huggingFace, modelScope, runtime
        var url: URL {
            switch self {
            case .huggingFace: SenseModel.source
            case .runtime:
                #if QV_SIGNED_RUNTIME
                    URL(
                        string:
                            "https://github.com/PineCoda/QuickVoice/releases/download/v2.5.21-rc.2/QuickVoice-runtime-2.0.4-arm64.tar.bz2"
                    )!
                #else
                    URL(
                        string:
                            "https://github.com/k2-fsa/sherpa-onnx/releases/download/v2.0.4/sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib.tar.bz2"
                    )!
                #endif
            case .modelScope:
                URL(
                    string:
                        "https://modelscope.cn/models/WEAAEW/sherpa-onnx-sense-voice-zh-en-ja-ko-yue-2024-07-17/resolve/860e3f03644fb4d979bfd93c4ef345c93c0feaf8/model.int8.onnx"
                )!
            }
        }
    }
    static let bytes: Int64 = 239_233_841
    static let digest = "c71f0ce00bec95b07744e116345e33d8cbbe08cef896382cf907bf4b51a2cd51"

    enum Failure: Error, LocalizedError {
        case invalid, busy, network, missing
        var errorDescription: String? {
            switch self {
            case .invalid: "模型校验不通过，请选择匹配的 INT8 文件或重试下载"
            case .busy: "已有模型任务在进行"
            case .network: "下载未完成，请重试或从本机导入"
            case .missing: "增强包还没装好，请在设置里下载或导入"
            }
        }
    }

    private let directory: URL
    private let length: Int64
    private let hash: String
    private let installing = Mutex(false)
    private let known = Mutex<[Stamp: Bool]>([:])

    init(directory: URL, length: Int64 = bytes, hash: String = digest) {
        self.directory = directory
        self.length = length
        self.hash = hash
    }

    private struct Stamp: Hashable {
        let inode: UInt64
        let modified: Int
        let nanos: Int
        let changed: Int
        let changeNanos: Int
    }

    private func stamp(_ file: URL) -> Stamp? {
        var s = stat()
        guard lstat(file.path, &s) == 0, (s.st_mode & S_IFMT) == S_IFREG, s.st_size == length else { return nil }
        return Stamp(
            inode: s.st_ino, modified: s.st_mtimespec.tv_sec, nanos: s.st_mtimespec.tv_nsec,
            changed: s.st_ctimespec.tv_sec, changeNanos: s.st_ctimespec.tv_nsec)
    }

    private var candidates: [URL] {
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else {
            return []
        }
        return
            (try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles))?.filter {
                $0.lastPathComponent.hasPrefix("sense-") && $0.pathExtension == "onnx"
            } ?? []
    }

    enum Status { case missing, pending, verified }

    // Stat only. An unchanged size is not proof of integrity.
    var status: Status {
        var result = Status.missing
        for url in candidates {
            guard let id = stamp(url) else { continue }
            switch known.withLock({ $0[id] }) {
            case true: return .verified
            case nil: result = .pending
            default: continue
            }
        }
        return result
    }

    var available: Bool { status == .verified }

    private func validate(_ url: URL) throws -> Bool {
        guard let id = stamp(url) else { return false }
        if let valid = known.withLock({ $0[id] }) { return valid }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        var sha = SHA256()
        var size: Int64 = 0
        // Drain Foundation's temporary objects per chunk, also on detached workers.
        while let data = try autoreleasepool(invoking: { try input.read(upToCount: 1_048_576) }), !data.isEmpty {
            try Task.checkCancellation()
            size += Int64(data.count)
            if size > length { return false }
            sha.update(data: data)
        }
        guard id == stamp(url), size == length else { return false }
        let valid = sha.finalize().map { String(format: "%02x", $0) }.joined() == hash
        known.withLock { $0[id] = valid }
        return valid
    }

    func verifiedFile() throws -> URL {
        for file in candidates {
            try Task.checkCancellation()
            guard let id = stamp(file) else { continue }
            do {
                if try validate(file) { return file }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                known.withLock { $0[id] = false }
            }
        }
        try Task.checkCancellation()
        throw Failure.missing
    }

    typealias Progress = @Sendable (Int) -> Void

    /// Publish a new file only after validation. Never overwrite an existing model or an import source.
    func install(
        from input: URL? = nil, mirror: Mirror = .huggingFace, configuration: URLSessionConfiguration = .ephemeral,
        progress: @escaping Progress = { _ in }
    ) async throws {
        guard
            installing.withLock({ active in
                if active { return false }
                active = true
                return true
            })
        else { throw Failure.busy }
        defer { installing.withLock { $0 = false } }
        try Task.checkCancellation()
        if (try? verifiedFile()) != nil { return }
        try Task.checkCancellation()
        let fm = FileManager.default
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw Failure.invalid
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = UUID().uuidString
        let staging = directory.appendingPathComponent(".incoming-" + id)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: staging) }
        let file = staging.appendingPathComponent("model.part")
        if let input {
            let source =
                input.pathExtension.lowercased() == "app"
                ? input.appendingPathComponent("Contents/Resources/SenseVoice/model.int8.onnx") : input
            guard stamp(source) != nil, source.resolvingSymlinksInPath().path == source.standardizedFileURL.path else {
                throw Failure.invalid
            }
            try fm.copyItem(at: source, to: file)
        } else {
            try await ModelTransfer.fetch(
                to: file, mirror: mirror, limit: length, configuration: configuration, progress: progress)
        }
        try Task.checkCancellation()
        progress(100)
        guard try validate(file) else { throw Failure.invalid }
        try Task.checkCancellation()
        let destination = directory.appendingPathComponent("sense-\(id).onnx")
        try fm.moveItem(at: file, to: destination)
        guard try validate(destination) else { throw Failure.invalid }
    }
}
