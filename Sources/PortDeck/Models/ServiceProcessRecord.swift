import Foundation
import CryptoKit

/// A saved PID is useful only together with its kernel start time and the launch configuration.
/// Environment values are intentionally not duplicated in this recovery file.
struct ServiceProcessRecord: Codable, Equatable, Sendable {
    let serviceID: UUID
    let processID: Int32
    let startSeconds: UInt64
    let startMicroseconds: UInt64
    let workingDirectory: String
    let executable: String
    let arguments: [String]
    let expectedPort: Int?
    let environmentDigest: String

    init(service: ManagedService, identity: ExternalProcessIdentity) {
        serviceID = service.id
        processID = identity.processID
        startSeconds = identity.startSeconds
        startMicroseconds = identity.startMicroseconds
        workingDirectory = service.workingDirectory
        executable = service.executable
        arguments = service.arguments
        expectedPort = service.expectedPort
        environmentDigest = Self.digest(service.environment)
    }

    var identity: ExternalProcessIdentity {
        ExternalProcessIdentity(processID: processID, startSeconds: startSeconds, startMicroseconds: startMicroseconds)
    }

    func matches(configuration service: ManagedService) -> Bool {
        serviceID == service.id && workingDirectory == service.workingDirectory
            && executable == service.executable && arguments == service.arguments
            && expectedPort == service.expectedPort
            && environmentDigest == Self.digest(service.environment)
    }

    private static func digest(_ environment: [String: String]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return SHA256.hash(data: (try? encoder.encode(environment)) ?? Data()).map { String(format: "%02x", $0) }.joined()
    }
}

/// Optional capability; existing service repository adapters remain source compatible.
protocol ServiceProcessRecordPersisting: Sendable {
    func loadProcessRecords() throws -> [ServiceProcessRecord]
    func saveProcessRecords(_ records: [ServiceProcessRecord]) throws
}
