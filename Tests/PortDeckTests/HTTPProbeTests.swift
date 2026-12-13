import Foundation
import Network
import Testing
@testable import PortDeck

@Suite struct HTTPProbeTests {
    @Test func probe_httpListener_returnsLoopbackURL() async throws {
        let (listener, port) = try await serve()
        defer { listener.cancel() }

        let url = await DefaultHTTPProbe().probe(port: port, preferredScheme: .http)

        #expect(url?.absoluteString == "http://127.0.0.1:\(port)")
    }

    @Test func ipv6Listener_usesOnlyItsBoundFamily() async throws {
        let (listener, port) = try await serve(ipv6: true)
        defer { listener.cancel() }

        let probe: any HTTPProbing = DefaultHTTPProbe()
        for address in ["::1", "::", "*"] {
            let endpoint = endpoint(address, port, .ipv6)
            let url = await probe.probe(endpoint: endpoint, preferredScheme: .automatic)
            #expect(url?.absoluteString == "http://[::1]:\(port)")
        }
    }

    @Test func nonLoopbackBinding_doesNotOpenDifferentListenerOnSamePort() async throws {
        let (listener, port) = try await serve()
        defer { listener.cancel() }

        let probe = DefaultHTTPProbe()
        let other = endpoint("192.0.2.1", port, .ipv4)
        #expect(await probe.probe(endpoint: other, preferredScheme: .http) == nil)
        #expect(endpoint("127.0.0.2", port, .ipv4).localSocketAddress == "127.0.0.2:\(port)")
        #expect(endpoint("0.0.0.0", port, .ipv4).localSocketAddress == "127.0.0.1:\(port)")
        #expect(endpoint("::1", 0, .ipv6).localSocketAddress == nil)
        #expect(endpoint("127.0.0.1@host", port, .ipv4).localSocketAddress == nil)
    }

    @Test func redirect_isRecognizedWithoutFollowingLocation() async throws {
        // Redirect back to the listener. Following the redirect would produce
        // a loop and fail the probe, without ever contacting another server.
        let (listener, port) = try await serve(status: "302 Found\r\nLocation: /again")
        defer { listener.cancel() }
        let url = await DefaultHTTPProbe().probe(port: port, preferredScheme: .http)
        #expect(url?.absoluteString == "http://127.0.0.1:\(port)")
    }

    private func endpoint(_ address: String, _ port: Int, _ version: IPVersion) -> ListeningEndpoint {
        ListeningEndpoint(processID: 123, processName: "fixture", address: address, port: port, ipVersion: version)
    }

    private func serve(ipv6: Bool = false, status: String = "204 No Content") async throws -> (NWListener, Int) {
        let parameters = NWParameters.tcp
        let host: NWEndpoint.Host = ipv6 ? .ipv6(.loopback) : .ipv4(.loopback)
        parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "PortDeckTests.HTTP")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { _, _, _, _ in
                let response = Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\n\r\n".utf8)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        return (listener, try await start(listener, queue: queue))
    }

    private func start(_ listener: NWListener, queue: DispatchQueue) async throws -> Int {
        try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    guard let port = listener.port else {
                        continuation.resume(throwing: ProbeTestError.missingPort)
                        return
                    }
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: Int(port.rawValue))
                case .failed(let error):
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: error)
                default:
                    break
                }
            }
            listener.start(queue: queue)
        }
    }
}

private enum ProbeTestError: Error {
    case missingPort
}
