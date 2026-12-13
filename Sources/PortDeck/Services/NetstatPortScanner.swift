import Foundation

struct DefaultPortScanner: PortScanning {
    var primary: any PortScanning = NetstatPortScanner()
    var fallback: any PortScanning = LsofPortScanner()

    func scan() async throws -> [ListeningEndpoint] {
        try Task.checkCancellation()
        // netstat can exit successfully with no output when launched by the app.
        // Confirm an empty snapshot before using it for display or launch checks.
        var primaryFailure: String?
        do {
            let endpoints = try await primary.scan()
            try Task.checkCancellation()
            if !endpoints.isEmpty { return endpoints }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            primaryFailure = error.localizedDescription
        }
        try Task.checkCancellation()
        do {
            return try await fallback.scan()
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            guard let primaryFailure else { throw error }
            throw PortScanError.commandFailed("netstat：\(primaryFailure)；lsof：\(error.localizedDescription)")
        }
    }
}

struct NetstatPortScanner: PortScanning {
    let executableURL: URL

    init(executableURL: URL = URL(fileURLWithPath: "/usr/sbin/netstat")) {
        self.executableURL = executableURL
    }

    func scan() async throws -> [ListeningEndpoint] {
        let result = try await LocalCommandOutput.run(
            executableURL: executableURL, arguments: ["-anv", "-p", "tcp"]
        )
        guard result.status == 0 else {
            let message = String(decoding: result.stderr.prefix(2048), as: UTF8.self)
            throw PortScanError.commandFailed(message.isEmpty ? "netstat 执行失败" : message)
        }
        return try Self.parse(String(decoding: result.stdout, as: UTF8.self), strict: true)
    }

    static func parse(_ output: String) -> [ListeningEndpoint] {
        (try? parse(output, strict: false)) ?? []
    }

    static func parse(_ output: String, strict: Bool) throws -> [ListeningEndpoint] {
        var endpoints: [ListeningEndpoint] = []
        var seen = Set<String>()

        for line in output.split(whereSeparator: \.isNewline) {
            guard line.contains("LISTEN") else { continue }
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 13,
                  fields[0].hasPrefix("tcp"),
                  fields[5] == "LISTEN",
                  let processFieldIndex = fields.indices.dropFirst(10).first(where: { fieldIndex in
                      let field = fields[fieldIndex]
                      guard let separator = field.lastIndex(of: ":") else { return false }
                      return Int(field[field.index(after: separator)...]) != nil
                  }),
                  let separator = fields[processFieldIndex].lastIndex(of: ":"),
                  let pid = Int32(fields[processFieldIndex][fields[processFieldIndex].index(after: separator)...]),
                  pid >= 0,
                  let address = parseAddress(String(fields[3]), protocolName: String(fields[0])) else {
                if strict { throw PortScanError.commandFailed("netstat 返回了不完整的监听地址") }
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
        guard !rawHost.isEmpty else { return nil }
        let version: IPVersion = protocolName.hasPrefix("tcp6") ? .ipv6 : .ipv4
        let host = rawHost == "*" ? (version == .ipv6 ? "::" : "*") : rawHost
        return (host, port, version)
    }
}
