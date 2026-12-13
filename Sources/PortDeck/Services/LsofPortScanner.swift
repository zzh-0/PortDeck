import Foundation

struct LsofPortScanner: PortScanning {
    let executableURL: URL

    init(executableURL: URL = URL(fileURLWithPath: "/usr/sbin/lsof")) {
        self.executableURL = executableURL
    }

    func scan() async throws -> [ListeningEndpoint] {
        let result = try await LocalCommandOutput.run(
            executableURL: executableURL,
            arguments: ["-nP", "+c", "0", "-iTCP", "-sTCP:LISTEN", "-F0pcnt"]
        )
        // lsof exits with 1 and no diagnostics when the filter matches nothing.
        if result.status == 1, result.stdout.isEmpty, result.stderr.isEmpty { return [] }
        guard result.status == 0 else {
            let message = String(decoding: result.stderr.prefix(2048), as: UTF8.self)
            throw PortScanError.commandFailed(message.isEmpty ? "lsof 执行失败" : message)
        }
        return try Self.parse(String(decoding: result.stdout, as: UTF8.self), strict: true)
    }

    static func parse(data: Data) -> [ListeningEndpoint] {
        parse(String(decoding: data, as: UTF8.self))
    }

    static func parse(_ output: String) -> [ListeningEndpoint] {
        (try? parse(output, strict: false)) ?? []
    }

    static func parse(_ output: String, strict: Bool) throws -> [ListeningEndpoint] {
        let normalized = output.replacingOccurrences(of: "\0", with: "\n")
        var currentPID: Int32?
        var family = IPVersion.unknown
        var currentName = "未知进程"
        var endpoints: [ListeningEndpoint] = []
        var seen = Set<String>()

        for rawLine in normalized.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let field = line.first else { continue }
            let value = String(line.dropFirst())

            switch field {
            case "p":
                currentPID = Int32(value)
                currentName = "未知进程"
                family = .unknown
            case "f":
                family = .unknown
            case "t":
                family = IPVersion(rawValue: value) ?? .unknown
            case "c":
                currentName = value.isEmpty ? "未知进程" : value
            case "n":
                guard let pid = currentPID, pid > 0, let parsed = parseAddress(value, family: family) else {
                    if strict { throw PortScanError.commandFailed("lsof 返回了不完整的监听地址") }
                    continue
                }
                let endpoint = ListeningEndpoint(
                    processID: pid,
                    processName: currentName,
                    address: parsed.address,
                    port: parsed.port,
                    ipVersion: parsed.version,
                    managedServiceID: nil
                )
                if seen.insert(endpoint.id).inserted {
                    endpoints.append(endpoint)
                }
            default:
                continue
            }
        }

        if strict && endpoints.isEmpty {
            throw PortScanError.commandFailed("无法识别 lsof 的监听端口输出")
        }
        return endpoints.sorted {
            if $0.port != $1.port { return $0.port < $1.port }
            if $0.processName != $1.processName { return $0.processName < $1.processName }
            return $0.address < $1.address
        }
    }

    private static func parseAddress(_ rawValue: String, family: IPVersion) -> (address: String, port: Int, version: IPVersion)? {
        let value = rawValue.replacingOccurrences(of: " (LISTEN)", with: "")

        if value.hasPrefix("["),
           let closingBracket = value.lastIndex(of: "]"),
           value.index(after: closingBracket) < value.endIndex,
           value[value.index(after: closingBracket)] == ":" {
            let address = String(value[value.index(after: value.startIndex)..<closingBracket])
            let portStart = value.index(closingBracket, offsetBy: 2)
            guard let port = Int(value[portStart...]), (1...65_535).contains(port) else { return nil }
            return (address, port, .ipv6)
        }

        guard let separator = value.lastIndex(of: ":"),
              let port = Int(value[value.index(after: separator)...]),
              (1...65_535).contains(port) else { return nil }

        let address = String(value[..<separator])
        let version: IPVersion
        if address.contains(":") {
            version = .ipv6
        } else if address == "*" {
            return (family == .ipv6 ? "::" : "*", port, family)
        } else {
            version = .ipv4
        }
        guard !address.isEmpty else { return nil }
        return (address, port, version)
    }
}

enum PortScanError: LocalizedError {
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let message): message.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}
