import Foundation

struct ListeningEndpoint: Identifiable, Hashable {
    let processID: Int32
    let processName: String
    let address: String
    let port: Int
    let ipVersion: IPVersion
    var managedServiceID: UUID?

    var id: String {
        "\(processID)|\(address)|\(port)"
    }

    var isLoopback: Bool {
        address == "127.0.0.1" || address == "::1" || address == "localhost"
    }

    var exposureLabel: String {
        if isLoopback { return "仅本机" }
        if address == "*" || address == "0.0.0.0" || address == "::" { return "可能局域网可见" }
        return address
    }

    var isLMStudio: Bool {
        let normalizedName = processName
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
        return normalizedName.contains("lmstudio") || port == 1234
    }
}

enum IPVersion: String, Hashable {
    case ipv4 = "IPv4"
    case ipv6 = "IPv6"
    case unknown = "未知"
}
