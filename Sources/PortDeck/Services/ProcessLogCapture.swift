import Darwin
import Foundation

/// An internal mode of the app executable. The relay owns the service's pipe so
/// closing the GUI never closes stdout underneath a service kept running.
enum ProcessLogCapture {
    private final class EntryCheck: @unchecked Sendable {
        let lock = NSLock()
        var checked = false
    }
    private static let entryCheck = EntryCheck()
    static var hasCheckedEntrypoint: Bool { entryCheck.lock.withLock { entryCheck.checked } }
    static let argument = "--portdeck-log-relay"
    static let maximumBytes = 5 * 1_024 * 1_024
    static let truncationMarker = Data("\n[PortDeck: 本次运行的输出已达到临时采集上限，后续输出不再采集。]\n".utf8)

    struct Identity: Codable, Equatable, Sendable {
        let processID: Int32
        let seconds: UInt64
        let microseconds: UInt64

        static func read(_ pid: Int32) -> Identity? {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_uid == geteuid(), info.pbi_status != SZOMB else { return nil }
            return Identity(processID: pid, seconds: info.pbi_start_tvsec, microseconds: info.pbi_start_tvusec)
        }

        var isCurrent: Bool { Self.read(processID) == self }
    }

    struct Configuration: Codable {
        let executable: String
        let arguments: [String]
        let workingDirectory: String
        let parent: Identity
        let maximumBytes: Int
    }

    struct Started: Codable {
        let processID: Int32?
        let identity: Identity?
        let error: String?
    }

