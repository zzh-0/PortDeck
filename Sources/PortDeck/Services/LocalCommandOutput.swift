import Darwin
import Foundation

/// Bounded capture for short-lived tools. Keep diagnostics out of machine-readable output.
struct LocalCommandOutput {
    let status: Int32
    let stdout: Data
    let stderr: Data

    static func run(
        executableURL: URL,
        arguments: [String],
        timeout: Duration = .seconds(3)
    ) async throws -> LocalCommandOutput {
        try Task.checkCancellation()
        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors

        let readers = [output, errors].map { $0.fileHandleForReading }
        defer { for reader in readers { try? reader.close() } }
        for reader in readers {
            let fd = reader.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) != -1 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        let command = executableURL.lastPathComponent
        let deadline = ContinuousClock.now + timeout
        try process.run()
        defer { if process.isRunning { process.terminate() } }

        // Alternate nonblocking reads so a full stderr never stalls stdout (or vice versa).
        // Require both EOFs and process exit, checking the deadline even under sustained output.
        var streams = [Data(), Data()]
        var ended = [false, false]
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var remaining = 8 * 1_024 * 1_024
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline else { throw Failure.timeout(command) }
            var received = false
            for i in readers.indices where !ended[i] {
                let count = Darwin.read(readers[i].fileDescriptor, &buffer, buffer.count)
                if count > 0 {
                    guard count <= remaining else { throw Failure.outputLimit(command) }
                    remaining -= count
                    streams[i].append(buffer, count: count)
                    received = true
                } else if count == 0 {
                    ended[i] = true
                } else if errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            if ended[0], ended[1], !process.isRunning { break }
            if !received { try await Task.sleep(for: .milliseconds(8)) }
        }
        guard process.terminationReason == .exit else { throw Failure.interrupted(command) }
        return LocalCommandOutput(status: process.terminationStatus, stdout: streams[0], stderr: streams[1])
    }

    enum Failure: LocalizedError, Equatable {
        case timeout(String)
        case outputLimit(String)
        case interrupted(String)

        var errorDescription: String? {
            switch self {
            case .timeout(let command): "\(command) 执行超时"
            case .outputLimit(let command): "\(command) 输出超过 8 MiB，无法获取完整结果"
            case .interrupted(let command): "\(command) 异常退出"
            }
        }
    }
}
