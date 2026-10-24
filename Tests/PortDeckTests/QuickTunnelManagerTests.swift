import Darwin
import Foundation
import Testing
@testable import PortDeck

@Suite(.serialized) struct QuickTunnelManagerTests {
    private let localURL = URL(string: "http://127.0.0.1:3000")!

    private func manager(script: String, iterations: Int = 100) -> QuickTunnelManager {
        QuickTunnelManager(
            executablePath: "/bin/sh", timeoutIterations: iterations,
            pollNanoseconds: 10_000_000,
            argumentsProvider: { _ in ["-c", script] }
        )
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        while !condition() && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(condition())
    }

    private func isGone(_ pid: Int32) -> Bool {
        Darwin.kill(pid, 0) == -1 && errno == ESRCH
    }

    @Test func extractPublicURL_cloudflaredOutput_returnsURL() {
        let output = "INF Your quick Tunnel has been created! Visit it at https://quiet-river-42.trycloudflare.com"
        #expect(QuickTunnelManager.extractPublicURL(from: output)?.absoluteString == "https://quiet-river-42.trycloudflare.com")
    }

    @Test func extractPublicURL_unrelatedOutput_returnsNil() {
        #expect(QuickTunnelManager.extractPublicURL(from: "connection started") == nil)
    }

    @Test func start_fakeCloudflared_returnsSessionAndStopsWithoutLogFiles() async throws {
        let manager = manager(script: "echo 'https://local-test.trycloudflare.com' >&2; exec /bin/sleep 10")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let session = try await manager.start(serviceID: id, localURL: localURL)
        let pid = try #require(session.processID)
        #expect(session.publicURL?.absoluteString == "https://local-test.trycloudflare.com")
        #expect(session.status == .active)
        #expect(manager.activeTunnelServiceIDs() == [id])
        #expect(manager.tunnelSessionSnapshots()[id] == session)
        manager.stop(serviceID: id)
        manager.stop(serviceID: id)
        #expect(isGone(pid))
        #expect(manager.tunnelSessionSnapshots().isEmpty)
        let oldLog = FileManager.default.temporaryDirectory
            .appendingPathComponent("PortDeck/tunnel-\(id.uuidString).log")
        #expect(!FileManager.default.fileExists(atPath: oldLog.path))
    }

    @Test func activeProcess_exitsWithZero_invalidatesPublicURL() async throws {
        let manager = manager(script: "echo https://exiting.trycloudflare.com; /bin/sleep 0.2; exit 0")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let session = try await manager.start(serviceID: id, localURL: localURL)
        #expect(session.status == .active)
        try await waitUntil { manager.tunnelSessionSnapshots()[id]?.status == .failed }
        let failed = try #require(manager.tunnelSessionSnapshots()[id])
        #expect(failed.publicURL == nil)
        #expect(failed.processID == nil)
        #expect(failed.errorMessage?.contains("状态码 0") == true)
        #expect(manager.activeTunnelServiceIDs().isEmpty)
    }

    @Test func activeProcess_crashes_keepsBoundedDiagnostics() async throws {
        let script = """
        echo https://crashing.trycloudflare.com
        /bin/sleep 0.2
        i=0
        while [ "$i" -lt 5000 ]; do
            echo 'diagnostic-output-abcdefghijklmnopqrstuvwxyz-0123456789' >&2
            i=$((i + 1))
        done
        echo 'final-failure' >&2
        exit 7
        """
        let manager = manager(script: script)
        defer { manager.stopAllTunnels() }
        let id = UUID()
        _ = try await manager.start(serviceID: id, localURL: localURL)
        try await waitUntil { manager.tunnelSessionSnapshots()[id]?.status == .failed }
        let failed = try #require(manager.tunnelSessionSnapshots()[id])
        #expect(failed.errorMessage?.contains("final-failure") == true)
        #expect(failed.errorMessage?.contains("状态码 7") == true)
        #expect((failed.errorMessage?.utf8.count ?? 0) < 20_200)
        #expect(manager.activeTunnelServiceIDs().isEmpty)
    }