    /// Must be called at the start of the app initializer, before stores or UI.
    static func runIfRequested() {
        entryCheck.lock.withLock { entryCheck.checked = true }
        guard CommandLine.arguments.dropFirst().first == argument else { return }
        guard CommandLine.arguments.count == 3 else { Darwin.exit(64) }
        do {
            try run(directory: URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true))
            Darwin.exit(0)
        } catch {
            Darwin.exit(70)
        }
    }

    static func write<T: Encodable>(_ value: T, named name: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(name)
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    static func read<T: Decodable>(_ type: T.Type, named name: String, in directory: URL) -> T? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private static func run(directory: URL) throws {
        let configurationURL = directory.appendingPathComponent("configuration.json")
        let configuration = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: configurationURL))
        try FileManager.default.removeItem(at: configurationURL)
        guard configuration.parent.isCurrent else {
            try? FileManager.default.removeItem(at: directory)
            return
        }
        let spoolURL = directory.appendingPathComponent("output")
        FileManager.default.createFile(atPath: spoolURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let spool = try FileHandle(forWritingTo: spoolURL)
        defer { try? spool.close() }
        try write(true, named: "ready.json", in: directory)
        let deadline = Date().addingTimeInterval(5)
        while read(Bool.self, named: "go.json", in: directory) != true {
            guard configuration.parent.isCurrent, Date() < deadline else {
                try? FileManager.default.removeItem(at: directory)
                return
            }
            Thread.sleep(forTimeInterval: 0.01)
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: configuration.executable)
        process.arguments = configuration.arguments
        process.currentDirectoryURL = URL(fileURLWithPath: configuration.workingDirectory, isDirectory: true)
        process.environment = ProcessInfo.processInfo.environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            try write(Started(processID: nil, identity: nil, error: error.localizedDescription), named: "started.json", in: directory)
            return
        }
        // Foundation normally closes its copy after launch; explicitly release it
        // so EOF means every service writer has closed its descriptor.
        try? pipe.fileHandleForWriting.close()
        try write(Started(processID: process.processIdentifier, identity: Identity.read(process.processIdentifier), error: nil), named: "started.json", in: directory)

        let descriptor = pipe.fileHandleForReading.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 65_536)
        var bytesWritten = 0
        var truncated = false
        var parentPresent = true
        var completed = false
        var eof = false
        let limit = max(0, min(configuration.maximumBytes, maximumBytes))
        while !eof || process.isRunning {
            if parentPresent && !configuration.parent.isCurrent {
                parentPresent = false
                try? spool.close()
                try? FileManager.default.removeItem(at: directory)
            }
            var descriptorState = pollfd(fd: descriptor, events: Int16(POLLIN | POLLHUP), revents: 0)
            if eof { Thread.sleep(forTimeInterval: 0.1) } else { _ = poll(&descriptorState, 1, 100) }
            var rootExitedBeforeDrain = !completed && !process.isRunning
            var finalBytesRemaining = rootExitedBeforeDrain ? availableBytes(descriptor) : nil
            var reads = 0
            while !eof && reads < 256 {
                if finalBytesRemaining == 0 { break }
                reads += 1
                let requested = min(buffer.count, finalBytesRemaining ?? buffer.count)
                let count = Darwin.read(descriptor, &buffer, requested)
                if count == 0 { eof = true; break }
                if count < 0 {
                    if errno == EINTR { continue }
                    if errno != EAGAIN && errno != EWOULDBLOCK { eof = true }
                    // If exit happened after the previous read, re-read once:
                    // its final write may have raced that EAGAIN.
                    if !eof && rootExitedBeforeDrain { finalBytesRemaining = 0 }
                    if !eof && !rootExitedBeforeDrain && !process.isRunning {
                        rootExitedBeforeDrain = true
                        finalBytesRemaining = availableBytes(descriptor)
                        continue
                    }
                    break
                }
                if finalBytesRemaining != nil { finalBytesRemaining = max(0, (finalBytesRemaining ?? 0) - count) }
                if parentPresent && !completed && !truncated {
                    let accepted = min(count, max(0, limit - bytesWritten))
                    do {
                        if accepted > 0 {
                            try spool.write(contentsOf: Data(buffer.prefix(accepted)))
                            bytesWritten += accepted
                        }
                        if accepted < count {
                            try spool.write(contentsOf: truncationMarker)
                            truncated = true
                        }
                    } catch {
                        // A full/unavailable disk must never close the service pipe.
                        truncated = true
                        try? spool.close()
                        try? write(true, named: "capture-error.json", in: directory)
                    }
                }
                // Sustained output must still notice parent loss and cap usage.
                if parentPresent && !configuration.parent.isCurrent {
                    parentPresent = false
                    try? spool.close()
                    try? FileManager.default.removeItem(at: directory)
                }
            }
            if (eof || (rootExitedBeforeDrain && finalBytesRemaining == 0)) && !process.isRunning && !completed {
                process.waitUntilExit()
                // All bytes already written by the root have been drained above.
                // Descendants may retain stdout: continue discarding their output
                // without delaying the root's termination event indefinitely.
                completed = true
                try? spool.close()
                if parentPresent {
                    try write(process.terminationStatus, named: "done.json", in: directory)
                }
            }
        }
        process.waitUntilExit()
        if !completed && parentPresent {
            try? spool.close()
            try write(process.terminationStatus, named: "done.json", in: directory)
        }
        try? pipe.fileHandleForReading.close()
    }

    private static func availableBytes(_ descriptor: Int32) -> Int {
        var count: Int32 = 0
        // FIONREAD = _IOR('f', 127, int). Swift cannot import this C macro.
        let request = UInt(0x40000000 | (MemoryLayout<Int32>.size << 16) | (0x66 << 8) | 127)
        guard ioctl(descriptor, request, &count) == 0 else { return 65_536 }
        return max(0, Int(count))
    }
}

/// Keeps partial code points between reads; malformed input is still displayed
/// with replacement characters, but valid UTF-8 split at a chunk boundary is not.
struct ProcessOutputDecoder {
    private var pending = Data()

    mutating func decode(_ data: Data, final: Bool = false) -> String {
        pending.append(data)
        var count = pending.count
        if !final && count > 0 {
            let bytes = Array(pending.suffix(4))
            var continuationCount = 0
            for byte in bytes.reversed() {
                if byte & 0xC0 == 0x80 { continuationCount += 1; continue }
                let expected: Int
                switch byte {
                case 0xC2...0xDF: expected = 2
                case 0xE0...0xEF: expected = 3
                case 0xF0...0xF4: expected = 4
                default: expected = 1
                }
                if expected > continuationCount + 1 { count -= continuationCount + 1 }
                break
            }
        }
        let result = String(decoding: pending.prefix(count), as: UTF8.self)
        pending.removeFirst(count)
        return result
    }
}
