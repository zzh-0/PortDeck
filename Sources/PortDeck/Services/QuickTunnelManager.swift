import Darwin
import Foundation

/// Optional lifecycle capability; existing TunnelManaging test doubles remain source compatible.
protocol TunnelLifecycleManaging: TunnelManaging {
    /// Includes starting, active and failed sessions. Stop removes only sessions whose process exited.
    func tunnelSessionSnapshots() -> [UUID: TunnelSession]
    /// Includes processes still waiting for their public URL.
    func activeTunnelServiceIDs() -> Set<UUID>
    /// Call after the app's exit confirmation, before terminating the application.
    func stopAllTunnels()
}

final class QuickTunnelManager: TunnelLifecycleManaging, @unchecked Sendable {
    // Mutable entry state is accessed only on queue, including cancellation and process callbacks.
    private final class Entry: @unchecked Sendable {
        let process: Process
        let outputSource: DispatchSourceRead
        let readDescriptor: Int32
        var output = Data()
        var session: TunnelSession
        var cancelled = false
        var stopRequested = false
        var stopFailure: String?
        var outputClosed = false

        init(process: Process, outputSource: DispatchSourceRead, readDescriptor: Int32, serviceID: UUID) {
            self.process = process
            self.outputSource = outputSource
            self.readDescriptor = readDescriptor
            session = TunnelSession(
                serviceID: serviceID, publicURL: nil, processID: nil,
                status: .starting, errorMessage: nil
            )
        }

        deinit {
            process.terminationHandler = nil
            outputSource.cancel()
        }
    }

    // All process launches, state changes, output reads and cleanup share this queue.
    // A callback for an old Entry can never remove a replacement for the same service.
    private let queue = DispatchQueue(label: "PortDeck.QuickTunnelManager")
    private let queueKey = DispatchSpecificKey<UInt8>()
    private var entries: [UUID: Entry] = [:]
    private var sessions: [UUID: TunnelSession] = [:]
    private let executableOverride: String?
    private let timeoutIterations: Int
    private let pollNanoseconds: UInt64
    private let argumentsProvider: @Sendable (URL) -> [String]
    private static let outputLimit = 20_000

    init(
        executablePath: String? = nil,
        timeoutIterations: Int = 300,
        pollNanoseconds: UInt64 = 100_000_000,
        argumentsProvider: @escaping @Sendable (URL) -> [String] = {
            ["tunnel", "--no-autoupdate", "--url", $0.absoluteString]
        }
    ) {
        executableOverride = executablePath
        self.timeoutIterations = max(0, timeoutIterations)
        self.pollNanoseconds = pollNanoseconds
        self.argumentsProvider = argumentsProvider
        queue.setSpecific(key: queueKey, value: 1)
    }

    deinit {
        if DispatchQueue.getSpecific(key: queueKey) != nil {
            for entry in Array(entries.values) { stopEntry(entry) }
        } else {
            queue.sync {
                for entry in Array(entries.values) { stopEntry(entry) }
            }
        }
    }

