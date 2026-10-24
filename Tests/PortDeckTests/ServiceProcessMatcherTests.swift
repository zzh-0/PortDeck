import Darwin
import Foundation
import Testing
@testable import PortDeck

@Suite struct ServiceProcessMatcherTests {
    @Test func exactCommandAndProject_match() {
        #expect(matches(executable: "/bin/sleep", arguments: ["sleep", "30"], directory: "/tmp"))
    }

    @Test func differentCommandArgumentsOrProject_doNotMatch() {
        #expect(!matches(executable: "/bin/sleep", arguments: ["sleep", "31"], directory: "/tmp"))
        #expect(!matches(executable: "/bin/sleep", arguments: ["sleep", "30", "extra"], directory: "/tmp"))
        #expect(!matches(executable: "/usr/bin/false", arguments: ["sleep", "30"], directory: "/tmp"))
        #expect(!matches(executable: "/bin/sleep", arguments: ["sleep", "30"], directory: "/"))
        #expect(!matches(executable: "sleep", arguments: ["sleep", "30"], directory: "/tmp"))
        #expect(!matches(executable: "/bin/sleep", arguments: [], directory: "/tmp"))
    }

    @Test func unavailableProcessInformation_isNotAMatch() {
        let matcher = DefaultServiceProcessMatcher(inspector: MissingProcessInspector())
        #expect(!matcher.matches(service: service, processID: 123))
    }

    @Test func kernelArguments_keepEmptyArgumentsAndExcludeEnvironment() throws {
        var count: Int32 = 4
        var bytes = withUnsafeBytes(of: &count) { Data($0) }
        bytes.append(Data("/bin/tool\0\0tool\0a b\0\0last\0PATH=/bin\0".utf8))
        #expect(DarwinServiceProcessInspector.arguments(from: bytes) == ["tool", "a b", "", "last"])
        #expect(DarwinServiceProcessInspector.arguments(from: Data(bytes.dropLast(18))) == nil)
        #expect(DarwinServiceProcessInspector.arguments(from: Data([0, 0])) == nil)
    }

    @Test func ownTemporaryProcess_readsKernelIdentityAndRejectsWrongProject() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = directory
        try child.run()
        defer {
            if child.isRunning { child.terminate() }
            child.waitUntilExit()
        }
        let inspector = DarwinServiceProcessInspector()
        let description = try #require(inspector.description(processID: child.processIdentifier))
        #expect(description.arguments.dropFirst() == ["30"])
        var configuration = service
        configuration.workingDirectory = directory.path
        let matcher = DefaultServiceProcessMatcher()
        #expect(matcher.matches(service: configuration, processID: child.processIdentifier))
        configuration.workingDirectory = "/"
        #expect(!matcher.matches(service: configuration, processID: child.processIdentifier))
        configuration.workingDirectory = directory.path
        configuration.arguments = ["31"]
        #expect(!matcher.matches(service: configuration, processID: child.processIdentifier))
    }

    private var service: ManagedService {
        ManagedService(name: "Sleeper", workingDirectory: "/tmp", executable: "/bin/sleep", arguments: ["30"])
    }

    private func matches(executable: String, arguments: [String], directory: String) -> Bool {
        let launch = ResolvedServiceLaunch(workingDirectory: URL(fileURLWithPath: "/tmp"), executable: URL(fileURLWithPath: "/bin/sleep"), environment: [:])
        return DefaultServiceProcessMatcher.matches(service: service, launch: launch, process: ServiceProcessDescription(executablePath: executable, arguments: arguments, workingDirectory: directory))
    }
}

private struct MissingProcessInspector: ServiceProcessInspecting {
    func description(processID: Int32) -> ServiceProcessDescription? { nil }
}
