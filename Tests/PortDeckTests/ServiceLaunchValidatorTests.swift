import Foundation
import Testing
@testable import PortDeck

@Suite struct ServiceLaunchValidatorTests {
    @Test func invalidPersistedPorts_areRejected() {
        let fixture = LaunchFileSystemFixture()
        for port in [0, -1, 65536] {
            var service = fixture.service
            service.expectedPort = port
            #expect(throws: ServiceLaunchValidationError.invalidPort(port)) {
                try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
            }
        }
    }

    @Test func explicitPathAndRelativePath_resolveAgainstProject() throws {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.executable = "./bin/python3"
        let result = try ServiceLaunchResolution.resolve(service, inheritedEnvironment: [:], fileSystem: fixture)
        #expect(result.executable.path == "/project/bin/python3")
        #expect(result.workingDirectory.path == "/project")
    }

    @Test func explicitPATH_isUsedInsteadOfInheritedPATH() throws {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.environment["PATH"] = "bin"
        let result = try ServiceLaunchResolution.resolve(service, inheritedEnvironment: ["PATH": "/other/bin"], fileSystem: fixture)
        #expect(result.executable.path == "/project/bin/python3")
        #expect(result.environment["PATH"] == "bin")
    }

    @Test func nvmDefault_resolvesLatestMatchingInstalledVersion() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let aliases = root.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: aliases.appendingPathComponent("lts"), withIntermediateDirectories: true)
        for name in ["v22.9.1", "v22.10.1", "v22.10.12", "v24.0.0", "v24.0.1-beta", "v99.0.0:bad"] {
            let bin = root.appendingPathComponent("versions/node/\(name)/bin")
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try FileManager.default.createSymbolicLink(atPath: bin.appendingPathComponent("node").path,
                                                       withDestinationPath: "/usr/bin/true")
        }
        try Data("lts/test\n".utf8).write(to: aliases.appendingPathComponent("lts/*"))
        try Data("v22.9.1\n".utf8).write(to: aliases.appendingPathComponent("lts/test"))
        let fs = LocalServiceLaunchFileSystem(nvmDirectory: root)
        let defaultAlias = aliases.appendingPathComponent("default")
        #expect(fs.defaultNodeBin() == nil)
        for (alias, version) in [("22", "v22.10.12"), ("v22.10", "v22.10.12"),
                                 ("node", "v24.0.0"), ("lts/*", "v22.9.1")] {
            try Data(alias.utf8).write(to: defaultAlias)
            #expect(fs.defaultNodeBin() == root.appendingPathComponent("versions/node/\(version)/bin").path)
        }
        for alias in ["default", "../other", "system", "2", "23", "v22..1"] {
            try Data(alias.utf8).write(to: defaultAlias)
            #expect(fs.defaultNodeBin() == nil)
        }
    }

    @Test func finderLaunch_findsNpmAndNodeWithoutReplacingExistingPaths() throws {
        let fixture = LaunchFileSystemFixture()
        var service = ManagedService(name: "NPM", workingDirectory: "/project", executable: "npm")
        let inherited = ["PATH": "/project/bin"]
        try DefaultServiceLaunchValidator(inheritedEnvironment: inherited, fileSystem: fixture).validate(service)
        let launch = try ServiceLaunchResolution.resolve(service, inheritedEnvironment: inherited, fileSystem: fixture)
        #expect(launch.executable.path == "/nvm/bin/npm")
        #expect(launch.environment["PATH"] == "/project/bin:/nvm/bin")
        service.environment["PATH"] = "/project/bin"
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("npm")) {
            try ServiceLaunchResolution.resolve(service, inheritedEnvironment: inherited, fileSystem: fixture)
        }
    }

    @Test func inheritedNode_doesNotMixWithNvmOrExposeUnrelatedBinaries() throws {
        let fixture = LaunchFileSystemFixture()
        let inherited = ["PATH": "/other/bin"]
        var service = ManagedService(name: "Node", workingDirectory: "/project", executable: "node")
        let launch = try ServiceLaunchResolution.resolve(service, inheritedEnvironment: inherited, fileSystem: fixture)
        #expect(launch.executable.path == "/other/bin/node")
        #expect(launch.environment["PATH"] == "/other/bin")
        service.executable = "npm"
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("npm")) {
            try ServiceLaunchResolution.resolve(service, inheritedEnvironment: inherited, fileSystem: fixture)
        }
        service.executable = "unrelated"
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("unrelated")) {
            try ServiceLaunchResolution.resolve(service, inheritedEnvironment: [:], fileSystem: fixture)
        }
    }

    @Test func inaccessibleDirectory_failsBeforeExecutableLookup() {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.workingDirectory = "/missing"
        #expect(throws: ServiceLaunchValidationError.invalidWorkingDirectory("/missing")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func unavailableExecutable_hasActionableError() {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.executable = "missing-python"
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("missing-python")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func explicitEnvironments_requireUsableStructure() {
        let fixture = LaunchFileSystemFixture()
        for key in ["VIRTUAL_ENV", "CONDA_PREFIX", "PYTHONHOME"] {
            var service = fixture.service
            service.environment[key] = "/missing"
            #expect(throws: ServiceLaunchValidationError.invalidEnvironment(key, "/missing")) {
                try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
            }
        }
    }

    @Test func virtualEnvironment_doesNotSilentlySelectOutsidePython() {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.executable = "/other/bin/python3"
        service.environment["VIRTUAL_ENV"] = "/project"
        #expect(throws: ServiceLaunchValidationError.interpreterOutsideEnvironment("VIRTUAL_ENV", "/project", "/other/bin/python3")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func virtualEnvironment_explicitInterpreterPasses() throws {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.executable = "/project/bin/python3"
        service.environment["VIRTUAL_ENV"] = "/project"
        try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
    }

    @Test func envDispatcher_missingInterpreterIsDetected() {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.executable = "/usr/bin/env"
        service.arguments = ["missing-python", "-m", "http.server"]
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("missing-python")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func invalidEnvironmentName_isRejected() {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.environment["BAD=NAME"] = "value"
        #expect(throws: ServiceLaunchValidationError.invalidCommand) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func executableScript_missingShebangInterpreterIsDetected() {
        let fixture = LaunchFileSystemFixture(scriptShebang: ["/missing/python", "-u"])
        var service = fixture.service
        service.executable = "/project/run"
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("/missing/python")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func executableScript_envShebangMissingInterpreterIsDetected() {
        let fixture = LaunchFileSystemFixture(scriptShebang: ["/usr/bin/env", "missing-python"])
        var service = fixture.service
        service.executable = "/project/run"
        #expect(throws: ServiceLaunchValidationError.executableUnavailable("missing-python")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }

    @Test func envDispatcher_checksVirtualEnvironmentSelection() {
        let fixture = LaunchFileSystemFixture()
        var service = fixture.service
        service.executable = "/usr/bin/env"
        service.arguments = ["python3"]
        service.environment = ["PATH": "/other/bin", "VIRTUAL_ENV": "/project"]
        #expect(throws: ServiceLaunchValidationError.interpreterOutsideEnvironment("VIRTUAL_ENV", "/project", "/other/bin/python3")) {
            try DefaultServiceLaunchValidator(inheritedEnvironment: [:], fileSystem: fixture).validate(service)
        }
    }
}

private struct LaunchFileSystemFixture: ServiceLaunchFileSystem {
    var scriptShebang: [String]? = nil
    var service: ManagedService {
        ManagedService(name: "Fixture", workingDirectory: "/project", executable: "python3", environment: ["PATH": "/project/bin"])
    }
    func isDirectory(_ path: String) -> Bool { ["/project", "/project/bin", "/project/lib", "/other/bin"].contains(path) }
    func isReadableAndSearchableDirectory(_ path: String) -> Bool { isDirectory(path) }
    func defaultNodeBin() -> String? { "/nvm/bin" }
    func isExecutableFile(_ path: String) -> Bool {
        ["/project/bin/python3", "/other/bin/python3", "/usr/bin/env", "/project/run",
         "/nvm/bin/npm", "/nvm/bin/node", "/nvm/bin/unrelated", "/other/bin/node"].contains(path)
    }
    func shebang(at path: String) -> [String]? {
        if path == "/nvm/bin/npm" { return ["/usr/bin/env", "node"] }
        return path == "/project/run" ? scriptShebang : nil
    }
}
