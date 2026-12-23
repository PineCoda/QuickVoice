import Foundation

/// API calls use the system network settings and never follow redirects with credentials.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

enum CloudHTTP {
    static func configuration() -> URLSessionConfiguration { .ephemeral }

    static func session(configuration: URLSessionConfiguration) -> URLSession {
        URLSession(configuration: configuration, delegate: NoRedirect(), delegateQueue: nil)
    }

    static func setJSON(_ body: [String: Any], on request: inout URLRequest) throws {
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
    }

    static func setMultipart(_ body: Data, on request: inout URLRequest) {
        request.httpBody = body
    }
}
