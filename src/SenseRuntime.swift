import CryptoKit
import Foundation
import Synchronization

/// The application pins the archive and each executable independently. No downloaded installer runs.
final class SenseRuntime: Sendable {
    static let archive = "sherpa-onnx-v2.0.4-osx-arm64-shared-no-tts-lib"
    // Keep library validation enabled. The distributed helper requires same-team libraries.
    #if QV_SIGNED_RUNTIME
        static let archiveBytes: Int64 = 9_169_064
        static let archiveHash = "88a46f07e2cb0faa182828232e556e7d997553468f6470a35d656b17b52d4b02"
        static let libraries = [
            ("libonnxruntime.dylib", 28_775_248, "02d529fd4446ffdf4d0cdbf92d063fd47694392e4ea5d3ab212038e01b90c0ea"),
            (
                "libsherpa-onnx-c-api.dylib", 6_306_608,
                "ced5a3a3cf1ed2503c9974613fdd5803fc86bd9d78b11e85e468a831fd6cd490"
            ),
        ]
    #else
        static let archiveBytes: Int64 = 9_360_453
        static let archiveHash = "2862e2cbd00c5a94e1a939b48f56b9d15f3a7361535e63deb92937d1928539b5"
        static let libraries = [
            ("libonnxruntime.dylib", 28_775_120, "3567d114f7299d559993e536d605a6f46d7bc9d2542004accc80ee9bf5457f0b"),
            (
                "libsherpa-onnx-c-api.dylib", 6_306_464,
                "5c25bff7285fecacdbbb0a6b7be4e9eb3240b9e234adf9f00c34823992f88505"
            ),
        ]
    #endif
    static let shared = SenseRuntime(
        base: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/QuickVoice Community/Runtimes"),
        contents: SenseWorker.contents)
    let base: URL
    let contents: URL
    private let installing = Mutex(false)
    private let checked = Mutex<[URL: (Stamp, Bool)]>([:])
    private var fm: FileManager { .default }
    private let bundled: Bool
    private let key: String
    private let helperHash: String
    private let helperSize: Int
    private static let helper = "Helpers/QuickVoiceSense"
    private var root: URL { base.appendingPathComponent(key) }

    init(base: URL, contents: URL) {
        self.base = base
        self.contents = contents
        bundled = SenseWorker.hasRuntime(in: contents)
        let data = (try? Data(contentsOf: contents.appendingPathComponent(Self.helper))) ?? Data()
        helperSize = data.count
        helperHash = Self.sha(data)
        key = "arm64-v2.0.4-" + helperHash
    }

    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let seconds: Int
        let nanos: Int
        init?(_ file: URL, size: Int) {
            var s = stat()
            guard lstat(file.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_uid == geteuid(),
                s.st_nlink == 1, s.st_size == size, s.st_mode & 0o022 == 0
            else { return nil }
            device = s.st_dev
            inode = s.st_ino
            seconds = s.st_ctimespec.tv_sec
            nanos = s.st_ctimespec.tv_nsec
        }
    }

    private func privateDirectory(_ url: URL) -> Bool {
        var s = stat()
        return lstat(url.path, &s) == 0 && s.st_mode & S_IFMT == S_IFDIR && s.st_uid == geteuid()
            && s.st_mode & 0o077 == 0 && url.resolvingSymlinksInPath().path == url.standardizedFileURL.path
    }

    private func valid(_ directory: URL, verify: Bool, requireKnown: Bool = false) -> Bool {
        guard helperSize > 0, privateDirectory(directory),
            privateDirectory(directory.appendingPathComponent("Helpers")),
            privateDirectory(directory.appendingPathComponent("Frameworks")),
            fm.isExecutableFile(atPath: directory.appendingPathComponent(Self.helper).path)
        else { return false }
        let files = [(Self.helper, helperSize, helperHash)] + Self.libraries.map { ("Frameworks/" + $0.0, $0.1, $0.2) }
        for (path, size, hash) in files {
            let url = directory.appendingPathComponent(path)
            guard let stamp = Stamp(url, size: size) else { return false }
            let cached = checked.withLock { $0[url] }
            if let cached, cached.0 == stamp {
                if !cached.1 { return false }
                continue
            }
            if !verify {
                if cached != nil || requireKnown { return false }
                continue
            }
            let valid = (try? Data(contentsOf: url)).map { Self.sha($0) == hash } == true
            guard stamp == Stamp(url, size: size) else { return false }
            if directory == root { checked.withLock { $0[url] = (stamp, valid) } }
            if !valid { return false }
        }
        return true
    }

    var available: Bool { bundled || (privateDirectory(base) && valid(root, verify: false)) }

    // Metadata-only UI check. Hashing stays on the background verification path.
    var pending: Bool { !bundled && available && !valid(root, verify: false, requireKnown: true) }

    func verifiedRoot() throws -> URL {
        if bundled { return contents }
        guard privateDirectory(base), valid(root, verify: true) else { throw SenseModel.Failure.missing }
        return root
    }

