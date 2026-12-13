import Foundation
import Testing
@testable import PortDeck

@MainActor
@Suite struct ExternalServiceControlTests {
    @Test func pauseAndRefresh_preservesPortOwnershipAndPreventsStartOrRemoval() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        await fixture.scanner.replace([
            fixture.endpoint(),
            fixture.endpoint(port: 4001),
            fixture.endpoint(port: 4001)
        ])
        await fixture.store.refreshEndpoints()

        let request = try #require(await fixture.store.prepareExternalServiceControl(fixture.service, action: .pause))
        #expect(request.relatedPorts == [4000, 4001])
        await fixture.store.controlExternalService(request)
        await fixture.store.refreshEndpoints()

        #expect(fixture.controller.sentActions == [.pause])
        #expect(fixture.store.runtimeStates[fixture.service.id] == .pausedExternally(pid: Fixture.pid))
        #expect(fixture.store.runtimeStates[fixture.service.id]?.isRunning == false)
        #expect(fixture.store.runtimeStates[fixture.service.id]?.isActive == true)
        #expect(fixture.store.endpoints.first { $0.port == 4000 }?.managedServiceID == fixture.service.id)

        fixture.store.startService(fixture.service)
        #expect(fixture.supervisor.startCount == 0)
        fixture.store.removeService(fixture.service)
        #expect(fixture.store.services.contains { $0.id == fixture.service.id })
        #expect(fixture.store.runtimeStates[fixture.service.id] == .pausedExternally(pid: Fixture.pid))
    }

    @Test func resumePausedExternalService_refreshesToRunning() async throws {
        let fixture = Fixture(paused: true)
        defer { fixture.cleanup() }
        await fixture.scanner.replace([fixture.endpoint()])
        await fixture.store.refreshEndpoints()
        #expect(fixture.store.runtimeStates[fixture.service.id] == .pausedExternally(pid: Fixture.pid))

        let request = try #require(await fixture.store.prepareExternalServiceControl(fixture.service, action: .resume))
        await fixture.store.controlExternalService(request)

        #expect(fixture.controller.sentActions == [.resume])
        #expect(fixture.store.runtimeStates[fixture.service.id] == .runningExternally(pid: Fixture.pid))
        #expect(fixture.store.lastError == nil)
    }

    @Test(arguments: [ListenerChange.processID, .port, .servicePort])
    func confirmedTargetChanged_refusesToSendSignal(_ change: ListenerChange) async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        await fixture.scanner.replace([fixture.endpoint()])
        await fixture.store.refreshEndpoints()
        let request = try #require(await fixture.store.prepareExternalServiceControl(fixture.service, action: .stop))

        switch change {
        case .processID:
            await fixture.scanner.replace([fixture.endpoint(processID: Fixture.pid + 1)])
        case .port:
            await fixture.scanner.replace([fixture.endpoint(port: 4001)])
        case .servicePort:
            var changed = fixture.service
            changed.expectedPort = 4001
            try fixture.store.updateService(changed)
        }
        await fixture.store.controlExternalService(request)

        #expect(fixture.controller.sentActions.isEmpty)
        #expect(fixture.store.lastError != nil)
    }

    @Test func confirmedPIDReused_refusesSignalToNewProcess() async throws {
        let fixture = Fixture()
        defer { fixture.cleanup() }
        await fixture.scanner.replace([fixture.endpoint()])
        await fixture.store.refreshEndpoints()
        let request = try #require(await fixture.store.prepareExternalServiceControl(fixture.service, action: .pause))
        fixture.controller.replaceIdentity(ExternalProcessIdentity(
            processID: Fixture.pid,
            startSeconds: 200,
            startMicroseconds: 10
        ))

        await fixture.store.controlExternalService(request)

        #expect(fixture.controller.sentActions.isEmpty)
        #expect(fixture.store.lastError != nil)
        #expect(fixture.store.runtimeStates[fixture.service.id] == .portOccupied(port: 4000, pid: Fixture.pid))
    }

    @Test(arguments: [false, true])
    func stopAllServices_skipsExternalRunningAndPausedProcesses(_ paused: Bool) async {
        let fixture = Fixture(paused: paused)
        defer { fixture.cleanup() }
        await fixture.scanner.replace([fixture.endpoint()])
        await fixture.store.refreshEndpoints()

        await fixture.store.stopAllServices()

        #expect(fixture.controller.sentActions.isEmpty)
        #expect(fixture.supervisor.stoppedServiceIDs.isEmpty)
        #expect(fixture.store.runtimeStates[fixture.service.id]?.externalProcessID == Fixture.pid)
        #expect(fixture.store.lastError == nil)
    }

    enum ListenerChange: Sendable {
        case processID
        case port
        case servicePort
    }

    @MainActor
    private struct Fixture {
        static let pid: Int32 = 987_654
        let service: ManagedService
        let scanner: MutableExternalScanner
        let controller: RecordingExternalController
        let supervisor: RecordingSupervisor
        let store: AppStore
        let logRoot: URL

        init(paused: Bool = false) {
            service = ManagedService(
                name: "External test service",
                workingDirectory: "/tmp",
                executable: "/usr/bin/false",
                expectedPort: 4000
            )
            scanner = MutableExternalScanner()
            controller = RecordingExternalController(snapshot: ExternalProcessSnapshot(
                identity: ExternalProcessIdentity(processID: Self.pid, startSeconds: 100, startMicroseconds: 10),
                isPaused: paused
            ))
            supervisor = RecordingSupervisor()
            logRoot = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeckExternalTests-\(UUID().uuidString)")
            store = AppStore(
                scanner: scanner,
                processSupervisor: supervisor,
                externalProcessController: controller,
                processMatcher: AcceptingExternalMatcher(),
                repository: ExternalFixtureRepository(services: [service]),
                logRepository: FileLogRepository(rootURL: logRoot)
            )
        }

        func endpoint(processID: Int32? = nil, port: Int = 4000) -> ListeningEndpoint {
            ListeningEndpoint(
                processID: processID ?? Self.pid,
                processName: "external-test",
                address: "127.0.0.1",
                port: port,
                ipVersion: .ipv4
            )
        }

        func cleanup() {
            try? FileManager.default.removeItem(at: logRoot)
        }
    }
}

