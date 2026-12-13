import Foundation

protocol PortScanning: Sendable {
    func scan() async throws -> [ListeningEndpoint]
}

protocol ProcessSupervising: AnyObject, Sendable {
    func start(
        service: ManagedService,
        onOutput: @escaping @Sendable (String) -> Void,
        onTermination: @escaping @Sendable (Int32) -> Void
    ) throws -> Int32
    func stop(serviceID: UUID) async
    func processIDs(for serviceID: UUID) -> Set<Int32>
}

protocol HTTPProbing: Sendable {
    func probe(port: Int, preferredScheme: WebScheme) async -> URL?
    func probe(endpoint: ListeningEndpoint, preferredScheme: WebScheme) async -> URL?
}

extension HTTPProbing {
    // Older adapters only know how to probe the default IPv4 loopback.
    func probe(endpoint: ListeningEndpoint, preferredScheme: WebScheme) async -> URL? {
        guard endpoint.localSocketAddress == "127.0.0.1:\(endpoint.port)" else { return nil }
        return await probe(port: endpoint.port, preferredScheme: preferredScheme)
    }
}

protocol BrowserOpening: Sendable {
    func availableBrowsers() -> [BrowserOption]
    func open(_ url: URL, preferredBrowserID: String) async throws
}

protocol DockerManaging: Sendable {
    var isAvailable: Bool { get }
    var isDesktopInstalled: Bool { get }
    func listContainers() async throws -> [DockerContainer]
    func start(containerID: String) async throws
    func stop(containerID: String) async throws
    func startDockerDesktop() async throws
}

// Ollama remains a local HTTP integration so it can be replaced by a test double.
protocol OllamaManaging: Sendable {
    var baseURL: URL { get }
    func checkAvailability() async -> Bool
    func listModels() async throws -> [OllamaModel]
    func showModel(name: String) async throws -> OllamaModel
    func pullModel(name: String) -> AsyncThrowingStream<OllamaPullProgress, Error>
    func deleteModel(name: String) async throws
    func chat(model: String, messages: [OllamaChatMessage]) -> AsyncThrowingStream<String, Error>
}

protocol TunnelManaging: AnyObject, Sendable {
    func cloudflaredPath() -> String?
    func start(serviceID: UUID, localURL: URL) async throws -> TunnelSession
    func stop(serviceID: UUID)
}

protocol ServiceRepository: Sendable {
    func load() throws -> [ManagedService]
    func save(_ services: [ManagedService]) throws
}

protocol LogRepository: Sendable {
    func loadRuns(serviceID: UUID) throws -> [ServiceLogRun]
    func beginRun(serviceID: UUID, command: String, startedAt: Date) throws -> ServiceLogRun
    func append(_ text: String, serviceID: UUID, runID: UUID) throws
    func finishRun(
        serviceID: UUID,
        runID: UUID,
        outcome: LogRunOutcome,
        exitCode: Int32?,
        endedAt: Date
    ) throws -> ServiceLogRun?
    func content(serviceID: UUID, runID: UUID) throws -> String
    func clearRuns(serviceID: UUID, keeping runID: UUID?) throws -> [ServiceLogRun]
    func directoryURL(serviceID: UUID) throws -> URL
}