    private func unpack(_ data: Data, to stage: URL) throws {
        guard data.count == Self.archiveBytes, Self.sha(data) == Self.archiveHash else {
            throw SenseModel.Failure.invalid
        }
        let helpers = stage.appendingPathComponent("Helpers")
        let libs = stage.appendingPathComponent("Frameworks")
        for folder in [helpers, libs] {
            try fm.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        let helper = stage.appendingPathComponent(Self.helper)
        try fm.copyItem(at: contents.appendingPathComponent(Self.helper), to: helper)
        try fm.setAttributes([.posixPermissions: 0o500], ofItemAtPath: helper.path)
        // Extract only two named streams from the already pinned archive. No archive paths are created.
        let archive = stage.appendingPathComponent("runtime.tar.bz2")
        try data.write(to: archive, options: .withoutOverwriting)
        defer { try? fm.removeItem(at: archive) }
        for (name, _, _) in Self.libraries {
            try Task.checkCancellation()
            let dest = libs.appendingPathComponent(name)
            guard fm.createFile(atPath: dest.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw SenseModel.Failure.invalid
            }
            let tar = Process()
            tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            tar.arguments = ["-xOf", archive.path, Self.archive + "/lib/" + name]
            tar.environment = [:]
            let out = try FileHandle(forWritingTo: dest)
            defer { try? out.close() }
            tar.standardOutput = out
            tar.standardError = FileHandle.nullDevice
            try tar.run()
            tar.waitUntilExit()
            guard tar.terminationStatus == 0 else { throw SenseModel.Failure.invalid }
        }
    }

    // Pay the first loader check during installation and reject an unusable runtime
    // before publishing it. No microphone, PCM, credentials or model are passed.
    private func checkLoader(in directory: URL) throws {
        let check = Process()
        check.executableURL = directory.appendingPathComponent(Self.helper)
        check.currentDirectoryURL = contents.appendingPathComponent("Resources/SenseVoice")
        check.arguments = ["--check-runtime"]
        check.environment = [:]
        check.standardInput = FileHandle.nullDevice
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        try check.run()
        check.waitUntilExit()
        guard check.terminationReason == .exit, check.terminationStatus == 0 else { throw SenseModel.Failure.invalid }
    }

    func install(
        from local: URL?, configuration: URLSessionConfiguration = .ephemeral,
        progress: @escaping SenseModel.Progress
    ) async throws {
        if bundled { return }
        guard
            installing.withLock({ busy in
                if busy { return false }
                busy = true
                return true
            })
        else { throw SenseModel.Failure.busy }
        defer { installing.withLock { $0 = false } }
        if (try? verifiedRoot()) != nil { return }
        try Task.checkCancellation()
        guard helperSize > 0, base.resolvingSymlinksInPath().path == base.standardizedFileURL.path else {
            throw SenseModel.Failure.invalid
        }
        try fm.createDirectory(at: base, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard privateDirectory(base) else { throw SenseModel.Failure.invalid }
        let stage = base.appendingPathComponent(".incoming-" + UUID().uuidString)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var discard = true
        defer { if discard { try? fm.removeItem(at: stage) } }
        let file = local ?? stage.appendingPathComponent("download")
        if local == nil {
            try await ModelTransfer.fetch(
                to: file, mirror: .runtime, limit: Self.archiveBytes, configuration: configuration, progress: progress)
        }
        var s = stat()
        guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
            lstat(file.path, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size == Self.archiveBytes
        else { throw SenseModel.Failure.invalid }
        try Task.checkCancellation()
        try unpack(Data(contentsOf: file), to: stage)
        if local == nil { try fm.removeItem(at: file) }
        guard valid(stage, verify: true) else { throw SenseModel.Failure.invalid }
        try Task.checkCancellation()
        try checkLoader(in: stage)
        try Task.checkCancellation()
        if (try? verifiedRoot()) != nil { return }
        if fm.fileExists(atPath: root.path) {
            guard privateDirectory(root) else { throw SenseModel.Failure.invalid }
            guard renamex_np(stage.path, root.path, UInt32(RENAME_SWAP)) == 0 else { throw SenseModel.Failure.busy }
            // Preserve the displaced tree, including any unfamiliar files.
            discard = false
            try? fm.moveItem(at: stage, to: base.appendingPathComponent(".replaced-" + UUID().uuidString))
        } else {
            try fm.moveItem(at: stage, to: root)
        }
        _ = try verifiedRoot()
    }
}

enum SensePack {
    enum Failure: Error, LocalizedError {
        case runtime
        var errorDescription: String? { "运行库安装失败，请检查网络或导入完整增强包" }
    }

    static func install(
        from input: URL?, mirror: SenseModel.Mirror, configuration: URLSessionConfiguration = .ephemeral,
        progress: @escaping SenseModel.Progress
    ) async throws {
        guard SenseWorker.supported else { throw Failure.runtime }
        let folder = input?.pathExtension.lowercased() == "qvsense" ? input : nil
        let model = SenseModel.shared
        let runtime = SenseRuntime.shared
        let file = folder?.appendingPathComponent("model.int8.onnx") ?? input
        let needRuntime = !runtime.available
        if input == nil || folder != nil {
            let existing = model.status != .missing
            let verified = (try? model.verifiedFile()) != nil
            if existing && !verified && input == nil { throw SenseModel.Failure.invalid }
            let weight = verified ? 99 : 4
            do {
                try await runtime.install(
                    from: folder?.appendingPathComponent("runtime.tar.bz2"), configuration: configuration
                ) {
                    progress($0 * weight / 100)
                }
            } catch is CancellationError { throw CancellationError() } catch { throw Failure.runtime }
        } else if runtime.pending {
            // A model-only import may be the first use of an existing runtime.
            // Verify it locally without downloading anything or rejecting valid weights.
            _ = try? runtime.verifiedRoot()
        }
        try Task.checkCancellation()
        try await model.install(from: file, mirror: mirror, configuration: configuration) {
            progress(needRuntime && (input == nil || folder != nil) ? 4 + $0 * 96 / 100 : $0)
        }
    }
}
