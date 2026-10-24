import Testing
@testable import PortDeck

@Suite struct ServiceLaunchOptionsTests {
    private let service = ManagedService(
        name: "Web",
        workingDirectory: "/tmp",
        executable: "python3",
        arguments: ["server.py", "--bind", "127.0.0.1", "--custom={port}"],
        environment: ["PUBLIC_URL": "http://localhost:{port}"]
    )

    @Test func applying_environmentMode_setsPortAndReplacesPlaceholders() {
        let launched = ServiceLaunchOptions(port: 4_321, portMode: .environmentVariable)
            .applying(to: service)

        #expect(launched.expectedPort == 4_321)
        #expect(launched.environment["PORT"] == "4321")
        #expect(launched.environment["PUBLIC_URL"] == "http://localhost:4321")
        #expect(launched.arguments.last == "--custom=4321")
    }

    @Test func applying_argumentMode_appendsPortArgument() {
        let launched = ServiceLaunchOptions(port: 8_000, portMode: .portArgument)
            .applying(to: service)

        #expect(launched.arguments.suffix(2) == ["--port", "8000"])
        #expect(launched.environment["PORT"] == nil)
    }

    @Test func applying_probeOnly_doesNotAddPortToProcess() {
        let launched = ServiceLaunchOptions(port: 9_000, portMode: .probeOnly)
            .applying(to: service)

        #expect(launched.expectedPort == 9_000)
        #expect(launched.arguments.suffix(2) != ["--port", "9000"])
        #expect(launched.environment["PORT"] == nil)
    }

    @Test func commandPreview_portHasNoLocalizedThousandsSeparator() {
        let preview = ServiceLaunchOptions(port: 8_765, portMode: .environmentVariable)
            .commandPreview(for: service)

        #expect(preview == "PORT=8765 python3 server.py --bind 127.0.0.1 --custom=8765")
        #expect(!preview.contains("8,765"))
    }
}