    @Test func start_silentCloudflared_timesOutAndReapsProcess() async throws {
        let manager = manager(script: "exec /bin/sleep 10", iterations: 5)
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let task = Task { try await manager.start(serviceID: id, localURL: localURL) }
        try await waitUntil { manager.tunnelSessionSnapshots()[id]?.processID != nil }
        let pid = try #require(manager.tunnelSessionSnapshots()[id]?.processID)
        do {
            _ = try await task.value
            Issue.record("预期 Quick Tunnel 超时")
        } catch let error as QuickTunnelError {
            guard case .timedOut = error else { Issue.record("收到错误类型：\(error)"); return }
        }
        #expect(isGone(pid))
        #expect(manager.activeTunnelServiceIDs().isEmpty)
        #expect(manager.tunnelSessionSnapshots()[id]?.status == .failed)
        #expect(manager.tunnelSessionSnapshots()[id]?.publicURL == nil)
    }

    @Test func start_failedCloudflared_surfacesOutputAndReleasesResources() async throws {
        let manager = manager(script: "echo 'bad config' >&2; exit 2")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        do {
            _ = try await manager.start(serviceID: id, localURL: localURL)
            Issue.record("预期 cloudflared 非零退出")
        } catch {
            #expect(error.localizedDescription.contains("bad config"))
        }
        #expect(manager.activeTunnelServiceIDs().isEmpty)
        #expect(manager.tunnelSessionSnapshots()[id]?.status == .failed)
    }

