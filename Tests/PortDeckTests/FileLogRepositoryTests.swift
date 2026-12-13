import Foundation
import Testing
@testable import PortDeck

@Suite struct FileLogRepositoryTests {
    @Test func liveTail_handlesSplitUnicodeAndLineLimit() {
        var text = "法"
        text.appendLiveOutput(String(repeating: "a", count: 1_024 * 1_024 - 1))
        #expect(text.utf8.count == 1_024 * 1_024 - 1)
        #expect(!text.contains("�"))
        text.appendLiveOutput("\n" + (0...2_000).map(String.init).joined(separator: "\n"))
        #expect(text.hasPrefix("1\n2\n"))
        #expect(text.hasSuffix("2000"))
    }

    @Test func displayBody_removesOnlyOneMatchingCommandHeader() {
        let run = ServiceLogRun(id: UUID(), serviceID: UUID(), startedAt: Date(), outcome: .running, command: "npm start")
        #expect(run.outputBody(from: "$ npm start\n$ npm start\nready") == "$ npm start\nready")
        #expect(run.outputBody(from: "$ other\nready") == "$ other\nready")
        #expect(run.outputBody(from: "$ npm start\n") == "")
    }

    @Test func runLifecycle_persistsContentAndOutcome() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = FileLogRepository(rootURL: root)
        let serviceID = UUID()
        let start = Date(timeIntervalSince1970: 1_700_000_000)

        let run = try repository.beginRun(serviceID: serviceID, command: "npm run dev", startedAt: start)
        try repository.append("ready\n", serviceID: serviceID, runID: run.id)
        let finished = try repository.finishRun(
            serviceID: serviceID,
            runID: run.id,
            outcome: .succeeded,
            exitCode: 0,
            endedAt: start.addingTimeInterval(5)
        )

        #expect(finished?.outcome == .succeeded)
        #expect(finished?.exitCode == 0)
        #expect(try repository.content(serviceID: serviceID, runID: run.id) == "ready\n")
        #expect(try repository.loadRuns(serviceID: serviceID).first?.id == run.id)
    }

    @Test func loadRuns_runningRecord_recoversAsInterrupted() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = FileLogRepository(rootURL: root)
        let serviceID = UUID()
        let run = try repository.beginRun(serviceID: serviceID, command: "server", startedAt: Date())

        let recovered = try repository.loadRuns(serviceID: serviceID)

        #expect(recovered.first?.id == run.id)
        #expect(recovered.first?.outcome == .interrupted)
        #expect(recovered.first?.endedAt != nil)
    }

    @Test func beginRun_prunesOldestRecords() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = FileLogRepository(rootURL: root, maximumRunsPerService: 2)
        let serviceID = UUID()

        let first = try repository.beginRun(serviceID: serviceID, command: "one", startedAt: Date(timeIntervalSince1970: 1))
        _ = try repository.beginRun(serviceID: serviceID, command: "two", startedAt: Date(timeIntervalSince1970: 2))
        let third = try repository.beginRun(serviceID: serviceID, command: "three", startedAt: Date(timeIntervalSince1970: 3))

        let runs = try repository.loadRuns(serviceID: serviceID)
        #expect(runs.count == 2)
        #expect(runs.first?.id == third.id)
        #expect(throws: (any Error).self) {
            try repository.content(serviceID: serviceID, runID: first.id)
        }
    }

    @Test func clearRuns_preservesRequestedRun() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = FileLogRepository(rootURL: root)
        let serviceID = UUID()
        let kept = try repository.beginRun(serviceID: serviceID, command: "keep", startedAt: Date())
        let removed = try repository.beginRun(serviceID: serviceID, command: "remove", startedAt: Date().addingTimeInterval(-1))

        let remaining = try repository.clearRuns(serviceID: serviceID, keeping: kept.id)

        #expect(remaining.map(\.id) == [kept.id])
        #expect(throws: (any Error).self) {
            try repository.content(serviceID: serviceID, runID: removed.id)
        }
    }

    @Test func append_largeOutput_stopsAtConfiguredLimit() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = FileLogRepository(
            rootURL: root,
            maximumBytesPerRun: 12
        )
        let serviceID = UUID()
        let run = try repository.beginRun(serviceID: serviceID, command: "server", startedAt: Date())

        try repository.append("12345678901234567890", serviceID: serviceID, runID: run.id)
        try repository.append("ignored", serviceID: serviceID, runID: run.id)

        let content = try repository.content(serviceID: serviceID, runID: run.id)
        #expect(content.hasPrefix("123456789012"))
        #expect(content.contains("日志已达到 5 MB 上限"))
        #expect(!content.contains("ignored"))
    }

    @Test func directoryURL_createsServiceLogDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = FileLogRepository(rootURL: root)
        let serviceID = UUID()

        let directory = try repository.directoryURL(serviceID: serviceID)

        #expect(directory.lastPathComponent == serviceID.uuidString)
        #expect(FileManager.default.fileExists(atPath: directory.path))
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
