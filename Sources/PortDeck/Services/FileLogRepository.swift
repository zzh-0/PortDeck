import Foundation

final class FileLogRepository: LogRepository, @unchecked Sendable {
    private let rootURL: URL
    private let maximumRunsPerService: Int
    private let maximumBytesPerRun: Int
    private let lock = NSLock()

    init(
        rootURL: URL? = nil,
        maximumRunsPerService: Int = 30,
        maximumBytesPerRun: Int = 5 * 1_024 * 1_024
    ) {
        if let rootURL {
            self.rootURL = rootURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.rootURL = base.appendingPathComponent("PortDeck/Logs", isDirectory: true)
        }
        self.maximumRunsPerService = maximumRunsPerService
        self.maximumBytesPerRun = maximumBytesPerRun
    }

    func loadRuns(serviceID: UUID) throws -> [ServiceLogRun] {
        try locked {
            var runs = try readIndex(serviceID: serviceID)
            var recovered = false
            for index in runs.indices where runs[index].outcome == .running {
                runs[index].outcome = .interrupted
                runs[index].endedAt = Date()
                recovered = true
            }
            if recovered {
                try writeIndex(runs, serviceID: serviceID)
            }
            return sorted(runs)
        }
    }

    func beginRun(serviceID: UUID, command: String, startedAt: Date = Date()) throws -> ServiceLogRun {
        try locked {
            try ensureDirectory(serviceID: serviceID)
            let run = ServiceLogRun(
                id: UUID(),
                serviceID: serviceID,
                startedAt: startedAt,
                endedAt: nil,
                exitCode: nil,
                outcome: .running,
                command: command
            )
            try Data().write(to: logURL(serviceID: serviceID, runID: run.id), options: .atomic)

            var runs = try readIndex(serviceID: serviceID)
            runs.append(run)
            runs = try prune(sorted(runs), serviceID: serviceID)
            try writeIndex(runs, serviceID: serviceID)
            return run
        }
    }

    func append(_ text: String, serviceID: UUID, runID: UUID) throws {
        try locked {
            let url = logURL(serviceID: serviceID, runID: runID)
            guard FileManager.default.fileExists(atPath: url.path) else { return }
            let currentSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard currentSize < maximumBytesPerRun else { return }

            let data = Data(text.utf8)
            let remaining = maximumBytesPerRun - currentSize
            let didTruncate = data.count > remaining
            let writableData = didTruncate ? data.prefix(remaining) : data[...]
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: writableData)
            if didTruncate {
                let marker = Data("\n[PortDeck] 此次运行日志已达到 5 MB 上限。\n".utf8)
                try handle.write(contentsOf: marker)
            }
            try handle.close()
        }
    }

    func finishRun(
        serviceID: UUID,
        runID: UUID,
        outcome: LogRunOutcome,
        exitCode: Int32?,
        endedAt: Date = Date()
    ) throws -> ServiceLogRun? {
        try locked {
            var runs = try readIndex(serviceID: serviceID)
            guard let index = runs.firstIndex(where: { $0.id == runID }) else { return nil }
            runs[index].endedAt = endedAt
            runs[index].exitCode = exitCode
            runs[index].outcome = outcome
            try writeIndex(runs, serviceID: serviceID)
            return runs[index]
        }
    }

    func content(serviceID: UUID, runID: UUID) throws -> String {
        try locked {
            let data = try Data(contentsOf: logURL(serviceID: serviceID, runID: runID))
            return String(decoding: data, as: UTF8.self)
        }
    }

    func clearRuns(serviceID: UUID, keeping runID: UUID?) throws -> [ServiceLogRun] {
        try locked {
            let runs = try readIndex(serviceID: serviceID)
            let kept = runs.filter { $0.id == runID }
            for run in runs where run.id != runID {
                try? FileManager.default.removeItem(at: logURL(serviceID: serviceID, runID: run.id))
            }
            if kept.isEmpty {
                try? FileManager.default.removeItem(at: serviceDirectory(serviceID))
            } else {
                try writeIndex(kept, serviceID: serviceID)
            }
            return kept
        }
    }

    func directoryURL(serviceID: UUID) throws -> URL {
        try locked {
            try ensureDirectory(serviceID: serviceID)
            return serviceDirectory(serviceID)
        }
    }

    private func locked<T>(_ operation: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try operation()
    }

    private func sorted(_ runs: [ServiceLogRun]) -> [ServiceLogRun] {
        runs.sorted { $0.startedAt > $1.startedAt }
    }

    private func prune(_ runs: [ServiceLogRun], serviceID: UUID) throws -> [ServiceLogRun] {
        guard runs.count > maximumRunsPerService else { return runs }
        let kept = Array(runs.prefix(maximumRunsPerService))
        for run in runs.dropFirst(maximumRunsPerService) {
            try? FileManager.default.removeItem(at: logURL(serviceID: serviceID, runID: run.id))
        }
        return kept
    }

    private func readIndex(serviceID: UUID) throws -> [ServiceLogRun] {
        let url = indexURL(serviceID)
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([ServiceLogRun].self, from: Data(contentsOf: url))
    }

    private func writeIndex(_ runs: [ServiceLogRun], serviceID: UUID) throws {
        try ensureDirectory(serviceID: serviceID)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(sorted(runs)).write(to: indexURL(serviceID), options: .atomic)
    }

    private func ensureDirectory(serviceID: UUID) throws {
        try FileManager.default.createDirectory(
            at: serviceDirectory(serviceID),
            withIntermediateDirectories: true
        )
    }

    private func serviceDirectory(_ serviceID: UUID) -> URL {
        rootURL.appendingPathComponent(serviceID.uuidString, isDirectory: true)
    }

    private func indexURL(_ serviceID: UUID) -> URL {
        serviceDirectory(serviceID).appendingPathComponent("index.json")
    }

    private func logURL(serviceID: UUID, runID: UUID) -> URL {
        serviceDirectory(serviceID).appendingPathComponent("\(runID.uuidString).log")
    }
}
