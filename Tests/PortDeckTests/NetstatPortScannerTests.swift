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
    }
}
