import Foundation

struct ManagedService: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var workingDirectory: String
    var executable: String
    var arguments: [String]
    var environment: [String: String]
    var expectedPort: Int?
    var portLaunchMode: PortLaunchMode?
    var preferredScheme: WebScheme

    init(
        id: UUID = UUID(),
        name: String,
        workingDirectory: String,
        executable: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        expectedPort: Int? = nil,
        portLaunchMode: PortLaunchMode? = nil,
        preferredScheme: WebScheme = .automatic
    ) {
        self.id = id
        self.name = name
        self.workingDirectory = workingDirectory
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
        self.expectedPort = expectedPort
        self.portLaunchMode = portLaunchMode
        self.preferredScheme = preferredScheme
    }

    var effectivePortLaunchMode: PortLaunchMode {
        portLaunchMode ?? (expectedPort == nil ? .probeOnly : .environmentVariable)
    }
}

enum WebScheme: String, Codable, CaseIterable, Identifiable {
    case automatic
    case http
    case https

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .automatic: "自动检测"
        case .http: "HTTP"
        case .https: "HTTPS"
        }
    }
}
