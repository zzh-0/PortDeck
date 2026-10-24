import Foundation

struct OllamaHTTPManager: OllamaManaging {
    let baseURL: URL
    private let session: URLSession

    init(baseURL: URL = URL(string: "http://127.0.0.1:11434")!, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    static var modelsDirectory: URL {
        if let configured = ProcessInfo.processInfo.environment["OLLAMA_MODELS"],
           !configured.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: configured).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ollama", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)
    }

    func checkAvailability() async -> Bool {
        (try? await request(path: "/api/tags", method: "GET")) != nil
    }

    func listModels() async throws -> [OllamaModel] {
        let data = try await request(path: "/api/tags", method: "GET")
        return try Self.decodeTags(data)
    }

    func showModel(name: String) async throws -> OllamaModel {
        let data = try await request(path: "/api/show", method: "POST", body: ["name": name])
        return try Self.decodeShow(data, name: name)
    }

    func pullModel(name: String) -> AsyncThrowingStream<OllamaPullProgress, Error> {
        stream(path: "/api/pull", body: ["name": name]) { object in
            let status = object["status"] as? String ?? ""
            let completed = (object["completed"] as? NSNumber)?.int64Value
            let total = (object["total"] as? NSNumber)?.int64Value
            let errorMessage = object["error"] as? String
            return OllamaPullProgress(
                modelName: name,
                status: status,
                completed: completed,
                total: total,
                errorMessage: errorMessage,
                isFinished: errorMessage != nil || status == "success"
            )
        }
    }

    func deleteModel(name: String) async throws {
        _ = try await request(path: "/api/delete", method: "DELETE", body: ["name": name])
    }

    func chat(model: String, messages: [OllamaChatMessage]) -> AsyncThrowingStream<String, Error> {
        stream(path: "/api/chat", body: ["model": model, "messages": messages.map { ["role": $0.role, "content": $0.content] }, "stream": true]) { object in
            if let error = object["error"] as? String { throw OllamaError.server(error) }
            guard let message = object["message"] as? [String: Any],
                  let content = message["content"] as? String else { return "" }
            return content
        }
    }

    private func request(path: String, method: String, body: [String: Any]? = nil) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = method
        request.timeoutInterval = 10
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let message = String(data: data, encoding: .utf8) ?? "HTTP 请求失败"
            throw OllamaError.requestFailed(message)
        }
        return data
    }

    private func stream<T>(path: String, body: [String: Any], transform: @escaping ([String: Any]) throws -> T) -> AsyncThrowingStream<T, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var request = URLRequest(url: baseURL.appendingPathComponent(String(path.dropFirst())))
                    request.httpMethod = "POST"
                    request.timeoutInterval = 0
                    request.httpBody = try JSONSerialization.data(withJSONObject: body)
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    let (bytes, response) = try await session.bytes(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        throw OllamaError.requestFailed("HTTP \(http.statusCode)")
                    }
                    for try await line in bytes.lines where !line.isEmpty {
                        guard let data = line.data(using: .utf8),
                              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                        let value = try transform(object)
                        continuation.yield(value)
                        if let progress = value as? OllamaPullProgress, progress.isFinished { break }
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func decodeTags(_ data: Data) throws -> [OllamaModel] {
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        struct Response: Decodable { let models: [OllamaModel]? }
        return try decoder.decode(Response.self, from: data).models ?? []
    }

    static func decodeShow(_ data: Data, name: String) throws -> OllamaModel {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let details = object["details"] as? [String: Any]
        let parsedDetails = details.map {
            OllamaModelDetails(parentModel: $0["parent_model"] as? String, format: $0["format"] as? String, family: $0["family"] as? String, families: $0["families"] as? [String], parameterSize: $0["parameter_size"] as? String, quantizationLevel: $0["quantization_level"] as? String)
        }
        return OllamaModel(name: name, model: object["model"] as? String, modifiedAt: nil, size: (object["size"] as? NSNumber)?.int64Value, digest: object["digest"] as? String, details: parsedDetails)
    }
}

enum OllamaError: LocalizedError {
    case requestFailed(String)
    case server(String)

    var errorDescription: String? {
        switch self { case .requestFailed(let message): "Ollama 请求失败：\(message)"; case .server(let message): "Ollama：\(message)" }
    }
}
