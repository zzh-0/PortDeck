import Foundation
import Testing
@testable import PortDeck

@Suite struct LsofPortScannerTests {
    @Test func parse_mixedListeners_returnsStructuredEndpoints() {
        let fixture = "p123\0cnode\0\nf10\0n127.0.0.1:3000\0\nf11\0n[::1]:3000\0\np456\0c开发服务\0\nf8\0n*:8080\0\n"

        let endpoints = LsofPortScanner.parse(fixture)

        #expect(endpoints.count == 3)
        #expect(endpoints[0].processID == 123)
        #expect(endpoints[0].address == "127.0.0.1")
        #expect(endpoints[0].ipVersion == .ipv4)
        #expect(endpoints[1].address == "::1")
        #expect(endpoints[1].ipVersion == .ipv6)
        #expect(endpoints[2].processName == "开发服务")
        #expect(endpoints[2].port == 8080)
    }

    @Test func parse_duplicateAndMalformedRecords_ignoresInvalidData() {
        let fixture = "p12\0cserver\0\nn127.0.0.1:abc\0\nn127.0.0.1:4000\0\nn127.0.0.1:4000\0\npbad\0cignored\0\nn*:9000\0\n"

        let endpoints = LsofPortScanner.parse(fixture)

        #expect(endpoints.count == 1)
        #expect(endpoints.first?.port == 4000)
    }

    @Test func lmStudioDetection_supportsProcessNameAndDefaultPort() {
        let appEndpoint = ListeningEndpoint(
            processID: 10,
            processName: "LM Studio",
            address: "127.0.0.1",
            port: 41343,
            ipVersion: .ipv4
        )
        let serverEndpoint = ListeningEndpoint(
            processID: 11,
            processName: "node",
            address: "127.0.0.1",
            port: 1234,
            ipVersion: .ipv4
        )

        #expect(appEndpoint.isLMStudio)
        #expect(serverEndpoint.isLMStudio)
    }
}
