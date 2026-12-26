import Foundation
import Darwin
import Testing
@testable import PortDeck

@MainActor
@Suite struct AppStoreReliabilityTests {
    @Test func retainedTemporaryProcess_reopensAndControlsVerifiedIdentity() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeck-Live-Recovery-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.currentDirectoryURL = root
        try process.run()
        let controller = DefaultExternalProcessController()
        let identity = try controller.snapshot(processID: process.processIdentifier).identity
        defer {
            if process.isRunning {
                try? controller.send(.stop, to: identity)
                process.waitUntilExit()
            }
        }
        let service = ManagedService(name: "Retained fixture", workingDirectory: root.path,
                                     executable: "/bin/sleep", arguments: ["30"])
        let repository = JSONServiceRepository(fileURL: root.appendingPathComponent("services.json"))
        try repository.save([service])
        try repository.saveProcessRecords([ServiceProcessRecord(service: service, identity: identity)])
        let logRepository = FileLogRepository(rootURL: root.appendingPathComponent("logs"))
        let run = try logRepository.beginRun(serviceID: service.id, command: "sleep 30", startedAt: Date())
        try logRepository.append("previous capture\n", serviceID: service.id, runID: run.id)
        // A new store has no Process/pipe relationship to the retained process.
        let reopened = AppStore(scanner: ReliabilityScanner(), repository: repository, logRepository: logRepository)
        #expect(reopened.recoveredServiceIDs.contains(service.id))
        #expect(reopened.runtimeStates[service.id] == .runningExternally(pid: identity.processID))
        let pause = try #require(await reopened.prepareExternalServiceControl(service, action: .pause))
        await reopened.controlExternalService(pause)
        #expect(try controller.snapshot(processID: identity.processID).isPaused)
        let resume = try #require(await reopened.prepareExternalServiceControl(service, action: .resume))
        await reopened.controlExternalService(resume)
        #expect(try !controller.snapshot(processID: identity.processID).isPaused)
        let stop = try #require(await reopened.prepareExternalServiceControl(service, action: .stop))
        await reopened.controlExternalService(stop)
        process.waitUntilExit()
        #expect(reopened.runtimeStates[service.id] == .stopped)
        #expect(reopened.recoveredServiceIDs.isEmpty)
        #expect(try repository.loadProcessRecords().isEmpty)
        #expect(reopened.logRuns[service.id]?.first?.outcome == .interrupted)
        #expect(try logRepository.content(serviceID: service.id, runID: run.id) == "previous capture\n")
    }

    @Test func samePortWithoutCommandAndDirectoryProof_isOnlyOccupied() async throws {
        let fixture = try ReliabilityFixture(matches: false)
        defer { fixture.clean() }
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        #expect(fixture.store.runtimeStates[fixture.service.id] == .portOccupied(port: 4000, pid: ReliabilityFixture.pid))
        #expect(fixture.store.endpoints.first?.managedServiceID == nil)
        #expect(await fixture.store.prepareExternalServiceControl(fixture.service, action: .stop) == nil)
        #expect(fixture.controller.actions.isEmpty)
    }

    @Test func adoptOccupiedPort_allowsConfirmedControlWithoutCommandMatch() async throws {
        let fixture = try ReliabilityFixture(matches: false)
        defer { fixture.clean() }
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        #expect(fixture.store.runtimeStates[fixture.service.id] == .portOccupied(port: 4000, pid: ReliabilityFixture.pid))

        let adoption = try #require(fixture.store.occupiedProcessRequest(fixture.service, replacing: false))
        await fixture.store.confirmOccupiedProcess(adoption)

        #expect(fixture.store.runtimeStates[fixture.service.id] == .runningExternally(pid: ReliabilityFixture.pid))
        let request = try #require(await fixture.store.prepareExternalServiceControl(fixture.service, action: .pause))
        await fixture.store.controlExternalService(request)
        #expect(fixture.controller.actions == [.pause])
        #expect(fixture.store.runtimeStates[fixture.service.id] == .pausedExternally(pid: ReliabilityFixture.pid))
    }

    @Test func stopOccupiedProcessAndStart_waitsForPortThenLaunchesSavedService() async throws {
        let fixture = try ReliabilityFixture(matches: false)
        defer { fixture.clean() }
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        await fixture.scanner.clearAfterPreflight()

        let replacement = try #require(fixture.store.occupiedProcessRequest(fixture.service, replacing: true))
        await fixture.store.confirmOccupiedProcess(replacement)

        #expect(fixture.controller.actions == [.stop])
        try await eventually { fixture.supervisor.startCount == 1 }
        #expect(fixture.supervisor.startCount == 1)
    }

    @Test func changedListenerAfterConfirmation_preventsStopAndStart() async throws {
        let fixture = try ReliabilityFixture(matches: false)
        defer { fixture.clean() }
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        let request = try #require(fixture.store.occupiedProcessRequest(fixture.service, replacing: true))
        await fixture.scanner.replace([])
        await fixture.store.confirmOccupiedProcess(request)
        #expect(fixture.controller.actions.isEmpty)
        #expect(fixture.supervisor.startCount == 0)
    }

    @Test func failedSave_preservesConfigurationAndHistory() throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        let store = AppStore(repository: ReadOnlyServices(service: fixture.service), logRepository: fixture.logs)
        let run = try fixture.logs.beginRun(serviceID: fixture.service.id, command: "fixture")
        try fixture.logs.append("retained", serviceID: fixture.service.id, runID: run.id)
        var changed = fixture.service
        changed.name = "Changed"
        #expect(throws: (any Error).self) { try store.updateService(changed) }
        changed.id = UUID()
        #expect(throws: (any Error).self) { try store.addService(changed) }
        store.removeService(fixture.service)
        #expect(store.services == [fixture.service])
        #expect(store.lastError?.contains("无法删除") == true)
        #expect(try fixture.logs.content(serviceID: fixture.service.id, runID: run.id) == "retained")
    }

    @Test func duplicateIDs_doNotCrashOrOverwriteConfiguration() throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        let repo = JSONServiceRepository(fileURL: fixture.root.appendingPathComponent("services.json"))
        let initial = [fixture.service, fixture.service]
        try repo.save(initial)
        let store = AppStore(repository: repo, logRepository: fixture.logs)
        #expect(store.services.isEmpty)
        #expect(store.lastError?.contains("重复") == true)
        #expect(throws: (any Error).self) { try store.addService(fixture.service) }
        #expect(try repo.load() == initial)
    }

    @Test func failedRefresh_keepsSnapshotDisablesOpenAndRecoversWithoutModal() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        let snapshot = fixture.store.endpoints
        #expect(fixture.store.canOpenService(fixture.service))
        await fixture.scanner.fail()
        await fixture.store.refreshEndpoints()
        #expect(fixture.store.endpoints == snapshot)
        #expect(fixture.store.scanError != nil)
        #expect(fixture.store.lastError == nil)
        #expect(!fixture.store.canOpenService(fixture.service))
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        #expect(fixture.store.scanError == nil)
        #expect(fixture.store.canOpenService(fixture.service))
    }

    @Test func expectedPort_isOpenedBeforeLowerAuxiliaryPort() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        let browser = RecordingBrowser()
        let store = AppStore(httpProbe: AcceptingProbe(), browserOpener: browser,
                             repository: fixture.repository, logRepository: fixture.logs)
        let service = fixture.service
        store.runtimeStates[service.id] = .running(pid: ReliabilityFixture.pid)
        store.endpoints = [3000, 4000].map {
            ListeningEndpoint(processID: ReliabilityFixture.pid, processName: "fixture", address: "127.0.0.1",
                              port: $0, ipVersion: .ipv4, managedServiceID: service.id)
        }
        await store.openService(service)
        #expect(browser.opened == [4000])
        await store.openEndpoint(store.endpoints[0])
        #expect(browser.opened == [4000, 3000])
        store.runtimeStates[service.id] = .pausedExternally(pid: ReliabilityFixture.pid)
        await store.openService(service)
        #expect(browser.opened == [4000, 3000])
    }

    @Test func stalePortSnapshot_cannotBypassFreshLaunchConflictCheck() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        #expect(fixture.store.endpoints.isEmpty)
        await fixture.scanner.replace([fixture.endpoint])
        fixture.store.startService(fixture.service)
        try await eventually { fixture.store.runtimeStates[fixture.service.id] != .starting }
        #expect(fixture.supervisor.startCount == 0)
        #expect(fixture.store.runtimeStates[fixture.service.id] == .portOccupied(port: 4000, pid: ReliabilityFixture.pid))
        #expect(fixture.store.lastError?.contains("修改端口") == true)
        #expect(fixture.store.logRuns[fixture.service.id]?.isEmpty != false)
    }

    @Test func invalidDirectory_refusesLaunchWithActionableError() async throws {
        var service = ReliabilityFixture.service()
        service.workingDirectory = "/PortDeck-does-not-exist-\(UUID().uuidString)"
        let fixture = try ReliabilityFixture(service: service)
        defer { fixture.clean() }
        fixture.store.startService(service)
        try await eventually { fixture.store.runtimeStates[service.id] != .starting }
        #expect(fixture.supervisor.startCount == 0)
        #expect(fixture.store.lastError?.contains("工作目录") == true)
    }

    @Test func scanFailure_refusesToLaunchIntoUnknownPortState() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        await fixture.scanner.fail()
        fixture.store.startService(fixture.service)
        try await eventually { fixture.store.runtimeStates[fixture.service.id] != .starting }
        #expect(fixture.supervisor.startCount == 0)
        #expect(fixture.store.lastError != nil)
    }

    @Test func recoverVerifiedNonListener_restoresConfirmedControlWithoutLiveLogs() async throws {
        var service = ReliabilityFixture.service()
        service.expectedPort = nil
        let fixture = try ReliabilityFixture(service: service, recovered: true)
        defer { fixture.clean() }
        let run = try #require(fixture.store.logRuns[service.id]?.first)
        #expect(fixture.store.runtimeStates[service.id] == .runningExternally(pid: ReliabilityFixture.pid))
        #expect(!fixture.store.hasManagedRunningServices)
        #expect(run.outcome == .interrupted)
        #expect(await fixture.store.savedLogContent(for: run) == "before app closed\n")
        #expect(fixture.store.serviceLogNotice(for: service.id)?.contains("无法重新接入") == true)
        let request = try #require(await fixture.store.prepareExternalServiceControl(service, action: .pause))
        #expect(request.port == nil)
        #expect(request.relatedPorts.isEmpty)
        await fixture.store.controlExternalService(request)
        #expect(fixture.controller.actions == [.pause])
        #expect(fixture.store.runtimeStates[service.id] == .pausedExternally(pid: ReliabilityFixture.pid))
    }

    @Test func reusedPIDFromRecovery_doesNotRecoverOrOfferControl() async throws {
        let fixture = try ReliabilityFixture(recovered: true, reusedPID: true, matches: false)
        defer { fixture.clean() }
        #expect(fixture.store.runtimeStates[fixture.service.id] == .stopped)
        #expect(fixture.store.recoveredServiceIDs.isEmpty)
        #expect(fixture.repository.records.isEmpty)
        await fixture.scanner.replace([fixture.endpoint])
        await fixture.store.refreshEndpoints()
        #expect(fixture.store.runtimeStates[fixture.service.id] == .portOccupied(port: 4000, pid: ReliabilityFixture.pid))
        #expect(await fixture.store.prepareExternalServiceControl(fixture.service, action: .stop) == nil)
        #expect(fixture.controller.actions.isEmpty)
    }

    @Test func recoveredConfigurationChanged_discardsSavedControl() async throws {
        let fixture = try ReliabilityFixture(recovered: true, mismatchedConfiguration: true)
        defer { fixture.clean() }
        #expect(fixture.store.recoveredServiceIDs.isEmpty)
        #expect(fixture.repository.records.isEmpty)
    }

    @Test func lateOldOutput_neverEntersNewRunAndTailPrecedesFinishedState() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        let first = try #require(fixture.store.logRuns[fixture.service.id]?.first)
        fixture.supervisor.emit("old-tail\n", run: 0)
        fixture.supervisor.finish(run: 0)
        try await eventually { fixture.store.logRuns[fixture.service.id]?.first?.outcome == .succeeded }
        #expect(try fixture.logs.content(serviceID: fixture.service.id, runID: first.id).hasSuffix("old-tail\n"))
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 2 }
        let second = try #require(fixture.store.logRuns[fixture.service.id]?.first)
        #expect(first.id != second.id)
        // Even an adapter that invokes a callback after termination cannot append
        // to the next run: the previous stream is already finished.
        fixture.supervisor.emit("late-old-output\n", run: 0)
        fixture.supervisor.emit("new-tail\n", run: 1)
        fixture.supervisor.finish(run: 1)
        try await eventually { fixture.store.logRuns[fixture.service.id]?.first?.outcome == .succeeded }
        let firstContent = try fixture.logs.content(serviceID: fixture.service.id, runID: first.id)
        let secondContent = try fixture.logs.content(serviceID: fixture.service.id, runID: second.id)
        #expect(firstContent.contains("old-tail"))
        #expect(!firstContent.contains("new-tail"))
        #expect(secondContent.hasSuffix("new-tail\n"))
        #expect(!secondContent.contains("old-tail"))
        #expect(!secondContent.contains("late-old"))
    }

    @Test func restart_waitsForStopTailBeforeStartingNextRun() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        let first = try #require(fixture.store.logRuns[fixture.service.id]?.first)
        await fixture.store.restartService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 2 }
        #expect(try fixture.logs.content(serviceID: fixture.service.id, runID: first.id).hasSuffix("stop-tail\n"))
        #expect(fixture.store.logRuns[fixture.service.id]?.first { $0.id == first.id }?.outcome == .stopped)
        fixture.supervisor.finish(run: 1)
        try await eventually { fixture.store.runtimeStates[fixture.service.id] == .stopped }
    }

    @Test func unterminatedLine_hasBoundedLiveBuffer() async throws {
        let fixture = try ReliabilityFixture()
        defer { fixture.clean() }
        fixture.store.startService(fixture.service)
        try await eventually { fixture.supervisor.startCount == 1 }
        fixture.supervisor.emit(String(repeating: "x", count: 2 * 1_024 * 1_024), run: 0)
        fixture.supervisor.finish(run: 0)
        try await eventually { fixture.store.runtimeStates[fixture.service.id] == .stopped }
        #expect((fixture.store.logs[fixture.service.id]?.utf8.count ?? 0) <= 1_024 * 1_024)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Timed out waiting for main-actor service events")
        throw CocoaError(.coderInvalidValue)
    }
}

