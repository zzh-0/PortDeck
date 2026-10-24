import Foundation

struct JSONServiceRepository: ServiceRepository, ServiceProcessRecordPersisting {
    let fileURL: URL

    init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.fileURL = base.appendingPathComponent("PortDeck/services.json")
        }
    }

    func load() throws -> [ManagedService] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let data = try Data(contentsOf: fileURL)
        return try JSONDecoder().decode([ManagedService].self, from: data)
    }

    func save(_ services: [ManagedService]) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(services)
        try data.write(to: fileURL, options: .atomic)
    }

    private var processRecordsURL: URL {
        fileURL.deletingLastPathComponent().appendingPathComponent("running-processes.json")
    }

    func loadProcessRecords() throws -> [ServiceProcessRecord] {
        guard FileManager.default.fileExists(atPath: processRecordsURL.path) else { return [] }
        return try JSONDecoder().decode([ServiceProcessRecord].self, from: Data(contentsOf: processRecordsURL))
    }

    func saveProcessRecords(_ records: [ServiceProcessRecord]) throws {
        try FileManager.default.createDirectory(at: processRecordsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(records).write(to: processRecordsURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: processRecordsURL.path)
    }
}
