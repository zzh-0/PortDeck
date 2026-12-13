import Foundation
import Network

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

    // Use the listener's address family, never another process on the same port.
    // Construct the host from validated numeric bytes, not raw scanner output.
    private var loopbackHost: String? {
        if address == "localhost" { return ipVersion == .ipv6 ? "[::1]" : "127.0.0.1" }
        if let ipv4 = IPv4Address(address), ipv4.rawValue.first == 127 {
            return ipv4.rawValue.map(String.init).joined(separator: ".")
        }
        if let ipv6 = IPv6Address(address), ipv6.isLoopback { return "[::1]" }
        return nil
    }

    var isLoopback: Bool { loopbackHost != nil }

    private var wildcardHost: String? {
        if address == "*" { return ipVersion == .ipv6 ? "[::1]" : "127.0.0.1" }
        if address == "0.0.0.0" { return "127.0.0.1" }
        if IPv6Address(address)?.isAny == true { return "[::1]" }
        return nil
    }

    var localSocketAddress: String? {
        guard (1...65_535).contains(port), let host = loopbackHost ?? wildcardHost else { return nil }
        return "\(host):\(port)"
    }

    var exposureLabel: String {
        if isLoopback { return "仅本机" }
        if wildcardHost != nil { return "可能局域网可见" }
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
