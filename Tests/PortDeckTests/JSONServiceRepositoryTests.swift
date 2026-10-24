import Foundation
import Testing
@testable import PortDeck

@Suite struct JSONServiceRepositoryTests {
    @Test func saveAndLoad_roundTripsService() throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let fileURL = temporaryDirectory.appendingPathComponent("nested/services.json")
        let repository = JSONServiceRepository(fileURL: fileURL)
        let service = ManagedService(
            name: "Docs",
            workingDirectory: "/tmp",
            executable: "npm",
            arguments: ["run", "dev"],
            environment: ["PORT": "4321"],
            expectedPort: 4321,
            portLaunchMode: .environmentVariable,
            preferredScheme: .http
        )

        try repository.save([service])

        #expect(try repository.load() == [service])
    }

    @Test func load_legacyServiceWithoutPortMode_usesCompatibleDefault() throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let fileURL = temporaryDirectory.appendingPathComponent("services.json")
        let legacyJSON = """
        [{
          "id": "6DEDC2B3-788F-4AB0-A0F7-734A53C38C2C",
          "name": "Legacy",
          "workingDirectory": "/tmp",
          "executable": "npm",
          "arguments": ["run", "dev"],
          "environment": {},
          "expectedPort": 8765,
          "preferredScheme": "automatic"
        }]
        """
        try Data(legacyJSON.utf8).write(to: fileURL)

        let service = try #require(JSONServiceRepository(fileURL: fileURL).load().first)
        #expect(service.portLaunchMode == nil)
        #expect(service.effectivePortLaunchMode == .environmentVariable)
    }

    @Test func load_missingFile_returnsEmptyArray() throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let repository = JSONServiceRepository(fileURL: temporaryDirectory.appendingPathComponent("missing.json"))
        #expect(try repository.load() == [])
    }

    @Test func load_corruptFile_throws() throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let fileURL = temporaryDirectory.appendingPathComponent("services.json")
        try Data("not-json".utf8).write(to: fileURL)
        let repository = JSONServiceRepository(fileURL: fileURL)
        #expect(throws: (any Error).self) {
            try repository.load()
        }
    }

    @Test func runningIdentity_roundTripsWithoutDuplicatingEnvironmentValues() throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let repository = JSONServiceRepository(fileURL: temporaryDirectory.appendingPathComponent("services.json"))
        let service = ManagedService(name: "Server", workingDirectory: "/tmp", executable: "/bin/sleep",
                                     arguments: ["30"], environment: ["TOKEN": "fixture-secret"])
        let identity = ExternalProcessIdentity(processID: 12345, startSeconds: 100, startMicroseconds: 2)
        let record = ServiceProcessRecord(service: service, identity: identity)
        try repository.saveProcessRecords([record])
        #expect(try repository.loadProcessRecords() == [record])
        let file = temporaryDirectory.appendingPathComponent("running-processes.json")
        #expect(try !String(contentsOf: file).contains("fixture-secret"))
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)
        var changed = service
        changed.environment["TOKEN"] = "different-secret"
        #expect(!record.matches(configuration: changed))
        #expect(record.matches(configuration: service))
    }

    @Test func corruptRunningIdentity_throwsWithoutModifyingServiceConfiguration() throws {
        let temporaryDirectory = try makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporaryDirectory) }
        let repository = JSONServiceRepository(fileURL: temporaryDirectory.appendingPathComponent("services.json"))
        let service = ManagedService(name: "Server", workingDirectory: "/tmp", executable: "/bin/sleep", arguments: ["30"])
        try repository.save([service])
        try Data("corrupt".utf8).write(to: temporaryDirectory.appendingPathComponent("running-processes.json"))
        #expect(throws: (any Error).self) { try repository.loadProcessRecords() }
        #expect(try repository.load() == [service])
    }

    private func makeTemporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
