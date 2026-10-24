import Foundation
import Observation

/// Local presentation preferences; deliberately separate from services.json.
@MainActor
@Observable
final class ServiceListPreferences {
    struct Snapshot: Codable, Equatable {
        // Decoding ignores the retired favorites field in existing snapshots.
        var groups: [UUID: String] = [:]
    }

    static let storageKey = "PortDeck.serviceListPreferences.v1"
    private(set) var snapshot: Snapshot
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        snapshot = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } ?? Snapshot()
    }

    func group(for id: UUID) -> String? { snapshot.groups[id] }
    var groupNames: [String] { Array(Set(snapshot.groups.values)).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    func setGroup(_ name: String, for id: UUID) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        snapshot.groups[id] = trimmed.isEmpty ? nil : trimmed
        save()
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults.set(data, forKey: Self.storageKey)
    }
}
