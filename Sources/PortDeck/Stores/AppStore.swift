import AppKit
import Darwin
import Foundation
import Observation

@MainActor
@Observable
final class AppStore {
    var services: [ManagedService] = []
    var endpoints: [ListeningEndpoint] = [] {
        didSet { serviceIndex = ServiceListIndex(endpoints: endpoints) }
    }
    private(set) var serviceIndex = ServiceListIndex(endpoints: [])
    var runtimeStates: [UUID: ServiceRuntimeState] = [:]
    var logs: [UUID: String] = [:]
    var logRuns: [UUID: [ServiceLogRun]] = [:]
    var tunnels: [UUID: TunnelSession] = [:]
    var dockerContainers: [DockerContainer] = []
    var dockerRuntimeState: DockerRuntimeState = .stopped
    var ollamaModels: [OllamaModel] = []
    var ollamaStatus: OllamaStatus = .checking
    var ollamaPulls: [String: OllamaPullProgress] = [:]
    var ollamaChatText = ""
    var lastError: String?
    private(set) var scanError: String?
    private(set) var hasScanned = false
    @ObservationIgnored private var dockerRefreshID: UUID?
    @ObservationIgnored private var dockerMonitoringTask: Task<Void, Never>?
    private(set) var recoveredServiceIDs: Set<UUID> = []
    private(set) var isPreparingToQuit = false

    @ObservationIgnored private let scanner: PortScanning
    @ObservationIgnored private let processSupervisor: ProcessSupervising
    @ObservationIgnored private let externalProcessController: ExternalProcessControlling
    @ObservationIgnored private let launchValidator: any ServiceLaunchValidating
    @ObservationIgnored private let processMatcher: any ServiceProcessMatching
    @ObservationIgnored private let processRecordRepository: (any ServiceProcessRecordPersisting)?
    @ObservationIgnored private let httpProbe: HTTPProbing
    @ObservationIgnored private let browserOpener: BrowserOpening
    @ObservationIgnored private let dockerManager: DockerManaging
    @ObservationIgnored private let ollamaManager: OllamaManaging
    @ObservationIgnored private let tunnelManager: TunnelManaging
    @ObservationIgnored private var configurationUnavailable = false
    @ObservationIgnored private let repository: ServiceRepository
    @ObservationIgnored private let logRepository: LogRepository
    @ObservationIgnored private var monitoringTask: Task<Void, Never>?
    @ObservationIgnored private var scanInProgress = false
    @ObservationIgnored private var currentLogRunIDs: [UUID: UUID] = [:]
    @ObservationIgnored private var processRecords: [UUID: ServiceProcessRecord] = [:]
    @ObservationIgnored private var externalIdentities: [UUID: ExternalProcessIdentity] = [:]
    @ObservationIgnored private var adoptedServiceIDs: Set<UUID> = []
    @ObservationIgnored private var activeLaunchIDs: [UUID: UUID] = [:]
    @ObservationIgnored private var outputTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var endpointIdentities: [String: ExternalProcessIdentity] = [:]
    @ObservationIgnored private var tunnelStartIDs: [UUID: UUID] = [:]
    @ObservationIgnored private var tunnelStartTasks: [UUID: Task<TunnelSession, Error>] = [:]

    init(
        scanner: PortScanning = DefaultPortScanner(),
        processSupervisor: ProcessSupervising = DefaultProcessSupervisor(),
        externalProcessController: ExternalProcessControlling = DefaultExternalProcessController(),
        launchValidator: any ServiceLaunchValidating = DefaultServiceLaunchValidator(),
        processMatcher: any ServiceProcessMatching = DefaultServiceProcessMatcher(),
        processRecordRepository: (any ServiceProcessRecordPersisting)? = nil,
        httpProbe: HTTPProbing = DefaultHTTPProbe(),
        browserOpener: BrowserOpening = DefaultBrowserOpener(),
        dockerManager: DockerManaging = DockerCLIManager(),
        ollamaManager: OllamaManaging = OllamaHTTPManager(),
        tunnelManager: TunnelManaging = QuickTunnelManager(),
        repository: ServiceRepository = JSONServiceRepository(),
        logRepository: LogRepository = FileLogRepository()
    ) {
        self.scanner = scanner
        self.processSupervisor = processSupervisor
        self.externalProcessController = externalProcessController
        self.launchValidator = launchValidator
        self.processMatcher = processMatcher
        self.processRecordRepository = processRecordRepository ?? (repository as? any ServiceProcessRecordPersisting)
        self.httpProbe = httpProbe
        self.browserOpener = browserOpener
        self.dockerManager = dockerManager
        self.ollamaManager = ollamaManager
        self.tunnelManager = tunnelManager
        self.repository = repository
        self.logRepository = logRepository

        UserDefaults.standard.register(defaults: [
            PortDeckDefaults.browserBundleIdentifier: BrowserOption.chromeBundleIdentifier
        ])

        do {
            let loaded = try repository.load()
            guard Set(loaded.map(\.id)).count == loaded.count else {
                throw ConfigurationError.duplicateID
            }
            services = loaded
        } catch {
            configurationUnavailable = true
            lastError = "无法读取服务配置，已暂停写入。请检查 services.json 并重新打开应用。\n\(error.localizedDescription)"
        }
        runtimeStates = Dictionary(uniqueKeysWithValues: services.map { ($0.id, .stopped) })
        for service in services {
            do {
                logRuns[service.id] = try logRepository.loadRuns(serviceID: service.id)
            } catch {
                lastError = "无法读取 \(service.name) 的历史日志：\(error.localizedDescription)"
            }
        }
        if !configurationUnavailable { restoreRunningProcesses() }
    }

    var hasRunningServices: Bool {
        runtimeStates.values.contains { $0.isActive }
    }

    var hasManagedRunningServices: Bool {
        !activeLaunchIDs.isEmpty || runtimeStates.values.contains { $0.isManaged || $0 == .stopping }
    }

    var hasActiveTunnels: Bool {
        if !tunnelStartIDs.isEmpty { return true }
        if let lifecycle = tunnelManager as? any TunnelLifecycleManaging {
            return !lifecycle.activeTunnelServiceIDs().isEmpty
        }
        return tunnels.values.contains { $0.status == .starting || $0.status == .active }
    }

