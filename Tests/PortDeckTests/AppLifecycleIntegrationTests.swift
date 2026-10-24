import Foundation
import Testing
@testable import PortDeck

@MainActor
@Suite struct AppLifecycleIntegrationTests {
    @Test(arguments: [false, true])
    func pendingPreflight_stopCancelsLaunchBeforeScannerReturns(_ stopAll: Bool) async throws {
        let fixture = try LifecycleFixture(gateFirstScan: true)
        defer { fixture.cleanup() }
        fixture.store.startService(fixture.service)
        try await eventually { await fixture.scanner.isWaiting }
        #expect(fixture.store.hasManagedRunningServices)

        if stopAll { await fixture.store.stopAllServices() }
        else { await fixture.store.stopService(fixture.service) }
        #expect(fixture.store.runtimeStates[fixture.service.id] == .stopped)
        #expect(!fixture.store.hasManagedRunningServices)
        await fixture.scanner.release()
        // A second launch proves the canceled preflight cannot revive after its
        // scanner returns, while ordinary starts remain available after Stop.
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        #expect(fixture.store.logRuns[fixture.service.id]?.count == 1)
        await fixture.store.stopAllServices()
    }

    @Test func quitDuringPreflight_cancelsPendingLaunchStopsTunnelAndRejectsNewStart() async throws {
        let fixture = try LifecycleFixture(gateFirstScan: true)
        defer { fixture.cleanup() }
        fixture.tunnels.add(serviceID: fixture.service.id)
        fixture.store.startService(fixture.service)
        try await eventually { await fixture.scanner.isWaiting }

        #expect(await fixture.store.prepareToQuit(stoppingServices: true))
        #expect(fixture.tunnels.activeTunnelServiceIDs().isEmpty)
        #expect(fixture.tunnels.stopAllCount == 1)
        #expect(fixture.store.runtimeStates[fixture.service.id] == .stopped)
        fixture.store.startService(fixture.service)
        await fixture.scanner.release()
        for _ in 0..<20 { await Task.yield() }
        #expect(fixture.supervisor.startCount == 0)
        #expect(fixture.store.logRuns[fixture.service.id]?.isEmpty != false)
    }

    @Test func retainOnQuit_preservesRecordedServiceButClosesPublicTunnel() async throws {
        let fixture = try LifecycleFixture()
        defer { fixture.cleanup() }
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        fixture.tunnels.add(serviceID: fixture.service.id)

        #expect(await fixture.store.prepareToQuit(stoppingServices: false))
        #expect(fixture.supervisor.stopCount == 0)
        #expect(fixture.tunnels.activeTunnelServiceIDs().isEmpty)
        #expect(try fixture.repository.loadProcessRecords().map(\.identity) == [fixture.controller.identity])
        fixture.store.startService(fixture.secondService)
        for _ in 0..<20 { await Task.yield() }
        #expect(fixture.supervisor.startCount == 1)
        // End the fake run explicitly: retaining a service must leave its run
        // alive; no OS child process is involved in this fixture.
        fixture.supervisor.finish(status: 0)
        try await eventually { fixture.store.runtimeStates[fixture.service.id] == .stopped }
    }

    @Test func failedStop_abortsQuitAndAllowsAnotherLaunch() async throws {
        let fixture = try LifecycleFixture()
        defer { fixture.cleanup() }
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        fixture.supervisor.allowStop(false)

        #expect(await fixture.store.prepareToQuit(stoppingServices: true) == false)
        #expect(fixture.store.runtimeStates[fixture.service.id] == .running(pid: LifecycleFixture.pid))
        #expect(fixture.store.lastError != nil)
        fixture.store.startService(fixture.secondService)
        try await eventually { fixture.supervisor.startCount == 2 }
        fixture.supervisor.allowStop(true)
        await fixture.store.stopAllServices()
    }

    @Test(arguments: [false, true])
    func relayFailure_restoresOnlyMatchingLiveIdentity(_ reusedIdentity: Bool) async throws {
        let fixture = try LifecycleFixture()
        defer { fixture.cleanup() }
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        let run = try #require(fixture.store.logRuns[fixture.service.id]?.first)
        if reusedIdentity { fixture.controller.reusePID() }
        fixture.supervisor.finish(status: -1)
        try await eventually { fixture.store.logRuns[fixture.service.id]?.first?.outcome != .running }

        if reusedIdentity {
            #expect(!fixture.store.recoveredServiceIDs.contains(fixture.service.id))
            #expect(try fixture.repository.loadProcessRecords().isEmpty)
            #expect(fixture.store.runtimeStates[fixture.service.id]?.externalProcessID == nil)
        } else {
            #expect(fixture.store.runtimeStates[fixture.service.id] == .runningExternally(pid: LifecycleFixture.pid))
            #expect(fixture.store.recoveredServiceIDs.contains(fixture.service.id))
            #expect(try fixture.repository.loadProcessRecords().map(\.identity) == [fixture.controller.identity])
            #expect(fixture.store.logRuns[fixture.service.id]?.first?.outcome == .interrupted)
            #expect(fixture.store.lastError?.contains("日志") == true)
            #expect(fixture.store.serviceLogNotice(for: fixture.service.id)?.contains("无法重新接入") == true)
        }
        #expect(fixture.store.logRuns[fixture.service.id]?.first?.id == run.id)
    }

