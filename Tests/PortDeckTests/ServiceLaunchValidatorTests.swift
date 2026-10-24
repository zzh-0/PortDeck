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
    func isExecutableFile(_ path: String) -> Bool { ["/project/bin/python3", "/other/bin/python3", "/usr/bin/env", "/project/run"].contains(path) }
    func shebang(at path: String) -> [String]? { path == "/project/run" ? scriptShebang : nil }
}