private actor MutableExternalScanner: PortScanning {
    private var endpoints: [ListeningEndpoint] = []

    func replace(_ endpoints: [ListeningEndpoint]) {
        self.endpoints = endpoints
    }

    func scan() async throws -> [ListeningEndpoint] {
        endpoints
    }
}

private final class RecordingExternalController: ExternalProcessControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var current: ExternalProcessSnapshot
    private var actions: [ExternalProcessAction] = []

    init(snapshot: ExternalProcessSnapshot) {
        current = snapshot
    }

    var sentActions: [ExternalProcessAction] {
        lock.withLock { actions }
    }

    func replaceIdentity(_ identity: ExternalProcessIdentity) {
        lock.withLock {
            current = ExternalProcessSnapshot(identity: identity, isPaused: current.isPaused)
        }
    }

    func snapshot(processID: Int32) throws -> ExternalProcessSnapshot {
        try lock.withLock {
            guard current.identity.processID == processID else {
                throw ExternalProcessControlError.processUnavailable(processID)
            }
            return current
        }
    }

    func send(_ action: ExternalProcessAction, to identity: ExternalProcessIdentity) throws {
        try lock.withLock {
            guard current.identity == identity else {
                throw ExternalProcessControlError.identityChanged(identity.processID)
            }
            actions.append(action)
            if action != .stop {
                current = ExternalProcessSnapshot(identity: identity, isPaused: action == .pause)
            }
        }
    }
}

private final class RecordingSupervisor: ProcessSupervising, @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0
    private var stops: [UUID] = []

    var startCount: Int { lock.withLock { starts } }
    var stoppedServiceIDs: [UUID] { lock.withLock { stops } }

    func start(
        service: ManagedService,
        onOutput: @escaping @Sendable (String) -> Void,
        onTermination: @escaping @Sendable (Int32) -> Void
    ) throws -> Int32 {
        lock.withLock { starts += 1 }
        throw CocoaError(.featureUnsupported)
    }

    func stop(serviceID: UUID) async {
        lock.withLock { stops.append(serviceID) }
    }

    func processIDs(for serviceID: UUID) -> Set<Int32> { [] }
}

private struct ExternalFixtureRepository: ServiceRepository {
    let services: [ManagedService]

    func load() throws -> [ManagedService] { services }
    func save(_ services: [ManagedService]) throws {}
}

private struct AcceptingExternalMatcher: ServiceProcessMatching {
    func matches(service: ManagedService, processID: Int32) -> Bool { true }
}