    private func eventually(_ condition: () async -> Bool) async throws {
        for _ in 0..<200 {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for a lifecycle integration event")
        throw CocoaError(.coderInvalidValue)
    }
}

@MainActor
private struct LifecycleFixture {
    nonisolated static let pid: Int32 = 876_321
    let service: ManagedService
    let secondService: ManagedService
    let root: URL
    let repository: JSONServiceRepository
    let scanner: LifecycleScanner
    let supervisor = LifecycleSupervisor()
    let controller = LifecycleController()
    let tunnels = LifecycleTunnels()
    let store: AppStore

    init(gateFirstScan: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeck-Lifecycle-\(UUID().uuidString)")
        repository = JSONServiceRepository(fileURL: root.appendingPathComponent("services.json"))
        service = ManagedService(name: "Lifecycle fixture", workingDirectory: "/tmp", executable: "/usr/bin/false")
        secondService = ManagedService(name: "Second lifecycle fixture", workingDirectory: "/tmp", executable: "/usr/bin/false")
        try repository.save([service, secondService])
        scanner = LifecycleScanner(gateFirstScan: gateFirstScan)
        store = AppStore(scanner: scanner, processSupervisor: supervisor,
                         externalProcessController: controller, tunnelManager: tunnels,
                         repository: repository, logRepository: FileLogRepository(rootURL: root.appendingPathComponent("logs")))
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }
}

private actor LifecycleScanner: PortScanning {
    private var gateFirstScan: Bool
    private var continuation: CheckedContinuation<Void, Never>?
    var isWaiting: Bool { continuation != nil }
    init(gateFirstScan: Bool) { self.gateFirstScan = gateFirstScan }
    func scan() async throws -> [ListeningEndpoint] {
        if gateFirstScan {
            gateFirstScan = false
            await withCheckedContinuation { continuation = $0 }
        }
        return []
    }
    func release() {
        continuation?.resume()
        continuation = nil
    }
}

private final class LifecycleSupervisor: ProcessSupervising, @unchecked Sendable {
    private let lock = NSLock()
    private var callbacks: [UUID: @Sendable (Int32) -> Void] = [:]
    private var starts = 0
    private var stops = 0
    private var stopSucceeds = true
    var startCount: Int { lock.withLock { starts } }
    var stopCount: Int { lock.withLock { stops } }
    func allowStop(_ value: Bool) { lock.withLock { stopSucceeds = value } }
    func start(service: ManagedService, onOutput: @escaping @Sendable (String) -> Void,
               onTermination: @escaping @Sendable (Int32) -> Void) throws -> Int32 {
        lock.withLock { callbacks[service.id] = onTermination; starts += 1 }
        return LifecycleFixture.pid
    }
    func stop(serviceID: UUID) async {
        let callback = lock.withLock {
            stops += 1
            return stopSucceeds ? callbacks.removeValue(forKey: serviceID) : nil
        }
        callback?(0)
    }
    func processIDs(for serviceID: UUID) -> Set<Int32> {
        lock.withLock { callbacks[serviceID] == nil ? [] : [LifecycleFixture.pid] }
    }
    func finish(status: Int32) {
        let values = lock.withLock { let values = Array(callbacks.values); callbacks.removeAll(); return values }
        for value in values { value(status) }
    }
}

private final class LifecycleController: ExternalProcessControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var currentIdentity = ExternalProcessIdentity(processID: LifecycleFixture.pid, startSeconds: 100, startMicroseconds: 10)
    var identity: ExternalProcessIdentity { lock.withLock { currentIdentity } }
    func reusePID() { lock.withLock { currentIdentity = ExternalProcessIdentity(processID: LifecycleFixture.pid, startSeconds: 200, startMicroseconds: 10) } }
    func snapshot(processID: Int32) throws -> ExternalProcessSnapshot {
        guard processID == identity.processID else { throw ExternalProcessControlError.processUnavailable(processID) }
        return ExternalProcessSnapshot(identity: identity, isPaused: false)
    }
    func send(_ action: ExternalProcessAction, to identity: ExternalProcessIdentity) throws {
        throw ExternalProcessControlError.protectedProcess(identity.processID)
    }
}

private final class LifecycleTunnels: TunnelLifecycleManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var sessions: [UUID: TunnelSession] = [:]
    private var stopAllCalls = 0
    var stopAllCount: Int { lock.withLock { stopAllCalls } }
    func add(serviceID: UUID) {
        lock.withLock { sessions[serviceID] = TunnelSession(serviceID: serviceID, publicURL: nil, processID: nil, status: .starting, errorMessage: nil) }
    }
    func cloudflaredPath() -> String? { nil }
    func start(serviceID: UUID, localURL: URL) async throws -> TunnelSession { throw CocoaError(.featureUnsupported) }
    func stop(serviceID: UUID) { _ = lock.withLock { sessions.removeValue(forKey: serviceID) } }
    func tunnelSessionSnapshots() -> [UUID: TunnelSession] { lock.withLock { sessions } }
    func activeTunnelServiceIDs() -> Set<UUID> { lock.withLock { Set(sessions.keys) } }
    func stopAllTunnels() { lock.withLock { stopAllCalls += 1; sessions.removeAll() } }
}
