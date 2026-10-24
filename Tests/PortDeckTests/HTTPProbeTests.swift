import Foundation
import Network
import Testing
@testable import PortDeck

@Suite struct HTTPProbeTests {
    @Test func probe_httpListener_returnsLoopbackURL() async throws {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "PortDeckTests.HTTP")
        listener.newConnectionHandler = { connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) { _, _, _, _ in
                let response = Data("HTTP/1.1 204 No Content\r\nContent-Length: 0\r\n\r\n".utf8)
                connection.send(content: response, completion: .contentProcessed { _ in connection.cancel() })
            }
        }

        let port = try await start(listener, queue: queue)
        defer { listener.cancel() }

        let url = await DefaultHTTPProbe().probe(port: port, preferredScheme: .http)

        #expect(url?.absoluteString == "http://127.0.0.1:\(port)")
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
