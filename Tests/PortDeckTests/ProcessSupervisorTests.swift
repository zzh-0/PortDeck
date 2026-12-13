import Darwin
import Foundation
import Testing
@testable import PortDeck

// RelayFixture waits synchronously for swiftc. Keep parallel compilers from
// occupying every test worker while other suites drain process pipes.
@Suite(.serialized) struct ProcessSupervisorTests {
    @Test func missingEntrypoint_refusesBeforeSpawningAnotherApplication() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeck-Entry-Guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(!ProcessLogCapture.hasCheckedEntrypoint)
        let supervisor = DefaultProcessSupervisor(temporaryDirectory: root)
        let service = ManagedService(name: "Entry guard fixture", workingDirectory: root.path, executable: "/bin/sleep", arguments: ["30"])
        #expect(throws: ProcessSupervisorError.self) {
            try supervisor.start(service: service, onOutput: { _ in }, onTermination: { _ in })
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(supervisor.processIDs(for: service.id).isEmpty)
    }

    @Test func descendantValidation_rejectsUnrelatedAndReusedIdentities() throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { if child.isRunning { child.terminate(); child.waitUntilExit() } }
        let unrelated = Process()
        unrelated.executableURL = URL(fileURLWithPath: "/bin/sleep")
        unrelated.arguments = ["30"]
        try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate(); unrelated.waitUntilExit() } }
        let root = try #require(ProcessLogCapture.Identity.read(getpid()))
        let identity = try #require(ProcessLogCapture.Identity.read(child.processIdentifier))
        let sibling = try #require(ProcessLogCapture.Identity.read(unrelated.processIdentifier))
        #expect(DefaultProcessSupervisor.isDescendant(identity, of: root))
        #expect(!DefaultProcessSupervisor.isDescendant(sibling, of: identity))
        let reusedRoot = ProcessLogCapture.Identity(processID: root.processID, seconds: root.seconds + 1, microseconds: root.microseconds)
        #expect(!DefaultProcessSupervisor.isDescendant(identity, of: reusedRoot))
        let reusedChild = ProcessLogCapture.Identity(processID: identity.processID, seconds: identity.seconds + 1, microseconds: identity.microseconds)
        #expect(!DefaultProcessSupervisor.isDescendant(reusedChild, of: root))
    }

    @Test func startAndStop_waitsForFinalOutputAndTermination() async throws {
        let fixture = try RelayFixture()
        defer { fixture.clean() }
        let supervisor = DefaultProcessSupervisor(captureExecutableURL: fixture.executable, temporaryDirectory: fixture.directory)
        let events = CaptureEvents()
        let service = ManagedService(name: "Sleeper", workingDirectory: "/tmp", executable: "/bin/sh", arguments: [
            "-c", "trap 'printf final; exit 0' TERM; printf ready; while :; do /bin/sleep 0.1; done"
        ])
        let pid = try supervisor.start(service: service, onOutput: { events.output($0) }, onTermination: { events.terminate($0) })
        let serviceIdentity = ProcessLogCapture.Identity.read(pid)
        defer { terminateTemporaryProcess(serviceIdentity) }
        #expect(supervisor.processIDs(for: service.id).contains(pid))
        try await waitUntil { events.text.contains("ready") }
        await supervisor.stop(serviceID: service.id)
        #expect(events.terminated)
        #expect(events.text.hasSuffix("final"))
        #expect(events.order.last == "terminated")
        #expect(supervisor.processIDs(for: service.id).isEmpty)
    }

    @Test func rapidRuns_keepTailAndUTF8InTheirOwnRun() async throws {
        let fixture = try RelayFixture()
        defer { fixture.clean() }
        let supervisor = DefaultProcessSupervisor(captureExecutableURL: fixture.executable, temporaryDirectory: fixture.directory)
        let id = UUID()
        for _ in 0..<8 {
            let events = CaptureEvents()
            let service = ManagedService(id: id, name: "UTF8", workingDirectory: "/tmp", executable: "/bin/sh", arguments: [
                "-c", #"printf '\360\237'; /bin/sleep 0.08; printf '\220\261tail'; printf stderr >&2"#
            ])
            let pid = try supervisor.start(service: service, onOutput: { events.output($0) }, onTermination: { events.terminate($0) })
            let serviceIdentity = ProcessLogCapture.Identity.read(pid)
            defer { terminateTemporaryProcess(serviceIdentity) }
            try await waitUntil { events.terminated }
            #expect(events.text == "🐱tailstderr")
            #expect(events.order.last == "terminated")
            #expect(events.status == 0)
        }
        let remaining = try FileManager.default.contentsOfDirectory(atPath: fixture.directory.path)
        #expect(!remaining.contains { $0.hasPrefix("PortDeck-Capture-") })
    }

    @Test func captureLimit_boundsFileAndKeepsDraining() async throws {
        let fixture = try RelayFixture()
        defer { fixture.clean() }
        let supervisor = DefaultProcessSupervisor(captureExecutableURL: fixture.executable, temporaryDirectory: fixture.directory, maximumCaptureBytes: 1_024)
        let events = CaptureEvents()
        let service = ManagedService(name: "Large output", workingDirectory: "/tmp", executable: "/bin/sh", arguments: [
            "-c", "/usr/bin/head -c 2097152 /dev/zero; printf final"
        ])
        let pid = try supervisor.start(service: service, onOutput: { events.output($0) }, onTermination: { events.terminate($0) })
        let serviceIdentity = ProcessLogCapture.Identity.read(pid)
        defer { terminateTemporaryProcess(serviceIdentity) }
        try await waitUntil { events.terminated }
        #expect(events.status == 0)
        #expect(events.text.utf8.count == 1_024 + ProcessLogCapture.truncationMarker.count)
        #expect(events.text.contains("临时采集上限"))
    }

    @Test func parentExits_removesSpoolAndServiceStillWrites() async throws {
        let fixture = try RelayFixture()
        defer { fixture.clean() }
        let parent = Process()
        parent.executableURL = URL(fileURLWithPath: "/bin/sleep")
        parent.arguments = ["30"]
        try parent.run()
        defer { if parent.isRunning { parent.terminate(); parent.waitUntilExit() } }
        let identity = try #require(ProcessLogCapture.Identity.read(parent.processIdentifier))
        let directory = fixture.directory.appendingPathComponent("orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let marker = fixture.directory.appendingPathComponent("survived")
        let configuration = ProcessLogCapture.Configuration(
            executable: "/bin/sh",
            arguments: ["-c", "/bin/sleep 0.5; /usr/bin/head -c 2097152 /dev/zero; printf survived > \"$1\"", "fixture", marker.path],
            workingDirectory: "/tmp",
            parent: identity, maximumBytes: 1_024
        )
        try ProcessLogCapture.write(configuration, named: "configuration.json", in: directory)
        let relay = Process()
        relay.executableURL = fixture.executable
        relay.arguments = [ProcessLogCapture.argument, directory.path]
        try relay.run()
        defer { if relay.isRunning { relay.terminate(); relay.waitUntilExit() } }
        try await waitUntil { ProcessLogCapture.read(Bool.self, named: "ready.json", in: directory) == true }
        try ProcessLogCapture.write(true, named: "go.json", in: directory)
        try await waitUntil { ProcessLogCapture.read(ProcessLogCapture.Started.self, named: "started.json", in: directory) != nil }
        let started = try #require(ProcessLogCapture.read(ProcessLogCapture.Started.self, named: "started.json", in: directory))
        defer { terminateTemporaryProcess(started.identity) }
        parent.terminate()
        parent.waitUntilExit()
        try await waitUntil { !FileManager.default.fileExists(atPath: directory.path) }
        try await waitUntil { FileManager.default.fileExists(atPath: marker.path) }
        try await waitUntil { !relay.isRunning }
        #expect(try String(contentsOf: marker) == "survived")
        #expect(relay.terminationStatus == 0)
    }

    @Test func rootExitWithInheritedPipe_completesAndKeepsDescendantOutputSafe() async throws {
        let fixture = try RelayFixture()
        defer { fixture.clean() }
        let supervisor = DefaultProcessSupervisor(captureExecutableURL: fixture.executable, temporaryDirectory: fixture.directory)
        let events = CaptureEvents()
        let marker = fixture.directory.appendingPathComponent("descendant-survived")
        let release = fixture.directory.appendingPathComponent("release-descendant")
        let descendantPIDFile = fixture.directory.appendingPathComponent("descendant.pid")
        var descendantIdentity: ProcessLogCapture.Identity?
        defer { terminateTemporaryProcess(descendantIdentity) }
        let service = ManagedService(name: "Inherited output", workingDirectory: "/tmp", executable: "/bin/sh", arguments: [
            "-c", #"""
            (while [ ! -f "$2" ]; do /bin/sleep 0.05; done; printf descendant && printf survived > "$1") &
            printf '%s' "$!" > "$3"
            printf rootTail
            exit 0
            """#,
            "fixture", marker.path, release.path, descendantPIDFile.path
        ])
        let pid = try supervisor.start(service: service, onOutput: { events.output($0) }, onTermination: { events.terminate($0) })
        let identity = ProcessLogCapture.Identity.read(pid)
        defer { terminateTemporaryProcess(identity) }
        try await waitUntil {
            guard let text = try? String(contentsOf: descendantPIDFile) else { return false }
            return Int32(text) != nil
        }
        let descendantPID = try #require(Int32(String(contentsOf: descendantPIDFile)))
        let verifiedDescendant = try #require(ProcessLogCapture.Identity.read(descendantPID))
        descendantIdentity = verifiedDescendant

        // The descendant holds stdout open until explicitly released. Completion
        // must not depend on it exiting, even if the test task is scheduled late.
        try await waitUntil { events.terminated }
        #expect(events.text == "rootTail")
        #expect(events.status == 0)
        #expect(verifiedDescendant.isCurrent)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        try Data().write(to: release)
        try await waitUntil { (try? String(contentsOf: marker)) == "survived" }
        #expect(try String(contentsOf: marker) == "survived")
        #expect(events.text == "rootTail")
    }

    @Test func utf8Decoder_handlesEverySplitAndMalformedTail() {
        let bytes = Data("ASCII中文🐱é\n".utf8)
        for offset in 0...bytes.count {
            var decoder = ProcessOutputDecoder()
            let text = decoder.decode(bytes.prefix(offset)) + decoder.decode(bytes.suffix(bytes.count - offset), final: true)
            #expect(text == "ASCII中文🐱é\n")
        }
        var decoder = ProcessOutputDecoder()
        #expect(decoder.decode(Data([0xF0, 0x9F])).isEmpty)
        #expect(decoder.decode(Data(), final: true) == "�")
    }

    @Test func helperWithoutHandshake_failsWithoutLaunchingService() throws {
        let fixture = try RelayFixture()
        defer { fixture.clean() }
        let supervisor = DefaultProcessSupervisor(captureExecutableURL: URL(fileURLWithPath: "/usr/bin/true"), temporaryDirectory: fixture.directory)
        let service = ManagedService(name: "Not launched", workingDirectory: "/tmp", executable: "/bin/sleep", arguments: ["30"])
        #expect(throws: ProcessSupervisorError.self) {
            try supervisor.start(service: service, onOutput: { _ in }, onTermination: { _ in })
        }
        #expect(supervisor.processIDs(for: service.id).isEmpty)
    }
}

private final class CaptureEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var chunks: [String] = []
    private var sequence: [String] = []
    private var exitStatus: Int32?
    func output(_ text: String) { lock.lock(); chunks.append(text); sequence.append("output"); lock.unlock() }
    func terminate(_ status: Int32) { lock.lock(); exitStatus = status; sequence.append("terminated"); lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return chunks.joined() }
    var terminated: Bool { lock.lock(); defer { lock.unlock() }; return exitStatus != nil }
    var status: Int32? { lock.lock(); defer { lock.unlock() }; return exitStatus }
    var order: [String] { lock.lock(); defer { lock.unlock() }; return sequence }
}

private struct RelayFixture {
    let directory: URL
    let executable: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("PortDeck-Relay-Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        executable = directory.appendingPathComponent("relay")
        let main = directory.appendingPathComponent("main.swift")
        try "import Foundation\nProcessLogCapture.runIfRequested()\nexit(64)\n".write(to: main, atomically: true, encoding: .utf8)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compiler.arguments = ["swiftc", root.appendingPathComponent("Sources/PortDeck/Services/ProcessLogCapture.swift").path, main.path, "-o", executable.path]
        try compiler.run()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw CocoaError(.executableNotLoadable) }
    }

    func clean() { try? FileManager.default.removeItem(at: directory) }
}

private func waitUntil(_ predicate: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(8)
    while !predicate() {
        if Date() > deadline { throw CocoaError(.executableRuntimeMismatch) }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

private func terminateTemporaryProcess(_ identity: ProcessLogCapture.Identity?) {
    if let identity, identity.isCurrent { Darwin.kill(identity.processID, SIGTERM) }
}
