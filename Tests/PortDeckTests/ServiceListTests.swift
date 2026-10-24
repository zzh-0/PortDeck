import Foundation
import Testing
@testable import PortDeck

@Suite struct ServiceListTests {
    private func endpoint(_ pid: Int32 = 321, port: Int = 3000, address: String = "127.0.0.1", name: String = "node", serviceID: UUID? = nil) -> ListeningEndpoint {
        ListeningEndpoint(processID: pid, processName: name, address: address, port: port, ipVersion: address == "::1" ? .ipv6 : .ipv4, managedServiceID: serviceID)
    }

    @Test func serviceSearch_matchesNameExecutablePortPIDAndRelatedProcess() {
        let service = ManagedService(name: "项目预览", workingDirectory: "/tmp", executable: "/usr/bin/npm", expectedPort: 3000)
        let index = ServiceListIndex(endpoints: [endpoint(port: 3001, name: "Node Helper")])
        let state = ServiceRuntimeState.runningExternally(pid: 321)
        for query in ["项目", "NPM", ":3000", "321", "helper 3001", "网页"] {
            #expect(index.matches(query, service: service, state: state, group: "网页"))
        }
        #expect(!index.matches("helper 8080", service: service, state: state))
        #expect(index.matches("321", service: service, state: .running(pid: 321)))
        #expect(index.matches(" \n", service: service, state: .stopped))
    }

    @Test func filters_keepPausedSeparateFromRunningAndStopped() {
        let paused = ServiceRuntimeState.pausedExternally(pid: 321)
        #expect(ServiceListFilter.all.includes(paused))
        #expect(ServiceListFilter.paused.includes(paused))
        #expect(!ServiceListFilter.running.includes(paused))
        #expect(!ServiceListFilter.external.includes(paused))
        #expect(!ServiceListFilter.stopped.includes(paused))
        #expect(ServiceListFilter.running.includes(.runningExternally(pid: 321)))
        #expect(ServiceListFilter.external.includes(.runningExternally(pid: 321)))
        #expect(!ServiceListFilter.external.includes(.running(pid: 321)))
        #expect(ServiceListFilter.stopped.includes(.failed("exit")))
        #expect(!ServiceListFilter.stopped.includes(.starting))
        #expect(!ServiceListFilter.stopped.includes(.stopping))
    }

    @Test func processGrouping_mergesAddressesAndPortsButKeepsDistinctProcesses() throws {
        let managed = UUID()
        let first = endpoint(address: "::1")
        let endpoints = [endpoint(900, port: 3000), endpoint(port: 3001), first, endpoint(), endpoint(800, serviceID: managed)]
        let groups = ServiceListIndex(endpoints: endpoints).processGroups
        #expect(groups.count == 2)
        let group = try #require(groups.first(where: { $0.processID == 321 }))
        #expect(group.ports == [3000, 3001])
        #expect(group.endpoints.count == 3)
        #expect(group.representative(preserving: .endpoint(first.id)) == first)
        #expect(groups.map(\.id) == ServiceListIndex(endpoints: endpoints.reversed()).processGroups.map(\.id))
    }

    @Test func selectionRefresh_retainsProcessWhenSelectedAddressDisappears() {
        let old = endpoint(address: "::1")
        let replacement = endpoint(port: 3001)
        #expect(ServiceListIndex.reconcile(.endpoint(old.id), old: [old], new: [replacement]) == .endpoint(replacement.id))
        #expect(ServiceListIndex.reconcile(.endpoint(old.id), old: [old], new: []) == .endpoint(old.id))
        #expect(ServiceListIndex.reconcile(.endpoint(old.id), old: [old], new: [endpoint(name: "python")]) == .endpoint(old.id))
        let service = SidebarSelection.service(UUID())
        #expect(ServiceListIndex.reconcile(service, old: [old], new: []) == service)
    }

    @Test func specialGroups_preferIntegrationPortsAndAvoidDuplicateCategories() throws {
        let endpoints = [endpoint(port: 9000, name: "Ollama"), endpoint(port: 11434, name: "Ollama"),
                         endpoint(400, port: 1234, name: "LM Studio"), endpoint(400, port: 5000, name: "LM Studio")]
        let groups = ServiceListIndex(endpoints: endpoints).processGroups
        let ollama = try #require(groups.first(where: { $0.isOllama }))
        let lmStudio = try #require(groups.first(where: { $0.isLMStudio }))
        #expect(ollama.representative.port == 11434)
        #expect(lmStudio.representative.port == 1234)
        #expect(!ollama.isLMStudio)
        #expect(ollama.ports == [9000, 11434])
    }

    @Test @MainActor func preferences_roundTripInIndependentDefaultsWithoutRuntimeData() throws {
        let suite = "PortDeck.ServiceListTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let preferences = ServiceListPreferences(defaults: defaults)
        preferences.setGroup("  网页 \n", for: id)
        let reloaded = ServiceListPreferences(defaults: defaults)
        #expect(reloaded.group(for: id) == "网页")
        let data = try #require(defaults.data(forKey: ServiceListPreferences.storageKey))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["groups"])
        reloaded.setGroup("  ", for: id)
        #expect(reloaded.group(for: id) == nil)
    }

    @Test @MainActor func legacyPreferences_ignoreFavoritesAndKeepExistingGroupsOnSave() throws {
        struct LegacySnapshot: Encodable {
            var favorites: Set<UUID>
            var groups: [UUID: String]
        }
        let suite = "PortDeck.LegacyServiceListTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = UUID(), second = UUID()
        let legacy = LegacySnapshot(favorites: [first], groups: [first: "开发", second: "模型"])
        defaults.set(try JSONEncoder().encode(legacy), forKey: ServiceListPreferences.storageKey)
        let preferences = ServiceListPreferences(defaults: defaults)
        #expect(preferences.group(for: first) == "开发")
        #expect(preferences.group(for: second) == "模型")
        preferences.setGroup("网页", for: first)
        let saved = try #require(defaults.data(forKey: ServiceListPreferences.storageKey))
        let object = try #require(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        #expect(Set(object.keys) == ["groups"])
        let reloaded = ServiceListPreferences(defaults: defaults)
        #expect(reloaded.group(for: first) == "网页")
        #expect(reloaded.group(for: second) == "模型")
    }
}