    var cloudflaredInstallation: String? {
        tunnelManager.cloudflaredPath()
    }

    var availableBrowsers: [BrowserOption] {
        browserOpener.availableBrowsers()
    }

    var defaultBrowserID: String {
        UserDefaults.standard.string(forKey: PortDeckDefaults.browserBundleIdentifier)
            ?? BrowserOption.chromeBundleIdentifier
    }

    var isDockerAvailable: Bool {
        dockerManager.isAvailable
    }

    var isDockerDesktopInstalled: Bool {
        dockerManager.isDesktopInstalled
    }

    var ollamaManagerBaseURLString: String { ollamaManager.baseURL.absoluteString }
    var ollamaModelsDirectoryURL: URL { OllamaHTTPManager.modelsDirectory }

    var lmStudioEndpoint: ListeningEndpoint? {
        let candidates = endpoints.filter { $0.managedServiceID == nil && $0.isLMStudio }
        return candidates.first(where: { $0.port == 1234 }) ?? candidates.first
    }

    var isLMStudioInstalled: Bool {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "ai.elementlabs.lmstudio") != nil
            || FileManager.default.fileExists(atPath: "/Applications/LM Studio.app")
            || FileManager.default.fileExists(
                atPath: FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Applications/LM Studio.app").path
            )
    }

    func openLMStudio() {
        let workspace = NSWorkspace.shared
        let applicationURL = workspace.urlForApplication(withBundleIdentifier: "ai.elementlabs.lmstudio")
            ?? [URL(fileURLWithPath: "/Applications/LM Studio.app"),
                FileManager.default.homeDirectoryForCurrentUser
                    .appendingPathComponent("Applications/LM Studio.app")]
                .first(where: { FileManager.default.fileExists(atPath: $0.path) })

        guard let applicationURL else {
            lastError = "未找到 LM Studio。请先从 lmstudio.ai 安装应用。"
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        workspace.openApplication(at: applicationURL, configuration: configuration) { _, error in
            if let error {
                Task { @MainActor [weak self] in
                    self?.lastError = "无法打开 LM Studio：\(error.localizedDescription)"
                }
            }
        }
    }

    func startMonitoring() {
        guard monitoringTask == nil else { return }
        monitoringTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                self?.refreshTunnelSessions()
                await self?.refreshEndpoints()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        // A slow Docker daemon must not block port changes or tunnel status.
        dockerMonitoringTask = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                await self?.refreshDockerContainers()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    func refreshAll() async {
        refreshTunnelSessions()
        async let docker: Void = refreshDockerContainers()
        await refreshEndpoints()
        await docker
    }

    func refreshOllama() async {
        ollamaStatus = .checking
        do {
            ollamaModels = try await ollamaManager.listModels()
            ollamaStatus = .available
        } catch {
            ollamaStatus = .unavailable(error.localizedDescription)
        }
    }

    func pullOllamaModel(named name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            for try await progress in ollamaManager.pullModel(name: trimmed) {
                ollamaPulls[trimmed] = progress
            }
            ollamaModels = try await ollamaManager.listModels()
        } catch {
            ollamaPulls[trimmed] = OllamaPullProgress(modelName: trimmed, status: "失败", completed: nil, total: nil, errorMessage: error.localizedDescription, isFinished: true)
            lastError = error.localizedDescription
        }
    }

    func openOllamaModelsFolder() {
        let directory = ollamaModelsDirectoryURL
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            guard NSWorkspace.shared.open(directory) else {
                lastError = "Finder 无法打开 Ollama 模型目录。"
                return
            }
        } catch {
            lastError = "无法打开 Ollama 模型目录：\(error.localizedDescription)"
        }
    }

    func deleteOllamaModel(_ model: OllamaModel) async {
        do {
            try await ollamaManager.deleteModel(name: model.name)
            ollamaModels.removeAll { $0.name == model.name }
        } catch { lastError = error.localizedDescription }
    }

    func ollamaModelDetails(_ model: OllamaModel) async -> OllamaModel? {
        do { return try await ollamaManager.showModel(name: model.name) }
        catch { lastError = error.localizedDescription; return nil }
    }

    func chatWithOllama(model: OllamaModel, prompt: String) async {
        ollamaChatText = ""
        let messages = [OllamaChatMessage(role: "user", content: prompt)]
        do {
            for try await chunk in ollamaManager.chat(model: model.name, messages: messages) { ollamaChatText += chunk }
        } catch { lastError = error.localizedDescription }
    }

    func refreshDockerContainers() async {
        guard dockerRuntimeState != .starting else { return }
        let refreshID = UUID()
        dockerRefreshID = refreshID
        guard dockerManager.isAvailable else {
            if dockerRuntimeState != .cliMissing { dockerRuntimeState = .cliMissing }
            if !dockerContainers.isEmpty { dockerContainers = [] }
            return
        }
        do {
            let containers = try await dockerManager.listContainers()
            guard dockerRefreshID == refreshID else { return }
            if dockerContainers != containers {
                dockerContainers = containers
            }
            if dockerRuntimeState != .running { dockerRuntimeState = .running }
        } catch {
            guard dockerRefreshID == refreshID else { return }
            if case DockerError.runtimeUnavailable = error {
                if dockerRuntimeState != .stopped { dockerRuntimeState = .stopped }
                if !dockerContainers.isEmpty { dockerContainers = [] }
            } else {
                dockerRuntimeState = .failed(error.localizedDescription)
            }
        }
    }

    func startDockerDesktop() async {
        guard dockerRuntimeState != .starting else { return }
        dockerRefreshID = nil
        dockerRuntimeState = .starting

        do {
            try await dockerManager.startDockerDesktop()
            for _ in 0..<20 {
                try? await Task.sleep(for: .seconds(1))
                do {
                    let containers = try await dockerManager.listContainers()
                    dockerContainers = containers
                    dockerRuntimeState = .running
                    await refreshEndpoints()
                    return
                } catch DockerError.runtimeUnavailable {
                    continue
                }
            }
            dockerRuntimeState = .stopped
        } catch {
            dockerRuntimeState = .failed(error.localizedDescription)
        }
    }

    func refreshEndpoints() async {
        guard !scanInProgress else { return }
        scanInProgress = true
        defer { scanInProgress = false }

        do {
            var scanned = try await scanner.scan()
            if scanError != nil { scanError = nil }
            if !hasScanned { hasScanned = true }
            var ownership: [Int32: UUID] = [:]
            for service in services {
                for pid in processSupervisor.processIDs(for: service.id) {
                    ownership[pid] = service.id
                }
            }
            for index in scanned.indices {
                scanned[index].managedServiceID = ownership[scanned[index].processID]
            }
            let endpointIDs = Set(scanned.map(\.id))
            endpointIdentities = endpointIdentities.filter { endpointIDs.contains($0.key) }
            for endpoint in scanned where endpointIdentities[endpoint.id] == nil && ownership[endpoint.processID] == nil {
                endpointIdentities[endpoint.id] = try? externalProcessController.snapshot(processID: endpoint.processID).identity
            }
            reconcileExternallyRunningServices(with: &scanned, ownership: ownership)
            if endpoints != scanned {
                endpoints = scanned
            }
        } catch {
            // Keep the last good snapshot. Background retries must not reopen a modal.
            let message = error.localizedDescription
            if scanError != message { scanError = message }
        }
    }

    func addService(_ service: ManagedService) throws {
        guard self.service(withID: service.id) == nil else { throw ConfigurationError.duplicateID }
        try saveServices(services + [service])
        runtimeStates[service.id] = .stopped
    }

    func updateService(_ service: ManagedService) throws {
        guard let index = services.firstIndex(where: { $0.id == service.id }) else {
            throw ConfigurationError.missingService
        }
        var updated = services
        updated[index] = service
        try saveServices(updated)
        if !(runtimeStates[service.id]?.isActive ?? false) {
            runtimeStates[service.id] = .stopped
        }
    }

    func removeService(_ service: ManagedService) {
        guard !(runtimeStates[service.id]?.isActive ?? false) else {
            lastError = "请先停止服务，再删除配置。"
            return
        }
        guard self.service(withID: service.id) == service else {
            lastError = "服务配置已改变，请重新选择后再删除。"
            return
        }
        stopTunnel(for: service.id)
        guard tunnels[service.id]?.processID == nil else {
            lastError = "公网分享尚未关闭，请先关闭分享再删除。"
            return
        }
        do {
            try saveServices(services.filter { $0.id != service.id })
        } catch {
            lastError = "无法删除服务配置：\(error.localizedDescription)"
            return
        }
        runtimeStates.removeValue(forKey: service.id)
        logs.removeValue(forKey: service.id)
        logRuns.removeValue(forKey: service.id)
        currentLogRunIDs.removeValue(forKey: service.id)
        processRecords.removeValue(forKey: service.id)
        externalIdentities.removeValue(forKey: service.id)
        adoptedServiceIDs.remove(service.id)
        recoveredServiceIDs.remove(service.id)
        persistProcessRecords()
        do {
            _ = try logRepository.clearRuns(serviceID: service.id, keeping: nil)
        } catch {
            lastError = "服务已删除，但历史日志清理失败：\(error.localizedDescription)"
        }
    }

    func startService(_ service: ManagedService) {
        guard !isPreparingToQuit else { return }
        guard !(runtimeStates[service.id]?.isActive ?? false) else {
            lastError = "服务仍在运行或正在切换状态，请先停止或继续当前进程。"
            return
        }
        let launchID = UUID()
        activeLaunchIDs[service.id] = launchID
        runtimeStates[service.id] = .starting
        Task { await launchAfterPreflight(service, launchID: launchID) }
    }

    private func launchAfterPreflight(_ service: ManagedService, launchID: UUID) async {
        let options = ServiceLaunchOptions(port: service.expectedPort, portMode: service.effectivePortLaunchMode)
        let launchedService = options.applying(to: service)
        do {
            try launchValidator.validate(launchedService)
            // Use a fresh scan, not a possibly stale sidebar snapshot. Unknown ownership
            // is still a conflict; preflight never terminates another process.
            let scanned: [ListeningEndpoint]
            do { scanned = try await scanner.scan() }
            catch { throw ServiceStartError.portScanFailed(error.localizedDescription) }
            guard activeLaunchIDs[service.id] == launchID,
                  !isPreparingToQuit,
                  self.service(withID: service.id) == service else {
                throw ServiceStartError.configurationChanged
            }
            if let port = service.expectedPort,
               let conflict = scanned.first(where: { $0.port == port }) {
                runtimeStates[service.id] = .portOccupied(port: port, pid: conflict.processID)
                throw ServiceStartError.portOccupied(port, conflict.processID)
            }
        } catch {
            guard activeLaunchIDs[service.id] == launchID else { return }
            if case .portOccupied = runtimeStates[service.id] {} else {
                runtimeStates[service.id] = .failed(error.localizedDescription)
            }
            activeLaunchIDs.removeValue(forKey: service.id)
            lastError = error.localizedDescription
            return
        }

        let run: ServiceLogRun
        do {
            run = try logRepository.beginRun(serviceID: service.id, command: options.commandPreview(for: service), startedAt: Date())
        } catch {
            runtimeStates[service.id] = .failed(error.localizedDescription)
            activeLaunchIDs.removeValue(forKey: service.id)
            lastError = "无法创建日志记录，服务未启动：\(error.localizedDescription)"
            return
        }
        currentLogRunIDs[service.id] = run.id
        logRuns[service.id] = Array(([run] + (logRuns[service.id] ?? [])).prefix(30))
        logs[service.id] = ""
        recoveredServiceIDs.remove(service.id)
        externalIdentities.removeValue(forKey: service.id)
        appendLog("$ " + run.command + "\n", for: service.id, runID: run.id, launchID: launchID)

        // AsyncStream preserves the supervisor's output-before-termination ordering
        // across the main-actor hop. Every event also carries this exact run identity.
        let (events, continuation) = AsyncStream.makeStream(of: ManagedProcessEvent.self)
        outputTasks[service.id] = Task { [weak self] in
            for await event in events {
                guard let self else { break }
                switch event {
                case .output(let text):
                    self.appendLog(text, for: service.id, runID: run.id, launchID: launchID)
                case .terminated(let status):
                    let isCurrent = self.activeLaunchIDs[service.id] == launchID
                    let wasStopping = isCurrent && self.runtimeStates[service.id] == .stopping
                    if isCurrent, status == -1,
                       let record = self.processRecords[service.id],
                       let snapshot = try? self.externalProcessController.snapshot(processID: record.identity.processID),
                       snapshot.identity == record.identity {
                        self.appendLog("[PortDeck] 日志中继失联，无法重新接入后续输出；服务仍在运行，可确认后控制。\n",
                                       for: service.id, runID: run.id, launchID: launchID)
                        self.finishLogRun(serviceID: service.id, runID: run.id, outcome: .interrupted, exitCode: nil)
                        self.runtimeStates[service.id] = snapshot.isPaused
                            ? .pausedExternally(pid: snapshot.identity.processID)
                            : .runningExternally(pid: snapshot.identity.processID)
                        self.recoveredServiceIDs.insert(service.id)
                        self.externalIdentities[service.id] = snapshot.identity
                        self.activeLaunchIDs.removeValue(forKey: service.id)
                        self.currentLogRunIDs.removeValue(forKey: service.id)
                        self.outputTasks.removeValue(forKey: service.id)
                        self.lastError = "日志采集中断，服务仍在运行，已保留身份记录和确认控制。"
                        await self.refreshEndpoints()
                        continue
                    }
                    self.finishLogRun(serviceID: service.id, runID: run.id,
                                      outcome: wasStopping ? .stopped : (status == 0 ? .succeeded : .failed), exitCode: status)
                    if isCurrent {
                        self.stopTunnel(for: service.id)
                        self.runtimeStates[service.id] = status == 0 || wasStopping
                            ? .stopped : .failed("进程退出码：\(status)")
                        self.activeLaunchIDs.removeValue(forKey: service.id)
                        self.currentLogRunIDs.removeValue(forKey: service.id)
                        self.outputTasks.removeValue(forKey: service.id)
                        self.processRecords.removeValue(forKey: service.id)
                        self.persistProcessRecords()
                        await self.refreshEndpoints()
                    }
                }
            }
        }
        do {
            let pid = try processSupervisor.start(service: launchedService, onOutput: { continuation.yield(.output($0)) },
                                                  onTermination: { continuation.yield(.terminated($0)); continuation.finish() })
            runtimeStates[service.id] = .running(pid: pid)
            if let identity = try? externalProcessController.snapshot(processID: pid).identity {
                processRecords[service.id] = ServiceProcessRecord(service: launchedService, identity: identity)
                persistProcessRecords()
            } else if !processSupervisor.processIDs(for: service.id).isEmpty {
                lastError = "服务已启动，但无法验证其进程身份；退出后将不能自动恢复控制。"
            }
            await refreshEndpoints()
        } catch {
            continuation.finish()
            outputTasks.removeValue(forKey: service.id)
            appendLog("[PortDeck] 启动失败：\(error.localizedDescription)\n", for: service.id, runID: run.id, launchID: launchID)
            activeLaunchIDs.removeValue(forKey: service.id)
            currentLogRunIDs.removeValue(forKey: service.id)
            runtimeStates[service.id] = .failed(error.localizedDescription)
            finishLogRun(serviceID: service.id, runID: run.id, outcome: .failed, exitCode: nil)
            lastError = error.localizedDescription
        }
    }

    func stopService(_ service: ManagedService) async {
        if runtimeStates[service.id] == .starting {
            activeLaunchIDs.removeValue(forKey: service.id)
            runtimeStates[service.id] = .stopped
            return
        }
        guard runtimeStates[service.id]?.isManaged == true || runtimeStates[service.id] == .stopping else {
            if let pid = runtimeStates[service.id]?.externalProcessID {
                lastError = "该服务由外部或恢复的进程运行（PID \(pid)）。请使用停止按钮并确认操作。"
            }
            return
        }
        let launchID = activeLaunchIDs[service.id]
        let outputTask = outputTasks[service.id]
        runtimeStates[service.id] = .stopping
        stopTunnel(for: service.id)
        await processSupervisor.stop(serviceID: service.id)
        let remaining = processSupervisor.processIDs(for: service.id)
        if remaining.isEmpty {
            // The supervisor has drained its reader; now allow the queued main-actor
            // events to finish before a caller can restart this service.
            await outputTask?.value
            if activeLaunchIDs[service.id] == launchID {
                runtimeStates[service.id] = .stopped
            }
        } else if activeLaunchIDs[service.id] == launchID {
            runtimeStates[service.id] = .running(pid: remaining.min() ?? 0)
            lastError = "进程未在 2 秒内退出，PortDeck 不会自动强制终止。"
        }
        await refreshEndpoints()
    }

    func restartService(_ service: ManagedService) async {
        if runtimeStates[service.id]?.isRunning == true {
            await stopService(service)
        }
        if runtimeStates[service.id] == .stopped {
            startService(service)
        }
    }

    func stopAllServices() async {
        let running = services.filter { activeLaunchIDs[$0.id] != nil || runtimeStates[$0.id]?.isManaged == true }
        for service in running {
            await stopService(service)
        }
    }

    func canOpenService(_ service: ManagedService) -> Bool {
        scanError == nil && runtimeStates[service.id]?.isRunning == true
            && endpoints(for: service.id).contains { $0.localSocketAddress != nil }
    }

    func openService(_ service: ManagedService, browserID: String? = nil) async {
        guard let url = await localURL(for: service) else {
            lastError = "没有检测到可打开的 HTTP/HTTPS 端口。"
            return
        }
        await openURL(url, browserID: browserID)
    }

    func openEndpoint(_ endpoint: ListeningEndpoint, browserID: String? = nil) async {
        let service = endpoint.managedServiceID.flatMap(service(withID:))
        guard scanError == nil, endpoints.contains(endpoint),
              service.map(canOpenService) ?? true,
              let url = await httpProbe.probe(endpoint: endpoint, preferredScheme: service?.preferredScheme ?? .automatic),
              scanError == nil, endpoints.contains(endpoint), service.map(canOpenService) ?? true else {
            lastError = "端口 \(endpoint.port) 没有响应 HTTP/HTTPS 请求。"
            return
        }
        await openURL(url, browserID: browserID)
    }

    func openURL(_ url: URL, browserID: String? = nil) async {
        do {
            try await browserOpener.open(url, preferredBrowserID: browserID ?? defaultBrowserID)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func browserName(for browserID: String) -> String {
        availableBrowsers.first(where: { $0.id == browserID })?.name
            ?? (browserID == BrowserOption.chromeBundleIdentifier ? "Google Chrome" : "系统默认浏览器")
    }

    func startDockerContainer(_ container: DockerContainer) async {
        do {
            try await dockerManager.start(containerID: container.id)
            await refreshDockerContainers()
            await refreshEndpoints()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func stopDockerContainer(_ container: DockerContainer) async {
        do {
            try await dockerManager.stop(containerID: container.id)
            await refreshDockerContainers()
            await refreshEndpoints()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func openDockerPort(_ mapping: DockerPortMapping, browserID: String? = nil) async {
        guard mapping.transport.lowercased() == "tcp",
              let url = await httpProbe.probe(endpoint: mapping.hostEndpoint, preferredScheme: .automatic) else {
            lastError = "Docker 宿主端口 \(mapping.hostPort) 没有响应 HTTP/HTTPS 请求。"
            return
        }
        await openURL(url, browserID: browserID)
    }

    func terminateExternalEndpoint(_ endpoint: ListeningEndpoint) async {
        do {
            guard let identity = endpointIdentities[endpoint.id], !isManagedProcess(endpoint.processID) else {
                lastError = "没有可核验的外部进程身份，请刷新端口列表后重试。"
                return
            }
            let current = try await scanner.scan()
            guard current.contains(where: {
                $0.processID == endpoint.processID && $0.port == endpoint.port
            }) else {
                lastError = "端口或进程已经发生变化，未执行终止操作。"
                await refreshEndpoints()
                return
            }

            try externalProcessController.send(.stop, to: identity)
            try? await Task.sleep(nanoseconds: 400_000_000)
            await refreshEndpoints()
        } catch {
            lastError = "终止前复查失败：\(error.localizedDescription)"
        }
    }

    struct OccupiedProcessRequest: Identifiable {
        let service: ManagedService
        let endpoint: ListeningEndpoint
        let identity: ExternalProcessIdentity
        let ports: [Int]
        let replacing: Bool
        let id = UUID()
    }

    func occupiedProcessRequest(_ service: ManagedService, replacing: Bool) -> OccupiedProcessRequest? {
        guard !isPreparingToQuit, scanError == nil, self.service(withID: service.id) == service,
              case .portOccupied(let port, let pid) = runtimeStates[service.id], service.expectedPort == port,
              let endpoint = endpoints.first(where: { $0.port == port && $0.processID == pid }),
              let identity = endpointIdentities[endpoint.id] else { return nil }
        return OccupiedProcessRequest(service: service, endpoint: endpoint, identity: identity,
                                      ports: listeningPorts(pid, in: endpoints), replacing: replacing)
    }

    private func listeningPorts(_ pid: Int32, in scanned: [ListeningEndpoint]) -> [Int] {
        Set(scanned.filter { $0.processID == pid }.map(\.port)).sorted()
    }

    func confirmOccupiedProcess(_ request: OccupiedProcessRequest) async {
        let service = request.service
        let pid = request.identity.processID
        let port = request.endpoint.port
        let launch = ServiceLaunchOptions(port: port, portMode: service.effectivePortLaunchMode).applying(to: service)
        do {
            if request.replacing { try launchValidator.validate(launch) }
            let scanned = try await scanner.scan()
            guard !isPreparingToQuit, self.service(withID: service.id) == service,
                  runtimeStates[service.id] == .portOccupied(port: port, pid: pid),
                  !isManagedProcess(pid), !externalIdentities.values.contains(request.identity),
                  Set(scanned.filter { $0.port == port }.map(\.processID)) == [pid],
                  scanned.contains(where: { $0.id == request.endpoint.id }),
                  listeningPorts(pid, in: scanned) == request.ports,
                  let snapshot = try? externalProcessController.snapshot(processID: pid),
                  snapshot.identity == request.identity else {
                lastError = "端口、进程身份或服务配置已变化，或进程已有归属。请刷新后重试。"
                await refreshEndpoints()
                return
            }
            if !request.replacing {
                externalIdentities[service.id] = snapshot.identity
                adoptedServiceIDs.insert(service.id)
                processRecords[service.id] = ServiceProcessRecord(service: launch, identity: snapshot.identity)
                persistProcessRecords()
                runtimeStates[service.id] = snapshot.isPaused ? .pausedExternally(pid: pid) : .runningExternally(pid: pid)
                await refreshEndpoints()
                return
            }
            try externalProcessController.send(.stop, to: request.identity)
            runtimeStates[service.id] = .stopping
            let deadline = ContinuousClock.now + .seconds(3)
            while ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(100))
                let current = try await scanner.scan()
                guard !isPreparingToQuit, self.service(withID: service.id) == service,
                      runtimeStates[service.id] == .stopping else { return }
                if let listener = current.first(where: { $0.port == port }) {
                    guard listener.processID == pid,
                          try externalProcessController.snapshot(processID: pid).identity == request.identity else {
                        lastError = "端口已由另一个进程占用，请重新核对。"
                        break
                    }
                    continue
                }
                runtimeStates[service.id] = .stopped
                startService(service)
                return
            }
            lastError = lastError ?? "端口 \(port) 仍被占用，请检查原服务是否已退出。"
        } catch {
            lastError = "处理端口 \(port) 时出错：\(error.localizedDescription)"
        }
        if runtimeStates[service.id] == .stopping { runtimeStates[service.id] = .stopped }
        await refreshEndpoints()
    }

    func prepareExternalServiceControl(
        _ service: ManagedService,
        action: ExternalProcessAction
    ) async -> ExternalServiceControlRequest? {
        guard let currentService = self.service(withID: service.id),
              let pid = runtimeStates[service.id]?.externalProcessID,
              let identity = externalIdentities[service.id] else {
            lastError = "服务已不再处于已核验的外部运行状态，请刷新后重试。"
            return nil
        }
        do {
            let scanned = try await scanner.scan()
            guard !isManagedProcess(pid),
                  let snapshot = verifiedExternalSnapshot(service: currentService, processID: pid),
                  snapshot.identity == identity,
                  isRecoveredProcess(service: currentService, identity: identity)
                    || isAdoptedProcess(service: currentService, identity: identity)
                    || scanned.contains(where: { $0.port == currentService.expectedPort && $0.processID == pid }) else {
                lastError = "启动配置、端口或进程身份已经发生变化，未执行操作。"
                await refreshEndpoints()
                return nil
            }
            return ExternalServiceControlRequest(
                serviceID: service.id,
                identity: identity,
                port: currentService.expectedPort,
                relatedPorts: Array(Set(scanned.filter { $0.processID == pid }.map(\.port))).sorted(),
                processName: scanned.first { $0.processID == pid }?.processName ?? currentService.executable,
                action: action
            )
        } catch {
            lastError = "无法准备外部进程操作：\(error.localizedDescription)"
            return nil
        }
    }

    func controlExternalService(_ request: ExternalServiceControlRequest) async {
        do {
            let scanned = try await scanner.scan()
            let pid = request.identity.processID
            guard let currentService = service(withID: request.serviceID),
                  currentService.expectedPort == request.port,
                  externalIdentities[request.serviceID] == request.identity,
                  !isManagedProcess(pid),
                  let snapshot = verifiedExternalSnapshot(service: currentService, processID: pid),
                  snapshot.identity == request.identity,
                  isRecoveredProcess(service: currentService, identity: request.identity)
                    || isAdoptedProcess(service: currentService, identity: request.identity)
                    || scanned.contains(where: { $0.port == request.port && $0.processID == pid }) else {
                lastError = "服务配置、端口或进程身份已经发生变化，未执行操作。"
                await refreshEndpoints()
                return
            }
            // The controller checks PID/start time again immediately before signaling.
            try externalProcessController.send(request.action, to: request.identity)
            switch request.action {
            case .pause:
                runtimeStates[request.serviceID] = .pausedExternally(pid: pid)
                stopTunnel(for: request.serviceID)
            case .resume:
                runtimeStates[request.serviceID] = .runningExternally(pid: pid)
            case .stop:
                stopTunnel(for: request.serviceID)
                try? await Task.sleep(nanoseconds: 400_000_000)
            }
            await refreshEndpoints()
            if request.action == .stop, runtimeStates[request.serviceID] == .stopped {
                processRecords.removeValue(forKey: request.serviceID)
                externalIdentities.removeValue(forKey: request.serviceID)
                recoveredServiceIDs.remove(request.serviceID)
                persistProcessRecords()
            }
        } catch {
            lastError = "外部进程\(request.action.title)失败：\(error.localizedDescription)"
            await refreshEndpoints()
        }
    }

    private func isRecoveredProcess(service: ManagedService, identity: ExternalProcessIdentity) -> Bool {
        guard recoveredServiceIDs.contains(service.id), let record = processRecords[service.id] else { return false }
        let launch = ServiceLaunchOptions(port: service.expectedPort, portMode: service.effectivePortLaunchMode).applying(to: service)
        return record.identity == identity && record.matches(configuration: launch)
    }

    private func isAdoptedProcess(service: ManagedService, identity: ExternalProcessIdentity) -> Bool {
        adoptedServiceIDs.contains(service.id) && externalIdentities[service.id] == identity
    }

    private func verifiedExternalSnapshot(service: ManagedService, processID: Int32) -> ExternalProcessSnapshot? {
        guard let before = try? externalProcessController.snapshot(processID: processID) else { return nil }
        if let expected = externalIdentities[service.id], expected.processID == processID, expected != before.identity {
            return nil
        }
        if isRecoveredProcess(service: service, identity: before.identity)
            || isAdoptedProcess(service: service, identity: before.identity) { return before }
        let launch = ServiceLaunchOptions(port: service.expectedPort, portMode: service.effectivePortLaunchMode).applying(to: service)
        guard processMatcher.matches(service: launch, processID: processID),
              let after = try? externalProcessController.snapshot(processID: processID), after.identity == before.identity else { return nil }
        return after
    }

    private func isManagedProcess(_ pid: Int32) -> Bool {
        services.contains { processSupervisor.processIDs(for: $0.id).contains(pid) }
    }

    func refreshTunnelSessions() {
        guard let lifecycle = tunnelManager as? any TunnelLifecycleManaging else { return }
        let snapshots = lifecycle.tunnelSessionSnapshots()
        for (serviceID, session) in snapshots {
            if tunnels[serviceID] != session { tunnels[serviceID] = session }
        }
    }

    func startTunnel(for service: ManagedService) async {
        guard !isPreparingToQuit, tunnelStartIDs[service.id] == nil else { return }
        refreshTunnelSessions()
        if let lifecycle = tunnelManager as? any TunnelLifecycleManaging {
            guard !lifecycle.activeTunnelServiceIDs().contains(service.id) else { return }
        } else if tunnels[service.id]?.status == .active { return }

        // Clear diagnostics for an already exited session before preparing a new one.
        tunnelManager.stop(serviceID: service.id)
        let startID = UUID()
        tunnelStartIDs[service.id] = startID
        tunnels[service.id] = TunnelSession(serviceID: service.id, publicURL: nil, processID: nil,
                                           status: .starting, errorMessage: nil)
        defer {
            if tunnelStartIDs[service.id] == startID {
                tunnelStartIDs.removeValue(forKey: service.id)
                tunnelStartTasks.removeValue(forKey: service.id)
            }
        }
        let localURL = await localURL(for: service)
        guard tunnelStartIDs[service.id] == startID, !isPreparingToQuit else { return }
        guard let localURL else {
            let message = "服务没有经核验且可公开的 HTTP/HTTPS 地址。"
            tunnels[service.id] = TunnelSession(serviceID: service.id, publicURL: nil, processID: nil,
                                               status: .failed, errorMessage: message)
            lastError = message
            return
        }

        let manager = tunnelManager
        let task = Task { try await manager.start(serviceID: service.id, localURL: localURL) }
        tunnelStartTasks[service.id] = task
        do {
            let session = try await task.value
            guard tunnelStartIDs[service.id] == startID, !isPreparingToQuit else { return }
            tunnels[service.id] = session
            refreshTunnelSessions()
        } catch is CancellationError {
            // Explicit cancellation must not resurrect a stopped or replacement session.
            if tunnelStartIDs[service.id] == startID {
                tunnels.removeValue(forKey: service.id)
                refreshTunnelSessions()
            }
        } catch {
            guard tunnelStartIDs[service.id] == startID, !isPreparingToQuit else { return }
            let message = error.localizedDescription
            tunnels[service.id] = TunnelSession(serviceID: service.id, publicURL: nil, processID: nil,
                                               status: .failed, errorMessage: message)
            refreshTunnelSessions()
            lastError = message
        }
    }

    func stopTunnel(for serviceID: UUID) {
        tunnelStartIDs.removeValue(forKey: serviceID)
        tunnelStartTasks.removeValue(forKey: serviceID)?.cancel()
        tunnelManager.stop(serviceID: serviceID)
        tunnels.removeValue(forKey: serviceID)
        refreshTunnelSessions()
    }

    /// Both exit choices close public shares. Only an explicit choice stops managed services.
    func prepareToQuit(stoppingServices: Bool) async -> Bool {
        guard !isPreparingToQuit else { return false }
        isPreparingToQuit = true
        for service in services where runtimeStates[service.id] == .starting {
            await stopService(service)
        }
        let pendingTunnelIDs = Set(tunnelStartIDs.keys).union(tunnels.keys)
        tunnelStartIDs.removeAll()
        for task in tunnelStartTasks.values { task.cancel() }
        tunnelStartTasks.removeAll()

        let manager = tunnelManager
        await Task.detached(priority: .utility) {
            if let lifecycle = manager as? any TunnelLifecycleManaging {
                lifecycle.stopAllTunnels()
            } else {
                for serviceID in pendingTunnelIDs { manager.stop(serviceID: serviceID) }
            }
        }.value
        tunnels.removeAll()
        refreshTunnelSessions()
        if hasActiveTunnels {
            lastError = "仍有公网分享进程未退出，链接可能仍可访问。PortDeck 未退出，也不会强制终止；请重试关闭分享。"
            isPreparingToQuit = false
            return false
        }
        if stoppingServices {
            await stopAllServices()
            if hasManagedRunningServices {
                lastError = "仍有服务未停止。PortDeck 未退出，也不会强制终止；请检查服务状态或选择保留服务。"
                isPreparingToQuit = false
                return false
            }
        }
        return true
    }

    func endpoints(for serviceID: UUID) -> [ListeningEndpoint] {
        endpoints.filter { $0.managedServiceID == serviceID }
    }

    func service(withID id: UUID) -> ManagedService? {
        services.first { $0.id == id }
    }

    func endpoint(withID id: String) -> ListeningEndpoint? {
        endpoints.first { $0.id == id }
    }

    private func reconcileExternallyRunningServices(
        with scanned: inout [ListeningEndpoint],
        ownership: [Int32: UUID]
    ) {
        var recordsChanged = false
        var claimed: Set<Int32> = []
        for service in services {
            // A listener on the configured port never overrides our active launch.
            if activeLaunchIDs[service.id] != nil || runtimeStates[service.id] == .stopping { continue }

            if let record = processRecords[service.id], recoveredServiceIDs.contains(service.id) {
                if let snapshot = verifiedExternalSnapshot(service: service, processID: record.processID),
                   snapshot.identity == record.identity {
                    let state: ServiceRuntimeState = snapshot.isPaused ? .pausedExternally(pid: record.processID) : .runningExternally(pid: record.processID)
                    if runtimeStates[service.id] != state { runtimeStates[service.id] = state }
                    claimed.insert(record.processID)
                    for index in scanned.indices where scanned[index].processID == record.processID {
                        scanned[index].managedServiceID = service.id
                    }
                    continue
                }
                processRecords.removeValue(forKey: service.id)
                recoveredServiceIDs.remove(service.id)
                externalIdentities.removeValue(forKey: service.id)
                recordsChanged = true
            }

            defer {
                if adoptedServiceIDs.contains(service.id), externalIdentities[service.id] == nil {
                    adoptedServiceIDs.remove(service.id)
                    processRecords.removeValue(forKey: service.id)
                    recordsChanged = true
                }
            }
            guard let port = service.expectedPort else {
                externalIdentities.removeValue(forKey: service.id)
                if runtimeStates[service.id]?.externalProcessID != nil { runtimeStates[service.id] = .stopped }
                continue
            }
            let candidates = scanned.filter { $0.port == port }
            let pids = Set(candidates.map(\.processID))
            guard let pid = pids.min() else {
                externalIdentities.removeValue(forKey: service.id)
                if runtimeStates[service.id]?.externalProcessID != nil { runtimeStates[service.id] = .stopped }
                if case .portOccupied = runtimeStates[service.id] { runtimeStates[service.id] = .stopped }
                continue
            }
            guard pids.count == 1, ownership[pid] == nil, !claimed.contains(pid),
                  let snapshot = verifiedExternalSnapshot(service: service, processID: pid) else {
                externalIdentities.removeValue(forKey: service.id)
                let conflict = ServiceRuntimeState.portOccupied(port: port, pid: pid)
                if runtimeStates[service.id] != conflict { runtimeStates[service.id] = conflict }
                continue
            }
            externalIdentities[service.id] = snapshot.identity
            claimed.insert(pid)
            runtimeStates[service.id] = snapshot.isPaused ? .pausedExternally(pid: pid) : .runningExternally(pid: pid)
            for index in scanned.indices where scanned[index].processID == pid {
                scanned[index].managedServiceID = service.id
            }
        }
        if recordsChanged { persistProcessRecords() }
    }

    func dockerContainer(withID id: String) -> DockerContainer? {
        dockerContainers.first { $0.id == id }
    }

    func savedLogContent(for run: ServiceLogRun) async -> String {
        let repository = logRepository
        return await Task.detached(priority: .userInitiated) {
            do {
                return try repository.content(serviceID: run.serviceID, runID: run.id)
            } catch {
                return "[PortDeck] 无法读取这次运行的日志：\(error.localizedDescription)"
            }
        }.value
    }

    func clearLogHistory(for serviceID: UUID) {
        let keepID = runtimeStates[serviceID]?.isActive == true ? currentLogRunIDs[serviceID] : nil
        do {
            logRuns[serviceID] = try logRepository.clearRuns(serviceID: serviceID, keeping: keepID)
            if keepID == nil {
                logs.removeValue(forKey: serviceID)
                currentLogRunIDs.removeValue(forKey: serviceID)
            }
        } catch {
            lastError = "无法清理历史日志：\(error.localizedDescription)"
        }
    }

    func openLogFolder(for serviceID: UUID) {
        do {
            let directory = try logRepository.directoryURL(serviceID: serviceID)
            guard NSWorkspace.shared.open(directory) else {
                lastError = "Finder 无法打开日志目录。"
                return
            }
        } catch {
            lastError = "无法打开日志目录：\(error.localizedDescription)"
        }
    }

    private func localURL(for service: ManagedService) async -> URL? {
        guard canOpenService(service) else { return nil }
        let candidates = endpoints(for: service.id)
        let ordered = candidates.filter { $0.port == service.expectedPort }
            + candidates.filter { $0.port != service.expectedPort }
        var seen = Set<String>()
        for endpoint in ordered {
            guard let address = endpoint.localSocketAddress, seen.insert(address).inserted else { continue }
            guard !Task.isCancelled, canOpenService(service), endpoints.contains(endpoint) else { return nil }
            if let url = await httpProbe.probe(endpoint: endpoint, preferredScheme: service.preferredScheme) {
                guard !Task.isCancelled, canOpenService(service), endpoints.contains(endpoint),
                      self.service(withID: service.id) == service else { return nil }
                return url
            }
        }
        return nil
    }

    private func appendLog(_ text: String, for serviceID: UUID, runID: UUID, launchID: UUID) {
        if activeLaunchIDs[serviceID] == launchID {
            logs[serviceID, default: ""].appendLiveOutput(text)
        }
        do {
            try logRepository.append(text, serviceID: serviceID, runID: runID)
        } catch {
            lastError = "无法保存日志：\(error.localizedDescription)"
        }
    }

    private func finishLogRun(
        serviceID: UUID,
        runID: UUID,
        outcome: LogRunOutcome,
        exitCode: Int32?
    ) {
        do {
            guard let finished = try logRepository.finishRun(
                serviceID: serviceID,
                runID: runID,
                outcome: outcome,
                exitCode: exitCode,
                endedAt: Date()
            ), let index = logRuns[serviceID]?.firstIndex(where: { $0.id == runID }) else { return }
            logRuns[serviceID]?[index] = finished
        } catch {
            lastError = "无法更新日志记录：\(error.localizedDescription)"
        }
    }

    func serviceLogNotice(for serviceID: UUID) -> String? {
        if recoveredServiceIDs.contains(serviceID), runtimeStates[serviceID]?.isActive == true {
            return "已恢复运行状态与进程控制。上次会话的日志已保留；无法重新接入该进程的新输出。"
        }
        if runtimeStates[serviceID]?.externalProcessID != nil {
            return "这是经核验的外部进程。PortDeck 未接入其标准输出与错误输出。"
        }
        return nil
    }

    private func restoreRunningProcesses() {
        guard let processRecordRepository else { return }
        do {
            for record in try processRecordRepository.loadProcessRecords() {
                guard let service = service(withID: record.serviceID),
                      record.matches(configuration: ServiceLaunchOptions(port: service.expectedPort, portMode: service.effectivePortLaunchMode).applying(to: service)),
                      let snapshot = try? externalProcessController.snapshot(processID: record.processID),
                      snapshot.identity == record.identity else { continue }
                processRecords[service.id] = record
                externalIdentities[service.id] = record.identity
                recoveredServiceIDs.insert(service.id)
                runtimeStates[service.id] = snapshot.isPaused ? .pausedExternally(pid: record.processID) : .runningExternally(pid: record.processID)
            }
            persistProcessRecords()
        } catch {
            lastError = "无法读取上次运行的进程身份，未自动恢复控制：\(error.localizedDescription)"
        }
    }

    private func persistProcessRecords() {
        do {
            try processRecordRepository?.saveProcessRecords(processRecords.values.sorted { $0.serviceID.uuidString < $1.serviceID.uuidString })
        } catch {
            lastError = "无法保存运行进程身份，退出后可能不能恢复控制：\(error.localizedDescription)"
        }
    }

    private func saveServices(_ updated: [ManagedService]) throws {
        guard !configurationUnavailable else { throw ConfigurationError.unavailable }
        try repository.save(updated)
        services = updated
    }
}

private enum ConfigurationError: LocalizedError {
    case unavailable, duplicateID, missingService

    var errorDescription: String? {
        switch self {
        case .unavailable: "服务配置读取失败。请检查 services.json 并重新打开应用，原文件已保留。"
        case .duplicateID: "服务标识重复，请检查 services.json。"
        case .missingService: "该服务已删除。"
        }
    }
}

private enum ManagedProcessEvent: Sendable {
    case output(String)
    case terminated(Int32)
}

private enum ServiceStartError: LocalizedError {
    case configurationChanged
    case portOccupied(Int, Int32)
    case portScanFailed(String)

    var errorDescription: String? {
        switch self {
        case .configurationChanged:
            "启动配置已变化，请按最新配置重新启动。"
        case .portOccupied(let port, let pid):
            "端口 \(port) 被进程 PID \(pid) 占用。请修改端口，或核对占用进程后手动停止；未执行启动或终止操作。"
        case .portScanFailed(let message):
            "无法核查端口占用，服务未启动：\(message)。请检查本机端口扫描工具与读取权限后重试。"
        }
    }
}
