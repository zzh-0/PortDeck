import Foundation

struct DefaultHTTPProbe: HTTPProbing {
    func probe(port: Int, preferredScheme: WebScheme) async -> URL? {
        guard (1...65_535).contains(port) else { return nil }
        return await probe(socket: "127.0.0.1:\(port)", preferredScheme: preferredScheme)
    }

    func probe(endpoint: ListeningEndpoint, preferredScheme: WebScheme) async -> URL? {
        guard let socket = endpoint.localSocketAddress else { return nil }
        return await probe(socket: socket, preferredScheme: preferredScheme)
    }

    private func probe(socket: String, preferredScheme: WebScheme) async -> URL? {
        let schemes: [String]
        switch preferredScheme {
        case .automatic: schemes = ["http", "https"]
        case .http: schemes = ["http"]
        case .https: schemes = ["https"]
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.connectionProxyDictionary = [:]
        configuration.timeoutIntervalForResource = 1
        let session = URLSession(configuration: configuration, delegate: ProbeDelegate(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }

        for scheme in schemes {
            guard !Task.isCancelled, let url = URL(string: "\(scheme)://\(socket)") else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 1)
            request.httpMethod = "HEAD"
            do {
                let (_, response) = try await session.data(for: request)
                if response is HTTPURLResponse { return url }
            } catch {
                continue
            }
        }
        return nil
    }
}

private final class ProbeDelegate: NSObject, URLSessionTaskDelegate {
    // The 3xx response already proves the listener speaks HTTP. Only a user
    // opening the page in their browser should ever follow its Location.
    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
    ) async -> URLRequest? { nil }
}
