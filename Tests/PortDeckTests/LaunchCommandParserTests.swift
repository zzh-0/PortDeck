import Foundation
import Testing
@testable import PortDeck

@Suite struct LaunchCommandParserTests {
    @Test func parse_cdAndPythonCommand_returnsStructuredFields() throws {
        let result = try LaunchCommandParser.parse(
            "cd /Users/test/project\npython3 server.py --port 8000",
            baseDirectory: "/tmp"
        )

        #expect(result.workingDirectory == "/Users/test/project")
        #expect(result.executable == "python3")
        #expect(result.arguments == ["server.py", "--port", "8000"])
    }

    @Test func parse_quotedDirectoryAndArguments_preservesSpaces() throws {
        let result = try LaunchCommandParser.parse(
            "cd \"/Users/test/My Project\"\npython3 \"my server.py\"",
            baseDirectory: "/tmp"
        )

        #expect(result.workingDirectory == "/Users/test/My Project")
        #expect(result.arguments == ["my server.py"])
    }

    @Test func parse_singleCommand_keepsBaseDirectory() throws {
        let result = try LaunchCommandParser.parse("npm run dev", baseDirectory: "/work/app")

        #expect(result.workingDirectory == "/work/app")
        #expect(result.executable == "npm")
        #expect(result.arguments == ["run", "dev"])
    }

    @Test func parse_relativeDirectory_resolvesAgainstCurrentDirectory() throws {
        let result = try LaunchCommandParser.parse(
            "cd web\npython3 server.py",
            baseDirectory: "/work/app"
        )

        #expect(result.workingDirectory == "/work/app/web")
    }

    @Test func parse_compoundShellCommand_isRejected() {
        #expect(throws: LaunchCommandParseError.self) {
            try LaunchCommandParser.parse("npm run build && npm start", baseDirectory: "/tmp")
        }
    }
}