    func cloudflaredPath() -> String? {
        if let executableOverride { return executableOverride }
        let candidates = [
            "/opt/homebrew/bin/cloudflared",
            "/usr/local/bin/cloudflared"
        ] + (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map { "\($0)/cloudflared" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    func start(serviceID: UUID, localURL: URL) async throws -> TunnelSession {
        try Task.checkCancellation()
        guard let executable = cloudflaredPath() else { throw QuickTunnelError.notInstalled }
        let entry = try queue.sync { try launch(serviceID: serviceID, executable: executable, localURL: localURL) }

        return try await withTaskCancellationHandler {
            do {
                for _ in 0..<timeoutIterations {
                    try Task.checkCancellation()
                    let session = queue.sync { () -> TunnelSession in
                        refresh(entry)
                        return entry.session
                    }
                    if queue.sync(execute: { entry.cancelled }) { throw CancellationError() }
                    if session.status == .failed {
                        throw QuickTunnelError.terminated(session.errorMessage ?? "cloudflared 已退出")
                    }
                    if session.status == .active { return session }
                    try await Task.sleep(nanoseconds: pollNanoseconds)
                }
                try Task.checkCancellation()
                let finalSession = queue.sync { () -> TunnelSession in
                    refresh(entry)
                    return entry.session
                }
                if queue.sync(execute: { entry.cancelled }) { throw CancellationError() }
                if finalSession.status == .failed {
                    throw QuickTunnelError.terminated(finalSession.errorMessage ?? "cloudflared 已退出")
                }
                if finalSession.status == .active { return finalSession }
                queue.sync {
                    if entries[serviceID] === entry {
                        stopEntry(entry, failure: QuickTunnelError.timedOut.localizedDescription)
                    }
                }
                throw QuickTunnelError.timedOut
            } catch {
                // Identity checking is essential: a cancelled starter must not stop a newer tunnel.
                queue.sync {
                    if entries[serviceID] === entry { stopEntry(entry) }
                }
                throw error
            }
        } onCancel: {
            self.queue.sync {
                if self.entries[serviceID] === entry { self.stopEntry(entry) }
            }
        }
    }

    func stop(serviceID: UUID) {
        queue.sync {
            if let entry = entries[serviceID] { stopEntry(entry) }
            if entries[serviceID] == nil { sessions.removeValue(forKey: serviceID) }
        }
    }

    func tunnelSessionSnapshots() -> [UUID: TunnelSession] {
        queue.sync {
            for entry in Array(entries.values) { refresh(entry) }
            return sessions
        }
    }

    func activeTunnelServiceIDs() -> Set<UUID> {
        queue.sync {
            for entry in Array(entries.values) { refresh(entry) }
            return Set(entries.keys)
        }
    }

    func stopAllTunnels() {
        queue.sync {
            for entry in Array(entries.values) { stopEntry(entry) }
            sessions = sessions.filter { entries[$0.key] != nil }
        }
    }

    static func extractPublicURL(from text: String) -> URL? {
        let pattern = #"https://[a-z0-9-]+\.trycloudflare\.com"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        return URL(string: String(text[range]))
    }

    private func launch(serviceID: UUID, executable: String, localURL: URL) throws -> Entry {
        if let current = entries[serviceID] { refresh(current) }
        guard entries[serviceID] == nil else { throw QuickTunnelError.alreadyRunning }

        // A nonblocking pipe replaces the unbounded temporary log entirely.
        var descriptors: [Int32] = [0, 0]
        guard Darwin.pipe(&descriptors) == 0 else {
            throw QuickTunnelError.launchFailed(String(cString: strerror(errno)))
        }
        let readDescriptor = descriptors[0]
        let writer = FileHandle(fileDescriptor: descriptors[1], closeOnDealloc: true)
        defer { try? writer.close() }
        guard fcntl(readDescriptor, F_SETFL, O_NONBLOCK) != -1 else {
            Darwin.close(readDescriptor)
            throw QuickTunnelError.launchFailed(String(cString: strerror(errno)))
        }
        // Do not leak our read end into this or another concurrently launched child.
        _ = fcntl(readDescriptor, F_SETFD, FD_CLOEXEC)
        _ = fcntl(descriptors[1], F_SETFD, FD_CLOEXEC)
        let source = DispatchSource.makeReadSource(fileDescriptor: readDescriptor, queue: queue)
        let process = Process()
        let entry = Entry(process: process, outputSource: source, readDescriptor: readDescriptor, serviceID: serviceID)
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = argumentsProvider(localURL)
        process.standardOutput = writer
        process.standardError = writer
        process.standardInput = FileHandle.nullDevice
        source.setEventHandler { [weak self, weak entry] in
            guard let self, let entry, self.entries[serviceID] === entry else { return }
            self.refresh(entry)
        }
        source.setCancelHandler { Darwin.close(readDescriptor) }
        process.terminationHandler = { [weak self, weak entry] _ in
            guard let self, let entry else { return }
            self.queue.async { [weak self] in
                guard let self, self.entries[serviceID] === entry else { return }
                self.refresh(entry)
            }
        }
        entries[serviceID] = entry
        sessions[serviceID] = entry.session
        source.resume()
        do {
            try process.run()
            entry.session.processID = process.processIdentifier
            sessions[serviceID] = entry.session
        } catch {
            entry.session.status = .failed
            entry.session.errorMessage = QuickTunnelError.launchFailed(error.localizedDescription).localizedDescription
            sessions[serviceID] = entry.session
            release(entry)
            throw QuickTunnelError.launchFailed(error.localizedDescription)
        }
        return entry
    }

    private func refresh(_ entry: Entry) {
        guard entries[entry.session.serviceID] === entry else { return }
        drainOutput(entry)
        if !entry.process.isRunning {
            if entry.stopRequested {
                finishStoppedEntry(entry)
                return
            }
            let output = String(decoding: entry.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            let reason = "cloudflared 已退出（状态码 \(entry.process.terminationStatus)）"
            entry.session.status = .failed
            entry.session.publicURL = nil
            entry.session.processID = nil
            entry.session.errorMessage = output.isEmpty ? reason : "\(reason)：\(output)"
            sessions[entry.session.serviceID] = entry.session
            release(entry)
        } else {
            sessions[entry.session.serviceID] = entry.session
        }
    }

    private func drainOutput(_ entry: Entry) {
        guard !entry.outputClosed else { return }
        var buffer = [UInt8](repeating: 0, count: 4_096)
        // Bound work per event as well as retained output so a noisy child cannot starve stop().
        for _ in 0..<64 {
            let count = Darwin.read(entry.readDescriptor, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            if count == 0 {
                entry.outputClosed = true
                entry.outputSource.cancel()
            }
            guard count > 0 else { break }
            entry.output.append(contentsOf: buffer.prefix(count))
            if entry.output.count > Self.outputLimit {
                entry.output = Data(entry.output.suffix(Self.outputLimit))
            }
            if entry.session.publicURL == nil,
               let url = Self.extractPublicURL(from: String(decoding: entry.output, as: UTF8.self)) {
                entry.session.publicURL = url
                if !entry.stopRequested { entry.session.status = .active }
            }
        }
    }

    private func stopEntry(_ entry: Entry, failure: String? = nil) {
        guard entries[entry.session.serviceID] === entry else { return }
        if entry.stopRequested {
            refresh(entry)
            return
        }
        entry.stopRequested = true
        entry.stopFailure = failure
        entry.cancelled = failure == nil
        if entry.process.isRunning {
            entry.process.terminate()
            // Shutdown is bounded, but an uncooperative process remains tracked; never force-kill it.
            let deadline = ProcessInfo.processInfo.systemUptime + 0.3
            while entry.process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                usleep(10_000)
            }
        }
        drainOutput(entry)
        if entry.process.isRunning {
            entry.session.status = .failed
            let reason = failure.map { "\($0)\n" } ?? ""
            entry.session.errorMessage = reason + "已请求停止，但 cloudflared 尚未退出（PID \(entry.process.processIdentifier)）。公网链接可能仍可访问，请等待退出后再重试。"
            sessions[entry.session.serviceID] = entry.session
            return
        }
        finishStoppedEntry(entry)
    }

    private func finishStoppedEntry(_ entry: Entry) {
        if let failure = entry.stopFailure {
            entry.session.status = .failed
            entry.session.publicURL = nil
            entry.session.processID = nil
            entry.session.errorMessage = failure
            sessions[entry.session.serviceID] = entry.session
        } else {
            sessions.removeValue(forKey: entry.session.serviceID)
        }
        release(entry)
    }

    private func release(_ entry: Entry) {
        guard entries[entry.session.serviceID] === entry else { return }
        entries.removeValue(forKey: entry.session.serviceID)
        entry.process.terminationHandler = nil
        entry.outputSource.cancel()
    }
}

enum QuickTunnelError: LocalizedError {
    case notInstalled
    case alreadyRunning
    case launchFailed(String)
    case terminated(String)
    case timedOut

    var errorDescription: String? {
        switch self {
        case .notInstalled:
            "未找到 cloudflared。请先运行 brew install cloudflared。"
        case .alreadyRunning:
            "该服务的 Quick Tunnel 正在创建或运行，请先停止。"
        case .launchFailed(let message):
            "无法启动 cloudflared：\(message)"
        case .terminated(let output):
            "Quick Tunnel 已失效：\(output.trimmingCharacters(in: .whitespacesAndNewlines))"
        case .timedOut:
            "30 秒内没有获得公网地址。请检查网络和 ~/.cloudflared/config.yaml。"
        }
    }
}
