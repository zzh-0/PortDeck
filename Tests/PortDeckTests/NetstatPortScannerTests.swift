import Foundation
import Testing
@testable import PortDeck

@Suite struct NetstatPortScannerTests {
    @Test func parse_listeners_returnsProcessAndAddressData() {
        let output = """
        Proto Recv-Q Send-Q Local Address Foreign Address (state) rxbytes txbytes rhiwat shiwat process:pid state options
        tcp4 0 0 127.0.0.1.5173 *.* LISTEN 0 0 131072 131072 node:321 00000 00000006
        tcp6 0 0 *.11434 *.* LISTEN 0 0 131072 131072 ollama:456 00000 00000006
        tcp4 0 0 127.0.0.1.63334 *.* LISTEN 0 0 131072 131072 Xiaomi MiMo:789 00100 00000106
        tcp4 0 0 127.0.0.1.9999 127.0.0.1.50000 ESTABLISHED 0 0 131072 131072 node:321 00102 00000008
        """

        let endpoints = NetstatPortScanner.parse(output)

        #expect(endpoints.count == 3)
        #expect(endpoints.first(where: { $0.port == 5173 })?.processName == "node")
        #expect(endpoints.first(where: { $0.port == 63334 })?.processName == "Xiaomi MiMo")
        #expect(endpoints.first(where: { $0.port == 11434 })?.address == "::")
        #expect(endpoints.first(where: { $0.port == 11434 })?.ipVersion == .ipv6)
    }

    @Test func parse_malformedRows_areIgnored() {
        let output = "tcp4 0 0 broken *.* LISTEN 0 0 1 1 invalid"
        #expect(NetstatPortScanner.parse(output).isEmpty)
        #expect(NetstatPortScanner.parse("tcp4 0 0 *.80 *.* LISTEN 0 0 1 bad:10 x y z").isEmpty)
    }

    @Test func partialSnapshot_triggersFallbackRatherThanDroppingAListener() {
        let fixture = """
        tcp4 0 0 *.80 *.* LISTEN 0 0 1 1 node:321 0 0
        tcp4 0 0 *.81 *.* LISTEN 0 0 1 1 node:bad 0 0
        """
        #expect(throws: PortScanError.self) { try NetstatPortScanner.parse(fixture, strict: true) }
    }

    @Test(arguments: ["/usr/bin/true", "/usr/bin/false"])
    func emptyOrFailedNetstat_usesFallback(_ executable: String) async throws {
        let primary = NetstatPortScanner(executableURL: URL(fileURLWithPath: executable))
        let expected = LsofPortScanner.parse("p321\0cnode\0\nn127.0.0.1:5173\0\n")
        let scanner = DefaultPortScanner(primary: primary, fallback: FixedScanner(endpoints: expected))
        #expect(try await scanner.scan() == expected)
    }

    @Test func validPrimary_doesNotRequireFallback() async throws {
        let expected = NetstatPortScanner.parse("tcp4 0 0 *.80 *.* LISTEN 0 0 1 1 node:321 0 0")
        let scanner = DefaultPortScanner(primary: FixedScanner(endpoints: expected),
                                         fallback: LsofPortScanner(executableURL: URL(fileURLWithPath: "/bin/echo")))
        #expect(try await scanner.scan() == expected)
    }

    @Test func emptyPrimary_unreadableFallbackDoesNotReportFreePorts() async {
        let scanner = DefaultPortScanner(primary: FixedScanner(endpoints: []),
                                         fallback: LsofPortScanner(executableURL: URL(fileURLWithPath: "/bin/echo")))
        await #expect(throws: PortScanError.self) { try await scanner.scan() }
    }

    @Test func lsofNoMatches_acceptsSilentExitOne() async throws {
        let scanner = LsofPortScanner(executableURL: URL(fileURLWithPath: "/usr/bin/false"))
        #expect(try await scanner.scan().isEmpty)
    }
}

@Suite struct LocalCommandOutputTests {
    @Test func fullDiagnosticPipe_doesNotBlockOrPolluteOutput() async throws {
        let result = try await LocalCommandOutput.run(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", "/usr/bin/head -c 262144 /dev/zero >&2 && printf complete"]
        )
        #expect(result.status == 0)
        #expect(result.stderr.count == 262_144)
        #expect(String(decoding: result.stdout, as: UTF8.self) == "complete")
    }

    @Test func hangingCommand_timesOutWithoutWaitingForExit() async {
        await #expect(throws: LocalCommandOutput.Failure.timeout("sleep")) {
            try await LocalCommandOutput.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["5"], timeout: .milliseconds(100)
            )
        }
    }

    @Test func cancelledCommand_doesNotReturnPartialOutput() async {
        let task = Task {
            try await LocalCommandOutput.run(executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["5"])
        }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
    }
}

private struct FixedScanner: PortScanning {
    let endpoints: [ListeningEndpoint]
    func scan() async throws -> [ListeningEndpoint] { endpoints }
}
