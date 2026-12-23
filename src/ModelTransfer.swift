import Foundation

/// A single unauthenticated GET. Only the selected source and its specific HTTPS CDN may receive redirects.
final class ModelTransfer: NSObject, URLSessionDownloadDelegate, Sendable {
    let mirror: SenseModel.Mirror
    let limit: Int64
    let progress: SenseModel.Progress
    let destination: URL
    let output: AsyncThrowingStream<Void, Error>.Continuation

    init(
        to destination: URL, mirror: SenseModel.Mirror, limit: Int64, progress: @escaping SenseModel.Progress,
        output: AsyncThrowingStream<Void, Error>.Continuation
    ) {
        self.mirror = mirror
        self.limit = limit
        self.progress = progress
        self.destination = destination
        self.output = output
    }

    static func allowed(_ url: URL?, mirror: SenseModel.Mirror = .huggingFace) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, let host = url.host?.lowercased()
        else { return false }
        if mirror == .runtime {
            return url == mirror.url || host == "release-assets.githubusercontent.com"
        }
        if mirror == .modelScope {
            return host == "modelscope.cn" || host == "cdn-lfs-cn-1.modelscope.cn"
        }
        return host == "huggingface.co" || host.hasSuffix(".cdn.hf.co") || host == "cas-bridge.xethub.hf.co"
    }

    static func fetch(
        to file: URL, mirror: SenseModel.Mirror, limit: Int64, configuration: URLSessionConfiguration,
        progress: @escaping SenseModel.Progress
    ) async throws {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 35
        configuration.timeoutIntervalForResource = 1200
        let (stream, sink) = AsyncThrowingStream<Void, Error>.makeStream()
        let delegate = ModelTransfer(to: file, mirror: mirror, limit: limit, progress: progress, output: sink)
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let download = session.downloadTask(with: mirror.url)
        try Task.checkCancellation()
        download.resume()
        for try await _ in stream {
            try Task.checkCancellation()
            return
        }
        try Task.checkCancellation()
        throw SenseModel.Failure.network
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(Self.allowed(request.url, mirror: mirror) ? request : nil)
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard totalBytesWritten <= limit, totalBytesExpectedToWrite <= limit else {
            downloadTask.cancel()
            output.finish(throwing: SenseModel.Failure.invalid)
            return
        }
        let percent = Int(totalBytesWritten * 100 / limit)
        if percent != Int((totalBytesWritten - bytesWritten) * 100 / limit) { progress(min(99, percent)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let response = downloadTask.response as? HTTPURLResponse, response.statusCode == 200,
            Self.allowed(response.url, mirror: mirror)
        else {
            output.finish(throwing: SenseModel.Failure.network)
            return
        }
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            output.yield(())
            output.finish()
        } catch { output.finish(throwing: error) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if error != nil { output.finish(throwing: SenseModel.Failure.network) }
    }
}
