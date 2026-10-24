import Darwin
import Foundation

final class DefaultProcessSupervisor: ProcessSupervising, @unchecked Sendable {
    private final class Entry: @unchecked Sendable {
        let relay: Process
        let directory: URL
        var processID: Int32 = 0
        var identity: ProcessLogCapture.Identity?
        var monitorTask: Task<Void, Never>?

        init(relay: Process, directory: URL) {
            self.relay = relay
            self.directory = directory
        }
    }

    private let lock = NSLock()
    private var entries: [UUID: Entry] = [:]
    private let captureExecutableURL: URL
    private let temporaryDirectory: URL
    private let maximumCaptureBytes: Int
    private let requiresEntrypointCheck: Bool

    init(
        captureExecutableURL: URL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]),
        temporaryDirectory: URL = FileManager.default.temporaryDirectory,
        maximumCaptureBytes: Int = ProcessLogCapture.maximumBytes
    ) {
        self.captureExecutableURL = captureExecutableURL
        self.temporaryDirectory = temporaryDirectory
        self.maximumCaptureBytes = maximumCaptureBytes
        let appExecutable = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        requiresEntrypointCheck = captureExecutableURL.resolvingSymlinksInPath() == appExecutable.resolvingSymlinksInPath()
    }

    func start(
        service: ManagedService,
        onOutput: @escaping @Sendable (String) -> Void,
        onTermination: @escaping @Sendable (Int32) -> Void
    ) throws -> Int32 {
        guard !requiresEntrypointCheck || ProcessLogCapture.hasCheckedEntrypoint else {
            throw ProcessSupervisorError.launchFailed("当前构建缺少日志中继入口，请使用完整构建后重试")
        }
        let launch = try ServiceLaunchResolution.resolve(service)
        guard let parent = ProcessLogCapture.Identity.read(getpid()) else {
            throw ProcessSupervisorError.launchFailed("无法校验 PortDeck 进程身份")
        }
        let directory = temporaryDirectory.appendingPathComponent("PortDeck-Capture-\(UUID().uuidString)", isDirectory: true)
        let relay = Process()
        let entry = Entry(relay: relay, directory: directory)
        guard reserve(entry, for: service.id) else { throw ProcessSupervisorError.alreadyRunning }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let configuration = ProcessLogCapture.Configuration(
                executable: launch.executable.path,
                arguments: service.arguments,
                workingDirectory: launch.workingDirectory.path,
                parent: parent,
                maximumBytes: maximumCaptureBytes
            )
            try ProcessLogCapture.write(configuration, named: "configuration.json", in: directory)
            relay.executableURL = captureExecutableURL
            relay.arguments = [ProcessLogCapture.argument, directory.path]
            relay.environment = launch.environment
            relay.standardInput = FileHandle.nullDevice
            relay.standardOutput = FileHandle.nullDevice
            relay.standardError = FileHandle.nullDevice
            try relay.run()
            _ = try waitForRelay(entry, file: "ready.json", type: Bool.self)
            let readHandle = try FileHandle(forReadingFrom: directory.appendingPathComponent("output"))
            try ProcessLogCapture.write(true, named: "go.json", in: directory)
            let started = try waitForRelay(entry, file: "started.json", type: ProcessLogCapture.Started.self)
            guard let pid = started.processID else {
                throw ProcessSupervisorError.launchFailed(started.error ?? "日志中继无法启动服务")
            }
            entry.processID = pid
            entry.identity = started.identity
            entry.monitorTask = Task.detached { [self, entry] in
                var decoder = ProcessOutputDecoder()
                func drain(final: Bool = false) {
                    while let data = try? readHandle.read(upToCount: 65_536), !data.isEmpty {
                        let text = decoder.decode(data)
                        if !text.isEmpty { onOutput(text) }
                    }
                    if final {
                        let text = decoder.decode(Data(), final: true)
                        if !text.isEmpty { onOutput(text) }
                    }
                }
                var status: Int32?
                while status == nil {
                    drain()
                    status = ProcessLogCapture.read(Int32.self, named: "done.json", in: directory)
                    if status == nil && !relay.isRunning {
                        // A relay failure is visible; do not claim captured output
                        // from the detached service can be reattached afterward.
                        onOutput("\n[PortDeck: 日志中继意外退出，后续输出不可用。]\n")
                        status = -1
                    }
                    if status == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
                }
                // done.json is written only after the relay flushes its final bytes.
                drain(final: true)
                if ProcessLogCapture.read(Bool.self, named: "capture-error.json", in: directory) == true {
                    onOutput("\n[PortDeck: 临时日志写入失败，部分输出未采集；请检查可用磁盘空间。]\n")
                }
                try? readHandle.close()
                try? FileManager.default.removeItem(at: directory)
                remove(entry, for: service.id)
                onTermination(status ?? -1)
            }
            return pid
        } catch {
            // No service is launched until the handshake is acknowledged. A
            // normal launch error is returned through started.json by the relay.
            let started = ProcessLogCapture.read(ProcessLogCapture.Started.self, named: "started.json", in: directory)
            if let identity = started?.identity, identity.isCurrent {
                let controller = DefaultExternalProcessController()
                let identities = descendantIdentities(of: identity)
                for child in identities.reversed() { try? controller.send(.stop, to: child) }
                try? controller.send(.stop, to: ExternalProcessIdentity(
                    processID: identity.processID, startSeconds: identity.seconds, startMicroseconds: identity.microseconds
                ))
                // Keep the relay alive to drain the child while it shuts down.
            } else if relay.isRunning { relay.terminate() }
            remove(entry, for: service.id)
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    func stop(serviceID: UUID) async {
        guard let entry = entry(for: serviceID) else { return }
        if let identity = entry.identity, identity.isCurrent {
            let controller = DefaultExternalProcessController()
            let childIdentities = descendantIdentities(of: identity)
            for child in childIdentities.reversed() { try? controller.send(.stop, to: child) }
            try? controller.send(.stop, to: ExternalProcessIdentity(
                processID: identity.processID, startSeconds: identity.seconds, startMicroseconds: identity.microseconds
            ))
        }
        // stop must not finish before this run's final output and termination
        // callback, otherwise restart can attach those bytes to the next run.
        for _ in 0..<20 {
            if !isRunning(entry) {
                await entry.monitorTask?.value
                return
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    func processIDs(for serviceID: UUID) -> Set<Int32> {
        guard let entry = entry(for: serviceID), let root = entry.identity, root.isCurrent else { return [] }
        let children = descendantIdentities(of: root).map(\.processID)
        guard root.isCurrent else { return [] }
        return Set([entry.processID] + children)
    }

    private func isRunning(_ entry: Entry) -> Bool { entry.identity?.isCurrent == true }

    private func descendantIdentities(of root: ProcessLogCapture.Identity) -> [ExternalProcessIdentity] {
        descendants(of: root.processID).compactMap { pid in
            guard let identity = ProcessLogCapture.Identity.read(pid), Self.isDescendant(identity, of: root) else { return nil }
            return ExternalProcessIdentity(processID: pid, startSeconds: identity.seconds, startMicroseconds: identity.microseconds)
        }
    }

    /// A PID returned by pgrep may have exited and been reused before inspection.
    /// Recheck both identity and ancestry before accepting it as our child.
    static func isDescendant(_ candidate: ProcessLogCapture.Identity, of root: ProcessLogCapture.Identity) -> Bool {
        guard candidate != root, candidate.isCurrent, root.isCurrent else { return false }
        var pid = candidate.processID
        var visited: Set<Int32> = []
        while pid > 1, visited.insert(pid).inserted {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return false }
            pid = Int32(info.pbi_ppid)
            if pid == root.processID { return candidate.isCurrent && root.isCurrent }
        }
        return false
    }

    private func waitForRelay<T: Decodable>(_ entry: Entry, file: String, type: T.Type) throws -> T {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let value = ProcessLogCapture.read(type, named: file, in: entry.directory) { return value }
            guard entry.relay.isRunning else {
                throw ProcessSupervisorError.launchFailed("日志中继未能启动，请重新构建 PortDeck 后重试")
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        throw ProcessSupervisorError.launchFailed("等待日志中继超时，请重新构建 PortDeck 后重试")
    }

    private func descendants(of parentPID: Int32) -> [Int32] {
        var result: [Int32] = []
        var queue = [parentPID]
        var visited: Set<Int32> = [parentPID]
        while !queue.isEmpty {
            let children = directChildren(of: queue.removeFirst()).filter { visited.insert($0).inserted }
            result.append(contentsOf: children)
            queue.append(contentsOf: children)
        }
        return result
    }

    private func directChildren(of parentPID: Int32) -> [Int32] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-P", String(parentPID)]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).compactMap { Int32($0) }
        } catch { return [] }
    }

    private func entry(for id: UUID) -> Entry? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]
    }

    private func reserve(_ entry: Entry, for id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard entries[id] == nil else { return false }
        entries[id] = entry
        return true
    }

    private func remove(_ entry: Entry, for id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if entries[id] === entry { entries.removeValue(forKey: id) }
    }
}

enum ProcessSupervisorError: LocalizedError {
    case alreadyRunning
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .alreadyRunning: "服务已经在运行"
        case .launchFailed(let message): "无法启动服务：\(message)"
        }
    }
}
