import Foundation

struct OllamaModel: Identifiable, Hashable, Codable {
    let name: String
    let model: String?
    let modifiedAt: Date?
    let size: Int64?
    let digest: String?
    let details: OllamaModelDetails?

    var id: String { name }
}

struct OllamaModelDetails: Hashable, Codable {
    let parentModel: String?
    let format: String?
    let family: String?
    let families: [String]?
    let parameterSize: String?
    let quantizationLevel: String?
}

enum OllamaStatus: Equatable {
    case checking
    case available
    case unavailable(String)

    var label: String {
        switch self { case .checking: "检查中"; case .available: "已连接"; case .unavailable: "未连接" }
    }
}

struct OllamaPullProgress: Equatable {
    let modelName: String
    var status: String
    var completed: Int64?
    var total: Int64?
    var errorMessage: String?
    var isFinished: Bool
}

struct OllamaChatMessage: Codable, Hashable {
    let role: String
    let content: String
}
