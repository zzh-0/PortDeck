import Foundation

struct NetstatPortScanner: PortScanning {
    let executableURL: URL

    init(executableURL: URL = URL(fileURLWithPath: "/usr/sbin/netstat")) {
        self.executableURL = executableURL
    }

    func scan() async throws -> [ListeningEndpoint] {
        try await Task.detached(priority: .utility) {
            let process = Process()
            let output = Pipe()
            let errors = Pipe()
            process.executableURL = executableURL
            process.arguments = ["-anv", "-p", "tcp"]
            process.standardOutput = output
            process.standardError = errors

            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            let errorData = errors.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard process.terminationStatus == 0 else {
                let message = String(decoding: errorData, as: UTF8.self)
                throw PortScanError.commandFailed(message.isEmpty ? "netstat 执行失败" : message)
            }
            return Self.parse(String(decoding: data, as: UTF8.self))
        }.value
    }

    static func parse(_ output: String) -> [ListeningEndpoint] {
        var endpoints: [ListeningEndpoint] = []
        var seen = Set<String>()

        for line in output.split(whereSeparator: \.isNewline).map(String.init) {
            let fields = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard fields.count >= 13,
                  fields[0].hasPrefix("tcp"),
                  fields[5] == "LISTEN",
                  let processFieldIndex = fields.indices.dropFirst(9).first(where: { fieldIndex in
                      let field = fields[fieldIndex]
                      guard let separator = field.lastIndex(of: ":") else { return false }
                      return Int(field[field.index(after: separator)...]) != nil
                  }),
                  let separator = fields[processFieldIndex].lastIndex(of: ":"),
                  let pid = Int32(fields[processFieldIndex][fields[processFieldIndex].index(after: separator)...]),
                  let address = parseAddress(fields[3], protocolName: fields[0]) else {
                continue
            }

            let nameParts = fields[10...processFieldIndex]
            let processName = nameParts.joined(separator: " ").split(separator: ":").dropLast().joined(separator: ":")
            let endpoint = ListeningEndpoint(
                processID: pid,
                processName: processName.isEmpty ? "未知进程" : processName,
                address: address.host,
                port: address.port,
                ipVersion: address.version,
                managedServiceID: nil
            )
            if seen.insert(endpoint.id).inserted { endpoints.append(endpoint) }
        }

        return endpoints.sorted {
            if $0.port != $1.port { return $0.port < $1.port }
            if $0.processName != $1.processName { return $0.processName < $1.processName }
            return $0.address < $1.address
        }
    }

    private static func parseAddress(
        _ value: String,
        protocolName: String
    ) -> (host: String, port: Int, version: IPVersion)? {
        guard let separator = value.lastIndex(of: "."),
              let port = Int(value[value.index(after: separator)...]),
              (1...65_535).contains(port) else { return nil }
        let rawHost = String(value[..<separator])
        let version: IPVersion = protocolName.hasPrefix("tcp6") ? .ipv6 : .ipv4
        let host = rawHost == "*" ? (version == .ipv6 ? "::" : "*") : rawHost
        return (host, port, version)
    }
}
