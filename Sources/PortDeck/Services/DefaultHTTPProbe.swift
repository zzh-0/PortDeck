import Foundation

struct DefaultHTTPProbe: HTTPProbing {
    func probe(port: Int, preferredScheme: WebScheme) async -> URL? {
        let schemes: [String]
        switch preferredScheme {
        case .automatic: schemes = ["http", "https"]
        case .http: schemes = ["http"]
        case .https: schemes = ["https"]
        }

        for scheme in schemes {
            guard let url = URL(string: "\(scheme)://127.0.0.1:\(port)") else { continue }
            var request = URLRequest(url: url, timeoutInterval: 1)
            request.httpMethod = "HEAD"
            do {
                _ = try await URLSession.shared.data(for: request)
                return url
            } catch {
                continue
            }
        }
        return nil
    }
}
