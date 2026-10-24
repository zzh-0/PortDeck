import Foundation
import Testing
@testable import PortDeck

@Suite struct SidebarDisplayTests {
    private func endpoint(_ pid: Int32, _ port: Int, _ name: String, serviceID: UUID? = nil) -> ListeningEndpoint {
        ListeningEndpoint(processID: pid, processName: name, address: "127.0.0.1", port: port, ipVersion: .ipv4, managedServiceID: serviceID)
    }

    private var fixtures: [ListeningEndpoint] {
        [endpoint(10, 11434, "Ollama"), endpoint(10, 9999, "node"),
         endpoint(20, 5010, "LM Studio"), endpoint(30, 5432, "com.docker.backend"),
         endpoint(30, 9000, "node"), endpoint(40, 3000, "node"),
         endpoint(60, 11435, "ollama runner")]
    }

    @Test @MainActor func missingPreferences_defaultModelsHiddenAndDockerVisible() throws {
        let suite = "PortDeck.SidebarDefaultsTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SidebarDisplayPreferences(defaults: defaults)
        #expect(!preferences.showOllama)
        #expect(!preferences.showLMStudio)
        #expect(preferences.showDocker)
        #expect(preferences.visibility == SidebarToolVisibility())
    }

    @Test @MainActor func displayToggles_persistBothDirectionsAcrossNewPreferenceInstances() throws {
        let suite = "PortDeck.SidebarPersistenceTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = SidebarDisplayPreferences(defaults: defaults)
        preferences.showOllama = true
        preferences.showLMStudio = true
        preferences.showDocker = false
        let reloaded = SidebarDisplayPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(reloaded.visibility == SidebarToolVisibility(showOllama: true, showLMStudio: true, showDocker: false))
        reloaded.showOllama = false
        reloaded.showLMStudio = false
        reloaded.showDocker = true
        let reopened = SidebarDisplayPreferences(defaults: try #require(UserDefaults(suiteName: suite)))
        #expect(reopened.visibility == SidebarToolVisibility())
        #expect(defaults.object(forKey: PortDeckDefaults.showOllama) as? Bool == false)
        #expect(defaults.object(forKey: PortDeckDefaults.showLMStudio) as? Bool == false)
        #expect(defaults.object(forKey: PortDeckDefaults.showDocker) as? Bool == true)
    }

    @Test func visibility_hidesEntireProcessIncludingOtherPortsAndKeepsSavedServiceSelection() {
        let serviceID = UUID()
        let index = ServiceListIndex(endpoints: fixtures + [endpoint(50, 11434, "Ollama", serviceID: serviceID)])
        #expect(index.displayedProcessGroups(using: SidebarToolVisibility()).map(\.id) == [40, 30])
        let none = SidebarToolVisibility(showDocker: false)
        #expect(index.displayedProcessGroups(using: none).map(\.id) == [40])
        #expect(index.visibleSelection(.service(serviceID), using: none) == .service(serviceID))
        #expect(index.visibleSelection(.endpoint(endpoint(50, 11434, "Ollama", serviceID: serviceID).id), using: none) == nil)
        let all = SidebarToolVisibility(showOllama: true, showLMStudio: true)
        #expect(index.displayedProcessGroups(using: all).count == 5)
        #expect(index.endpoints.count == fixtures.count + 1)
    }

    @Test func hiddenSelection_cannotLeakThroughRetainedRowsOrDetails() {
        let index = ServiceListIndex(endpoints: fixtures)
        let none = SidebarToolVisibility(showDocker: false)
        for item in fixtures.filter({ $0.processID != 40 }) {
            let selection = SidebarSelection.endpoint(item.id)
            #expect(index.visibleSelection(selection, using: none) == nil)
            #expect(index.retainedProcessGroup(for: selection, outside: [], using: none) == nil)
        }
        #expect(index.visibleSelection(.lmStudio, using: none) == nil)
        #expect(index.visibleSelection(.dockerContainer("sample"), using: none) == nil)
        let ordinary = SidebarSelection.endpoint(endpoint(40, 3000, "node").id)
        #expect(index.visibleSelection(ordinary, using: none) == ordinary)
        #expect(index.retainedProcessGroup(for: ordinary, outside: [], using: none)?.id == 40)
        let enabled = SidebarToolVisibility(showLMStudio: true)
        let lmStudio = SidebarSelection.endpoint(endpoint(20, 5010, "LM Studio").id)
        #expect(index.retainedProcessGroup(for: lmStudio, outside: [], using: enabled)?.id == 20)
        #expect(index.visibleSelection(.lmStudio, using: enabled) == .lmStudio)
    }

    @Test func searchAndStatusFilters_applyOnlyAfterVisibilityAndExcludeHiddenContainerCounts() {
        let index = ServiceListIndex(endpoints: fixtures)
        let states: [UUID: ServiceRuntimeState] = [UUID(): .runningExternally(pid: 10), UUID(): .pausedExternally(pid: 20)]
        let hidden = SidebarToolVisibility()
        let enabled = SidebarToolVisibility(showOllama: true, showLMStudio: true)
        #expect(index.filteredProcessGroups(using: hidden, query: "ollama", filter: .all, runtimeStates: states).isEmpty)
        #expect(index.filteredProcessGroups(using: hidden, query: "9999", filter: .external, runtimeStates: states).isEmpty)
        #expect(index.filteredProcessGroups(using: enabled, query: "ollama", filter: .running, runtimeStates: states).map(\.id) == [10])
        #expect(index.filteredProcessGroups(using: enabled, query: "5010", filter: .paused, runtimeStates: states).map(\.id) == [20])
        #expect(index.filteredProcessGroups(using: hidden, query: "5010", filter: .paused, runtimeStates: states).isEmpty)
        #expect(index.filteredProcessGroups(using: hidden, query: "node :3000", filter: .external, runtimeStates: states).map(\.id) == [40])
        let container = DockerContainer(id: "sample", name: "postgres", image: "postgres:17", state: "running", status: "Up", ports: [DockerPortMapping(hostAddress: "127.0.0.1", hostPort: 5432, containerPort: 5432, transport: "tcp")])
        #expect(ServiceListIndex.filteredContainers([container], using: hidden, query: "5432", filter: .running).count == 1)
        #expect(ServiceListIndex.filteredContainers([container], using: SidebarToolVisibility(showDocker: false), query: "", filter: .all).isEmpty)
    }

    @Test func mixedToolProcess_requiresAllMatchingDisplaySwitches() {
        let index = ServiceListIndex(endpoints: [endpoint(10, 11434, "Ollama"), endpoint(10, 1234, "helper")])
        #expect(index.displayedProcessGroups(using: SidebarToolVisibility(showOllama: true)).isEmpty)
        #expect(index.displayedProcessGroups(using: SidebarToolVisibility(showLMStudio: true)).isEmpty)
        #expect(index.displayedProcessGroups(using: SidebarToolVisibility(showOllama: true, showLMStudio: true)).count == 1)
    }
}
