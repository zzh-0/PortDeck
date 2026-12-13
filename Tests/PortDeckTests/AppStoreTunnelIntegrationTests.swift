import Foundation
import Testing
@testable import PortDeck

@MainActor
@Suite struct AppStoreTunnelIntegrationTests {
    @Test func exitedTunnel_refreshesPublicLinkToFailure() throws {
        let manager = TunnelStoreLifecycleManager()
        let fixture = try TunnelStoreFixture(manager: manager)
        defer { fixture.cleanup() }
        manager.replace(fixture.session(url: "https://active.example.com", status: .active))
        fixture.store.refreshTunnelSessions()
        #expect(fixture.store.tunnels[fixture.service.id]?.publicURL != nil)
        #expect(fixture.store.hasActiveTunnels)

        var failed = fixture.session(url: nil, status: .failed)
        failed.errorMessage = "fixture cloudflared exited"
        manager.replace(failed)
        fixture.store.refreshTunnelSessions()
        #expect(fixture.store.tunnels[fixture.service.id]?.status == .failed)
        #expect(fixture.store.tunnels[fixture.service.id]?.publicURL == nil)
        #expect(fixture.store.tunnels[fixture.service.id]?.errorMessage == "fixture cloudflared exited")
        #expect(!fixture.store.hasActiveTunnels)
    }

    @Test func stopDuringHTTPProbe_doesNotStartPublicShare() async throws {
        let manager = TunnelStoreDeferredManager()
        let fixture = try TunnelStoreFixture(manager: manager, gateProbe: true)
        defer { fixture.cleanup() }
        fixture.store.runtimeStates[fixture.service.id] = .running(pid: 765_432)
        let starting = Task { await fixture.store.startTunnel(for: fixture.service) }
        try await eventually { await fixture.probe.isWaiting }
        fixture.store.stopTunnel(for: fixture.service.id)
        await fixture.probe.release()
        await starting.value
        #expect(manager.startCount == 0)
        #expect(fixture.store.tunnels[fixture.service.id] == nil)
    }

    @Test func oldStartCompletesAfterReplacement_cannotReplaceNewPublicURL() async throws {
        // The adapter deliberately ignores cancellation and returns out of order.
        // It has no snapshot capability that could conceal a stale Store write.
        let manager = TunnelStoreDeferredManager()
        let fixture = try TunnelStoreFixture(manager: manager)
        defer { fixture.cleanup() }
        fixture.store.runtimeStates[fixture.service.id] = .running(pid: 765_432)
        let oldStart = Task { await fixture.store.startTunnel(for: fixture.service) }
        try await eventually { manager.startCount == 1 }
        fixture.store.stopTunnel(for: fixture.service.id)
        let newStart = Task { await fixture.store.startTunnel(for: fixture.service) }
        try await eventually { manager.startCount == 2 }
        let replacement = fixture.session(url: "https://replacement.example.com", status: .active)
        manager.complete(index: 1, session: replacement)
        await newStart.value
        #expect(fixture.store.tunnels[fixture.service.id] == replacement)
        manager.complete(index: 0, session: fixture.session(url: "https://old.example.com", status: .active))
        await oldStart.value
        #expect(fixture.store.tunnels[fixture.service.id] == replacement)
        fixture.store.stopTunnel(for: fixture.service.id)
    }

    @Test func tunnelRefusesStop_cancelsQuitPreservesDiagnosticAndAllowsServiceStart() async throws {
        let manager = TunnelStoreLifecycleManager(refusesStop: true)
        let fixture = try TunnelStoreFixture(manager: manager)
        defer { fixture.cleanup() }
        manager.replace(fixture.session(url: "https://still-active.example.com", status: .active))
        fixture.store.refreshTunnelSessions()

        #expect(await fixture.store.prepareToQuit(stoppingServices: false) == false)
        #expect(fixture.store.hasActiveTunnels)
        #expect(fixture.store.tunnels[fixture.service.id]?.publicURL?.host == "still-active.example.com")
        #expect(fixture.store.lastError?.contains("公网分享") == true)
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        manager.allowStop()
        await fixture.store.stopAllServices()
    }

    private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for a Store/Tunnel integration event")
        throw CocoaError(.coderInvalidValue)
    }
}

@MainActor
private struct TunnelStoreFixture {
    let service = ManagedService(name: "Tunnel fixture", workingDirectory: "/tmp", executable: "/usr/bin/false")
    let root: URL
    let probe: TunnelStoreProbe
    let supervisor = TunnelStoreSupervisor()
    let store: AppStore

