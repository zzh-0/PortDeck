import Foundation

enum DockerRuntimeState: Equatable {
    case cliMissing
    case stopped
    case starting
    case running
    case failed(String)

    var label: String {
        switch self {
        case .cliMissing: "CLI 未安装"
        case .stopped: "未运行"
        case .starting: "启动中"
        case .running: "运行中"
        case .failed: "连接异常"
        }
    }
}

struct DockerContainer: Identifiable, Hashable {
    let id: String
    let name: String
    let image: String
    let state: String
    let status: String
    let ports: [DockerPortMapping]

    var isRunning: Bool {
        state == "running"
    }
}

struct DockerPortMapping: Identifiable, Hashable {
    let hostAddress: String
    let hostPort: Int
    let containerPort: Int
    let transport: String

    var id: String {
        "\(hostAddress)|\(hostPort)|\(containerPort)|\(transport)"
    }

    var hostEndpoint: ListeningEndpoint {
        ListeningEndpoint(processID: 0, processName: "Docker", address: hostAddress, port: hostPort,
                          ipVersion: hostAddress.contains(":") ? .ipv6 : .ipv4)
    }

    var mappingLabel: String {
        ":\(hostPort) -> :\(containerPort)/\(transport)"
    }

    var exposureLabel: String {
        switch hostAddress {
        case "127.0.0.1", "::1", "localhost": "仅本机"
        case "0.0.0.0", "::", "*": "可能局域网可见"
        default: hostAddress
        }
    }
}