@MainActor
private struct ReliabilityFixture {
    static let pid: Int32 = 987_643
    let service: ManagedService
    let repository: ReliabilityRepository
    let scanner = ReliabilityScanner()
    let supervisor = ReliabilitySupervisor()
    let controller: ReliabilityController
    let logs: FileLogRepository
    let root: URL
    let store: AppStore

    nonisolated static func service() -> ManagedService {
        ManagedService(name: "Fixture", workingDirectory: "/tmp", executable: "/usr/bin/false", expectedPort: 4000)
    }

    init(service: ManagedService = ReliabilityFixture.service(), recovered: Bool = false, reusedPID: Bool = false,
         mismatchedConfiguration: Bool = false, matches: Bool = true) throws {
        self.service = service
        root = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeck-Reliability-\(UUID().uuidString)")
        logs = FileLogRepository(rootURL: root)
        let identity = ExternalProcessIdentity(processID: Self.pid, startSeconds: 100, startMicroseconds: 10)
        controller = ReliabilityController(identity: reusedPID
            ? ExternalProcessIdentity(processID: Self.pid, startSeconds: 200, startMicroseconds: 10) : identity)
        var launch = ServiceLaunchOptions(port: service.expectedPort, portMode: service.effectivePortLaunchMode).applying(to: service)
        if mismatchedConfiguration { launch.arguments.append("different-project") }
        repository = ReliabilityRepository(services: [service], records: recovered ? [ServiceProcessRecord(service: launch, identity: identity)] : [])
        if recovered {
            let run = try logs.beginRun(serviceID: service.id, command: "fixture", startedAt: Date())
            try logs.append("before app closed\n", serviceID: service.id, runID: run.id)
        }
        store = AppStore(scanner: scanner, processSupervisor: supervisor, externalProcessController: controller,
                         processMatcher: ReliabilityMatcher(value: matches), repository: repository, logRepository: logs)
    }

