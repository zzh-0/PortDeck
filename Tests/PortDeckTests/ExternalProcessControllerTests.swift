import Darwin
import Foundation
import Testing
@testable import PortDeck

@Suite struct ExternalProcessControllerTests {
    @Test func runningChild_pauseResumeAndStop_followActualProcessState() async throws {
        let child = try startSleeper()
        defer { cleanUp(child) }
        let controller = DefaultExternalProcessController()
        let initial = try controller.snapshot(processID: child.processIdentifier)
        #expect(!initial.isPaused)

        try controller.send(.pause, to: initial.identity)
        #expect(try await waitForPause(true, identity: initial.identity, controller: controller))
        #expect(child.isRunning)

        try controller.send(.resume, to: initial.identity)
        #expect(try await waitForPause(false, identity: initial.identity, controller: controller))
        #expect(child.isRunning)

        try controller.send(.stop, to: initial.identity)
        #expect(await waitForExit(child))
    }

    @Test func pausedChild_stop_continuesPendingTerminationAndExits() async throws {
        let child = try startSleeper()
        defer { cleanUp(child) }
        let controller = DefaultExternalProcessController()
        let identity = try controller.snapshot(processID: child.processIdentifier).identity

        try controller.send(.pause, to: identity)
        #expect(try await waitForPause(true, identity: identity, controller: controller))
        try controller.send(.stop, to: identity)
        #expect(await waitForExit(child))
    }

    @Test func changedIdentity_allActionsRefuseToSignalProcess() throws {
        let child = try startSleeper()
        defer { cleanUp(child) }
        let controller = DefaultExternalProcessController()
        let original = try controller.snapshot(processID: child.processIdentifier)
        let staleIdentity = ExternalProcessIdentity(
            processID: original.identity.processID,
            startSeconds: original.identity.startSeconds + 1,
            startMicroseconds: original.identity.startMicroseconds
        )

        for action in [ExternalProcessAction.pause, .resume, .stop] {
            #expect(throws: ExternalProcessControlError.identityChanged(child.processIdentifier)) {
                try controller.send(action, to: staleIdentity)
            }
        }
        #expect(try controller.snapshot(processID: child.processIdentifier) == original)
        #expect(child.isRunning)
    }

    @Test func protectedProcessIDs_cannotBeInspectedOrSignalled() {
        let controller = DefaultExternalProcessController()
        for processID in [Int32(-1), 0, 1, getpid()] {
            #expect(throws: ExternalProcessControlError.protectedProcess(processID)) {
                try controller.snapshot(processID: processID)
            }
            let identity = ExternalProcessIdentity(processID: processID, startSeconds: 0, startMicroseconds: 0)
            for action in [ExternalProcessAction.pause, .resume, .stop] {
                #expect(throws: ExternalProcessControlError.protectedProcess(processID)) {
                    try controller.send(action, to: identity)
                }
            }
        }
    }

    private func startSleeper() throws -> Process {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        return child
    }

    private func cleanUp(_ child: Process) {
        if child.isRunning {
            Darwin.kill(child.processIdentifier, SIGCONT)
            Darwin.kill(child.processIdentifier, SIGTERM)
        }
        child.waitUntilExit()
    }

    private func waitForPause(
        _ paused: Bool,
        identity: ExternalProcessIdentity,
        controller: DefaultExternalProcessController
    ) async throws -> Bool {
        for _ in 0..<100 {
            let snapshot = try controller.snapshot(processID: identity.processID)
            guard snapshot.identity == identity else { return false }
            if snapshot.isPaused == paused { return true }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }

    private func waitForExit(_ child: Process) async -> Bool {
        for _ in 0..<100 {
            if !child.isRunning {
                child.waitUntilExit()
                return true
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }
}