    @Test func start_cancelled_cleansStartingProcess() async throws {
        let manager = manager(script: "exec /bin/sleep 10")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let task = Task { try await manager.start(serviceID: id, localURL: localURL) }
        try await waitUntil { manager.tunnelSessionSnapshots()[id]?.processID != nil }
        let pid = try #require(manager.tunnelSessionSnapshots()[id]?.processID)
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("预期取消创建")
        } catch is CancellationError { }
        #expect(isGone(pid))
        #expect(manager.activeTunnelServiceIDs().isEmpty)
        #expect(manager.tunnelSessionSnapshots().isEmpty)
    }

    @Test func start_stopThenRestart_oldStarterCannotRemoveReplacement() async throws {
        let manager = QuickTunnelManager(
            executablePath: "/bin/sh", timeoutIterations: 100, pollNanoseconds: 10_000_000,
            argumentsProvider: { url in
                ["-c", url.port == 3000 ? "exec /bin/sleep 10" :
                    "echo https://replacement.trycloudflare.com; exec /bin/sleep 10"]
            }
        )
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let old = Task { try await manager.start(serviceID: id, localURL: localURL) }
        try await waitUntil { manager.activeTunnelServiceIDs().contains(id) }
        manager.stop(serviceID: id)
        let replacement = try await manager.start(serviceID: id, localURL: URL(string: "http://127.0.0.1:3001")!)
        do {
            _ = try await old.value
            Issue.record("停止后旧创建任务应取消")
        } catch is CancellationError { }
        #expect(manager.tunnelSessionSnapshots()[id] == replacement)
        #expect(manager.activeTunnelServiceIDs() == [id])
    }

    @Test func start_duplicate_rejectsWithoutReplacingActiveProcess() async throws {
        let manager = manager(script: "echo https://single.trycloudflare.com; exec /bin/sleep 10")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let original = try await manager.start(serviceID: id, localURL: localURL)
        do {
            _ = try await manager.start(serviceID: id, localURL: localURL)
            Issue.record("预期拒绝重复启动")
        } catch let error as QuickTunnelError {
            guard case .alreadyRunning = error else { Issue.record("收到错误类型：\(error)"); return }
        }
        #expect(manager.tunnelSessionSnapshots()[id] == original)
    }

    @Test func stop_ignoresTERM_keepsOwnedProcessTrackedUntilExit() async throws {
        let manager = manager(script: "trap '' TERM; echo https://stubborn.trycloudflare.com; while :; do :; done")
        let id = UUID()
        let session = try await manager.start(serviceID: id, localURL: localURL)
        let pid = try #require(session.processID)
        // Only this test's child may be force-killed, to guarantee cleanup even on assertion failure.
        defer { Darwin.kill(pid, SIGKILL); manager.stopAllTunnels() }
        let started = ProcessInfo.processInfo.systemUptime
        manager.stop(serviceID: id)
        #expect(ProcessInfo.processInfo.systemUptime - started < 2)
        #expect(!isGone(pid))
        #expect(manager.activeTunnelServiceIDs() == [id])
        let stopping = try #require(manager.tunnelSessionSnapshots()[id])
        #expect(stopping.processID == pid)
        #expect(stopping.publicURL == session.publicURL)
        #expect(stopping.status == .failed)
        #expect(stopping.errorMessage?.contains("公网链接可能仍可访问") == true)
        manager.stopAllTunnels()
        #expect(manager.activeTunnelServiceIDs() == [id])
        #expect(manager.tunnelSessionSnapshots()[id]?.processID == pid)
        do {
            _ = try await manager.start(serviceID: id, localURL: localURL)
            Issue.record("尚未退出的进程不能被新会话覆盖")
        } catch let error as QuickTunnelError {
            guard case .alreadyRunning = error else { Issue.record("收到错误类型：\(error)"); return }
        }
        Darwin.kill(pid, SIGKILL)
        try await waitUntil { manager.activeTunnelServiceIDs().isEmpty }
        #expect(manager.tunnelSessionSnapshots().isEmpty)
    }

    @Test func start_timeoutIgnoringTERM_preservesPIDAndLateURLWithoutReactivating() async throws {
        let readyFile = FileManager.default.temporaryDirectory.appendingPathComponent("portdeck-tunnel-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: readyFile) }
        let path = readyFile.path.replacingOccurrences(of: "'", with: "'\\''")
        let manager = manager(script: "trap '' TERM; trap 'echo https://late.trycloudflare.com' USR1; echo ready > '\(path)'; while :; do :; done", iterations: 20)
        let id = UUID()
        let task = Task { try await manager.start(serviceID: id, localURL: localURL) }
        try await waitUntil { FileManager.default.fileExists(atPath: readyFile.path) }
        let pid = try #require(manager.tunnelSessionSnapshots()[id]?.processID)
        defer { Darwin.kill(pid, SIGKILL); manager.stopAllTunnels() }
        do {
            _ = try await task.value
            Issue.record("预期超时")
        } catch let error as QuickTunnelError {
            guard case .timedOut = error else { Issue.record("收到错误类型：\(error)"); return }
        }
        #expect(!isGone(pid))
        #expect(manager.activeTunnelServiceIDs() == [id])
        #expect(manager.tunnelSessionSnapshots()[id]?.errorMessage?.contains("30 秒") == true)
        Darwin.kill(pid, SIGUSR1)
        try await waitUntil { manager.tunnelSessionSnapshots()[id]?.publicURL != nil }
        #expect(manager.tunnelSessionSnapshots()[id]?.status == .failed)
        #expect(manager.tunnelSessionSnapshots()[id]?.processID == pid)
        manager.stopAllTunnels()
        #expect(manager.activeTunnelServiceIDs() == [id])
        Darwin.kill(pid, SIGKILL)
        try await waitUntil { manager.activeTunnelServiceIDs().isEmpty }
        #expect(manager.tunnelSessionSnapshots()[id]?.status == .failed)
        #expect(manager.tunnelSessionSnapshots()[id]?.processID == nil)
    }

    @Test func start_cancelIgnoringTERM_keepsStartingProcessTracked() async throws {
        let readyFile = FileManager.default.temporaryDirectory.appendingPathComponent("portdeck-tunnel-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: readyFile) }
        let path = readyFile.path.replacingOccurrences(of: "'", with: "'\\''")
        let manager = manager(script: "trap '' TERM; echo ready > '\(path)'; while :; do :; done")
        let id = UUID()
        let task = Task { try await manager.start(serviceID: id, localURL: localURL) }
        try await waitUntil { FileManager.default.fileExists(atPath: readyFile.path) }
        let pid = try #require(manager.tunnelSessionSnapshots()[id]?.processID)
        defer { Darwin.kill(pid, SIGKILL); manager.stopAllTunnels() }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("预期取消")
        } catch is CancellationError { }
        #expect(!isGone(pid))
        #expect(manager.activeTunnelServiceIDs() == [id])
        #expect(manager.tunnelSessionSnapshots()[id]?.processID == pid)
        Darwin.kill(pid, SIGKILL)
        try await waitUntil { manager.activeTunnelServiceIDs().isEmpty }
        #expect(manager.activeTunnelServiceIDs().isEmpty)
        #expect(manager.tunnelSessionSnapshots().isEmpty)
    }

    @Test func stopAll_cleansActiveAndStartingProcesses() async throws {
        let manager = QuickTunnelManager(
            executablePath: "/bin/sh", timeoutIterations: 100, pollNanoseconds: 10_000_000,
            argumentsProvider: { url in
                ["-c", url.port == 3000 ? "echo https://active.trycloudflare.com; exec /bin/sleep 10" :
                    "exec /bin/sleep 10"]
            }
        )
        defer { manager.stopAllTunnels() }
        let activeID = UUID()
        let startingID = UUID()
        _ = try await manager.start(serviceID: activeID, localURL: localURL)
        let starting = Task {
            try await manager.start(serviceID: startingID, localURL: URL(string: "http://127.0.0.1:3001")!)
        }
        try await waitUntil { manager.activeTunnelServiceIDs().count == 2 }
        let pids = manager.tunnelSessionSnapshots().values.compactMap(\.processID)
        #expect(pids.count == 2)
        manager.stopAllTunnels()
        do {
            _ = try await starting.value
            Issue.record("退出清理应取消创建")
        } catch is CancellationError { }
        #expect(pids.allSatisfy(isGone))
        #expect(manager.tunnelSessionSnapshots().isEmpty)
    }

    @Test func activeProcess_closesOutput_remainsActiveUntilStopped() async throws {
        let manager = manager(script: "echo https://closed-output.trycloudflare.com; exec 1>&- 2>&-; exec /bin/sleep 10")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        let session = try await manager.start(serviceID: id, localURL: localURL)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(manager.tunnelSessionSnapshots()[id]?.status == .active)
        manager.stop(serviceID: id)
        #expect(isGone(try #require(session.processID)))
    }

    @Test func manager_released_reapsOwnedProcess() async throws {
        var manager: QuickTunnelManager? = self.manager(script: "echo https://released.trycloudflare.com; exec /bin/sleep 10")
        let session = try await manager!.start(serviceID: UUID(), localURL: localURL)
        let pid = try #require(session.processID)
        manager = nil
        try await waitUntil { isGone(pid) }
    }

    @Test func repeatedStartAndStop_releasesPipeDescriptors() async throws {
        let manager = manager(script: "echo https://descriptor.trycloudflare.com; exec /bin/sleep 10")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        // Warm Foundation's process machinery before measuring owned pipe cleanup.
        for _ in 0..<2 {
            _ = try await manager.start(serviceID: id, localURL: localURL)
            manager.stop(serviceID: id)
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        let baseline = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
        for _ in 0..<12 {
            _ = try await manager.start(serviceID: id, localURL: localURL)
            manager.stop(serviceID: id)
        }
        try await waitUntil {
            let count = try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count
            return (count ?? Int.max) <= baseline + 2
        }
        #expect(manager.activeTunnelServiceIDs().isEmpty)
    }

    @Test func launch_missingExecutable_leavesNoActiveSession() async throws {
        let manager = QuickTunnelManager(executablePath: "/nonexistent/portdeck-fake-cloudflared")
        defer { manager.stopAllTunnels() }
        let id = UUID()
        do {
            _ = try await manager.start(serviceID: id, localURL: localURL)
            Issue.record("预期启动失败")
        } catch let error as QuickTunnelError {
            guard case .launchFailed = error else { Issue.record("收到错误类型：\(error)"); return }
        }
        #expect(manager.activeTunnelServiceIDs().isEmpty)
        #expect(manager.tunnelSessionSnapshots()[id]?.status == .failed)
        manager.stop(serviceID: id)
        #expect(manager.tunnelSessionSnapshots().isEmpty)
    }
}