    var endpoint: ListeningEndpoint {
        ListeningEndpoint(processID: Self.pid, processName: "fixture", address: "127.0.0.1", port: 4000, ipVersion: .ipv4)
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}

private struct ReliabilityMatcher: ServiceProcessMatching {
    let value: Bool
    func matches(service: ManagedService, processID: Int32) -> Bool { value }
}

private actor ReliabilityScanner: PortScanning {
    var endpoints: [ListeningEndpoint] = []
    var shouldFail = false
    var scansBeforeClearing: Int?
    func replace(_ endpoints: [ListeningEndpoint]) { self.endpoints = endpoints; shouldFail = false }
    func fail() { shouldFail = true }
    func clearAfterPreflight() { scansBeforeClearing = 1 }
    func scan() async throws -> [ListeningEndpoint] {
        if shouldFail { throw CocoaError(.fileReadNoPermission) }
        if let remaining = scansBeforeClearing {
            if remaining == 0 { endpoints = []; scansBeforeClearing = nil }
            else { scansBeforeClearing = remaining - 1 }
        }
        return endpoints
    }
}

private final class ReliabilityRepository: ServiceRepository, ServiceProcessRecordPersisting, @unchecked Sendable {
    private let lock = NSLock()
    private let services: [ManagedService]
    private var savedRecords: [ServiceProcessRecord]
    init(services: [ManagedService], records: [ServiceProcessRecord]) { self.services = services; savedRecords = records }
    var records: [ServiceProcessRecord] { lock.withLock { savedRecords } }
    func load() throws -> [ManagedService] { services }
    func save(_ services: [ManagedService]) throws {}
    func loadProcessRecords() throws -> [ServiceProcessRecord] { records }
    func saveProcessRecords(_ records: [ServiceProcessRecord]) throws { lock.withLock { savedRecords = records } }
}

private final class ReliabilityController: ExternalProcessControlling, @unchecked Sendable {
    private let lock = NSLock()
    private var identity: ExternalProcessIdentity
    private var paused = false
    private var sentActions: [ExternalProcessAction] = []
    init(identity: ExternalProcessIdentity) { self.identity = identity }
    var actions: [ExternalProcessAction] { lock.withLock { sentActions } }
    func snapshot(processID: Int32) throws -> ExternalProcessSnapshot {
        try lock.withLock {
            guard identity.processID == processID else { throw ExternalProcessControlError.processUnavailable(processID) }
            return ExternalProcessSnapshot(identity: identity, isPaused: paused)
        }
    }
    func send(_ action: ExternalProcessAction, to identity: ExternalProcessIdentity) throws {
        try lock.withLock {
            guard self.identity == identity else { throw ExternalProcessControlError.identityChanged(identity.processID) }
            sentActions.append(action)
            paused = action == .pause
        }
    }
}

private final class ReliabilitySupervisor: ProcessSupervising, @unchecked Sendable {
    private struct Run { let output: @Sendable (String) -> Void; let termination: @Sendable (Int32) -> Void }
    private let lock = NSLock()
    private var runs: [Run] = []
    private var running = false
    var startCount: Int { lock.withLock { runs.count } }
    func start(service: ManagedService, onOutput: @escaping @Sendable (String) -> Void,
               onTermination: @escaping @Sendable (Int32) -> Void) throws -> Int32 {
        lock.withLock { runs.append(Run(output: onOutput, termination: onTermination)); running = true }
        return 987_643
    }
    func stop(serviceID: UUID) async {
        let index = lock.withLock { runs.count - 1 }
        emit("stop-tail\n", run: index)
        finish(run: index)
    }
    func processIDs(for serviceID: UUID) -> Set<Int32> { lock.withLock { running ? [987_643] : [] } }
    func emit(_ text: String, run: Int) { lock.withLock { runs[run] }.output(text) }
    func finish(run: Int) {
        let value = lock.withLock { running = false; return runs[run] }
        value.termination(0)
    }
}

private struct AcceptingProbe: HTTPProbing {
    func probe(port: Int, preferredScheme: WebScheme) async -> URL? {
        URL(string: "http://127.0.0.1:\(port)")
    }
}

private final class RecordingBrowser: BrowserOpening, @unchecked Sendable {
    private let lock = NSLock()
    private var ports: [Int] = []
    var opened: [Int] { lock.withLock { ports } }
    func availableBrowsers() -> [BrowserOption] { [] }
    func open(_ url: URL, preferredBrowserID: String) async throws {
        if let port = url.port { lock.withLock { ports.append(port) } }
    }
}

private struct ReadOnlyServices: ServiceRepository {
    let service: ManagedService
    func load() throws -> [ManagedService] { [service] }
    func save(_ services: [ManagedService]) throws { throw CocoaError(.fileWriteNoPermission) }
}