    init(manager: any TunnelManaging, gateProbe: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeck-StoreTunnel-\(UUID().uuidString)")
        let repository = JSONServiceRepository(fileURL: root.appendingPathComponent("services.json"))
        try repository.save([service])
        probe = TunnelStoreProbe(gated: gateProbe)
        store = AppStore(scanner: TunnelStoreScanner(), processSupervisor: supervisor,
                         externalProcessController: TunnelStoreController(), httpProbe: probe,
                         tunnelManager: manager, repository: repository,
                         logRepository: FileLogRepository(rootURL: root.appendingPathComponent("logs")))
        store.endpoints = [ListeningEndpoint(processID: 765_432, processName: "fixture", address: "127.0.0.1",
                                            port: 45678, ipVersion: .ipv4, managedServiceID: service.id)]
    }

    func session(url: String?, status: TunnelSession.Status) -> TunnelSession {
        TunnelSession(serviceID: service.id, publicURL: url.flatMap { URL(string: $0) }, processID: nil,
                      status: status, errorMessage: nil)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private struct TunnelStoreScanner: PortScanning {
    func scan() async throws -> [ListeningEndpoint] { [] }
}

private actor TunnelStoreProbe: HTTPProbing {
    private var gated: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    init(gated: Bool) { self.gated = gated }
    func probe(port: Int, preferredScheme: WebScheme) async -> URL? {
        if gated {
            gated = false
            await withCheckedContinuation { continuation = $0 }
        }
        return URL(string: "http://127.0.0.1:\(port)")
    }
    func release() { continuation?.resume(); continuation = nil }
}

private final class TunnelStoreDeferredManager: TunnelManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [CheckedContinuation<TunnelSession, any Error>?] = []
    var startCount: Int { lock.withLock { pending.count } }
    func cloudflaredPath() -> String? { nil }
    func start(serviceID: UUID, localURL: URL) async throws -> TunnelSession {
        try await withCheckedThrowingContinuation { continuation in
            lock.withLock { pending.append(continuation) }
        }
    }
    func complete(index: Int, session: TunnelSession) {
        let continuation = lock.withLock { let value = pending[index]; pending[index] = nil; return value }
        continuation?.resume(returning: session)
    }
    func stop(serviceID: UUID) {}
}

private final class TunnelStoreLifecycleManager: TunnelLifecycleManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [UUID: TunnelSession] = [:]
    private var refusesStop: Bool
    init(refusesStop: Bool = false) { self.refusesStop = refusesStop }
    func allowStop() { lock.withLock { refusesStop = false } }
    func replace(_ session: TunnelSession) { lock.withLock { sessions[session.serviceID] = session } }
    func cloudflaredPath() -> String? { nil }
    func start(serviceID: UUID, localURL: URL) async throws -> TunnelSession { throw CocoaError(.featureUnsupported) }
    func stop(serviceID: UUID) { lock.withLock { if !refusesStop { sessions.removeValue(forKey: serviceID) } } }
    func tunnelSessionSnapshots() -> [UUID: TunnelSession] { lock.withLock { sessions } }
    func activeTunnelServiceIDs() -> Set<UUID> {
        lock.withLock { Set(sessions.values.filter { $0.status == .active || $0.status == .starting }.map(\.serviceID)) }
    }
    func stopAllTunnels() { lock.withLock { if !refusesStop { sessions.removeAll() } } }
}

private final class TunnelStoreSupervisor: ProcessSupervising, @unchecked Sendable {
    private let lock = NSLock()
    private var termination: (@Sendable (Int32) -> Void)?
    private var starts = 0
    var startCount: Int { lock.withLock { starts } }
    func start(service: ManagedService, onOutput: @escaping @Sendable (String) -> Void,
               onTermination: @escaping @Sendable (Int32) -> Void) throws -> Int32 {
        lock.withLock { termination = onTermination; starts += 1 }
        return 765_432
    }
    func processIDs(for serviceID: UUID) -> Set<Int32> { lock.withLock { termination == nil ? [] : [765_432] } }
    func stop(serviceID: UUID) async {
        let callback = lock.withLock { let value = termination; termination = nil; return value }
        callback?(0)
    }
}

private struct TunnelStoreController: ExternalProcessControlling {
    func snapshot(processID: Int32) throws -> ExternalProcessSnapshot { throw ExternalProcessControlError.processUnavailable(processID) }
    func send(_ action: ExternalProcessAction, to identity: ExternalProcessIdentity) throws { throw ExternalProcessControlError.processUnavailable(identity.processID) }
}
