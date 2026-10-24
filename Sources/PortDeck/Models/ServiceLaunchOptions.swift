import Foundation

struct ServiceLaunchOptions: Equatable {
    var port: Int?
    var portMode: PortLaunchMode

    func applying(to service: ManagedService) -> ManagedService {
        guard let port else { return service }

        var launched = service
        let portText = String(port)
        launched.expectedPort = port
        launched.arguments = launched.arguments.map {
            $0.replacingOccurrences(of: "{port}", with: portText)
        }
        launched.environment = launched.environment.mapValues {
            $0.replacingOccurrences(of: "{port}", with: portText)
        }

        switch portMode {
        case .environmentVariable:
            launched.environment["PORT"] = portText
        case .portArgument:
            launched.arguments.append(contentsOf: ["--port", portText])
        case .probeOnly:
            break
        }
        return launched
    }

    func commandPreview(for service: ManagedService) -> String {
        let launched = applying(to: service)
        var components: [String] = []
        if let port, portMode == .environmentVariable {
            components.append("PORT=" + String(port))
        }
        components.append(launched.executable)
        components.append(contentsOf: launched.arguments)
        return components.joined(separator: " ")
    }
}

enum PortLaunchMode: String, Codable, CaseIterable, Identifiable {
    case environmentVariable
    case portArgument
    case probeOnly

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .environmentVariable: "PORT 环境变量"
        case .portArgument: "--port 参数"
        case .probeOnly: "仅用于检测"
        }
    }

    var explanation: String {
        switch self {
        case .environmentVariable:
            "设置 PORT=<端口>，适合多数 Node.js 和自定义服务。"
        case .portArgument:
            "在命令末尾追加 --port <端口>，程序必须支持该参数。"
        case .probeOnly:
            "不修改启动命令，只让 PortDeck 优先探测这个端口。"
        }
    }
}
