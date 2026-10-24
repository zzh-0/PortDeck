import Foundation

struct DockerCLIManager: DockerManaging {
    private struct ContainerRow: Decodable {
        let command: String?
        let id: String
        let image: String
        let names: String
        let ports: String
        let state: String
        let status: String

        enum CodingKeys: String, CodingKey {
            case command = "Command"
            case id = "ID"
            case image = "Image"
            case names = "Names"
            case ports = "Ports"
            case state = "State"
            case status = "Status"
        }
    }

    private let executableURL: URL?

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        executableURL = Self.findDocker(environment: environment)
    }

    var isAvailable: Bool {
        executableURL != nil
    }

    var isDesktopInstalled: Bool {
        Self.dockerDesktopURL != nil
    }

    func listContainers() async throws -> [DockerContainer] {
        let output = try await run(["ps", "-a", "--format", "{{json .}}"])
        let decoder = JSONDecoder()
        return try output
            .split(whereSeparator: \.isNewline)
            .map { line in
                let row = try decoder.decode(ContainerRow.self, from: Data(line.utf8))
                return DockerContainer(
                    id: row.id,
                    name: row.names,
                    image: row.image,
                    state: row.state.lowercased(),
                    status: row.status,
                    ports: Self.parsePorts(row.ports)
                )
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func start(containerID: String) async throws {
        _ = try await run(["start", containerID])
    }

    func stop(containerID: String) async throws {
        _ = try await run(["stop", "--time", "2", containerID])
    }

    func startDockerDesktop() async throws {
        guard let applicationURL = Self.dockerDesktopURL else {
            throw DockerError.desktopNotInstalled
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", applicationURL.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw DockerError.commandFailed("无法打开 Docker Desktop（退出码：\(process.terminationStatus)）")
        }
    }

    static func parsePorts(_ value: String) -> [DockerPortMapping] {
        value.split(separator: ",").compactMap { rawMapping in
            let mapping = rawMapping.trimmingCharacters(in: .whitespaces)
            guard let arrowRange = mapping.range(of: "->") else { return nil }

            let hostPart = String(mapping[..<arrowRange.lowerBound])
            let containerPart = String(mapping[arrowRange.upperBound...])
            guard let hostSeparator = hostPart.lastIndex(of: ":"),
                  let hostPort = Int(hostPart[hostPart.index(after: hostSeparator)...]) else {
                return nil
            }

            let normalizedHost = String(hostPart[..<hostSeparator])
                .trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            let containerPieces = containerPart.split(separator: "/", maxSplits: 1)
            guard let containerPort = Int(containerPieces[0]) else { return nil }

            return DockerPortMapping(
                hostAddress: normalizedHost,
                hostPort: hostPort,
                containerPort: containerPort,
                transport: containerPieces.count > 1 ? String(containerPieces[1]) : "tcp"
            )
        }
    }

    private static func findDocker(environment: [String: String]) -> URL? {
        let pathCandidates = (environment["PATH"] ?? "")
            .split(separator: ":")
            .map { String($0) + "/docker" }
        let candidates = pathCandidates + [
            "/usr/local/bin/docker",
            "/opt/homebrew/bin/docker",
            "/Applications/Docker.app/Contents/Resources/bin/docker"
        ]
        return candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) })
            .map(URL.init(fileURLWithPath:))
    }

    private static var dockerDesktopURL: URL? {
        let candidates = [
            URL(fileURLWithPath: "/Applications/Docker.app"),
            FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Applications/Docker.app")
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func run(_ arguments: [String]) async throws -> String {
        guard let executableURL else { throw DockerError.notInstalled }

        return try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            let outputPipe = Pipe()
            let errorPipe = Pipe()
            process.executableURL = executableURL
            process.arguments = arguments
            process.standardOutput = outputPipe
            process.standardError = errorPipe
            process.terminationHandler = { process in
                let output = outputPipe.fileHandleForReading.readDataToEndOfFile()
                let error = errorPipe.fileHandleForReading.readDataToEndOfFile()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: String(decoding: output, as: UTF8.self))
                } else {
                    let message = String(decoding: error, as: UTF8.self)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if Self.isRuntimeUnavailable(message) {
                        continuation.resume(throwing: DockerError.runtimeUnavailable)
                    } else {
                        continuation.resume(throwing: DockerError.commandFailed(
                            message.isEmpty ? "docker 退出码：\(process.terminationStatus)" : message
                        ))
                    }
                }
            }

            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    static func isRuntimeUnavailable(_ message: String) -> Bool {
        let normalized = message.lowercased()
        return normalized.contains("cannot connect to the docker daemon")
            || normalized.contains("failed to connect to the docker api")
            || normalized.contains("is the docker daemon running")
            || normalized.contains("no such file or directory") && normalized.contains("docker.sock")
    }
}

enum DockerError: LocalizedError {
    case notInstalled
    case desktopNotInstalled
    case runtimeUnavailable
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "未找到 Docker CLI。请先安装并启动 Docker Desktop、OrbStack 或兼容运行时。"
        case .desktopNotInstalled:
            "未找到 Docker Desktop。请先安装 Docker Desktop，或手动启动其他兼容的容器运行时。"
        case .runtimeUnavailable:
            "Docker Desktop 未运行"
        case .commandFailed(let message):
            "Docker 操作失败：\(message)"
        }
    }
}
