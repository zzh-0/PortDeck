import Testing
@testable import PortDeck

@Suite struct DockerCLIManagerTests {
    @Test func parsePorts_ipv4AndIPv6_returnsPublishedMappings() {
        let mappings = DockerCLIManager.parsePorts(
            "0.0.0.0:8080->80/tcp, [::]:8080->80/tcp, 127.0.0.1:5432->5432/tcp"
        )

        #expect(mappings.count == 3)
        #expect(mappings[0].hostAddress == "0.0.0.0")
        #expect(mappings[0].hostPort == 8080)
        #expect(mappings[0].containerPort == 80)
        #expect(mappings[1].hostAddress == "::")
        #expect(mappings[2].exposureLabel == "仅本机")
    }

    @Test func parsePorts_unpublishedAndMalformed_ignoresEntries() {
        let mappings = DockerCLIManager.parsePorts("80/tcp, malformed, 127.0.0.1:3000->3000/udp")

        #expect(mappings.count == 1)
        #expect(mappings[0].hostPort == 3000)
        #expect(mappings[0].transport == "udp")
    }

    @Test func parsePorts_invalidTargetsAndRanges_doNotCreateMappings() {
        let invalid = "127.0.0.1:9000->, *:100->/tcp, *:0->80/tcp, *:70000->80/tcp, *:80->65536/tcp"
        #expect(DockerCLIManager.parsePorts(invalid).isEmpty)
        let ipv6 = DockerCLIManager.parsePorts("[::]:8080->80/tcp")
        #expect(ipv6.first?.hostEndpoint.localSocketAddress == "[::1]:8080")
    }

    @Test func runtimeUnavailable_classifiesSocketConnectionErrors() {
        #expect(DockerCLIManager.isRuntimeUnavailable(
            "failed to connect to the docker API at unix:///Users/test/.docker/run/docker.sock: no such file or directory"
        ))
        #expect(!DockerCLIManager.isRuntimeUnavailable("permission denied"))
    }
}
