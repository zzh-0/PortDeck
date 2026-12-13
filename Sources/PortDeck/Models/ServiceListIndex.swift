import Foundation

struct SidebarToolVisibility: Equatable {
    var showOllama: Bool = false
    var showLMStudio: Bool = false
    var showDocker: Bool = true

    func includes(_ group: EndpointProcessGroup) -> Bool {
        // Apply all matching switches to a whole process, including its other ports.
        if !showOllama && group.isOllama { return false }
        if !showLMStudio && group.endpoints.contains(where: \.isLMStudio) { return false }
        if !showDocker && group.isDocker { return false }
        return true
    }
}

enum ServiceListFilter: String, CaseIterable, Identifiable {
    case all, running, external, paused, stopped

    var id: Self { self }
    var label: String {
        switch self {
        case .all: "全部状态"
        case .running: "运行中"
        case .external: "外部运行"
        case .paused: "已暂停"
        case .stopped: "已停止 / 失败"
        }
    }

    func includes(_ state: ServiceRuntimeState) -> Bool {
        switch self {
        case .all: true
        case .running: state.isRunning
        case .external: state.externalProcessID != nil && state.isRunning
        case .paused: state.isPaused
        case .stopped: !state.isActive
        }
    }

    func includes(_ container: DockerContainer) -> Bool {
        switch self {
        case .all: true
        case .running: container.isRunning
        case .paused: container.state == "paused"
        case .stopped: !container.isRunning && container.state != "paused"
        case .external: false
        }
    }
}

struct EndpointProcessGroup: Identifiable {
    let processID: Int32
    let endpoints: [ListeningEndpoint]
    var id: Int32 { processID }
    var ports: [Int] { Array(Set(endpoints.map(\.port))).sorted() }
    var representative: ListeningEndpoint {
        endpoints.first(where: { $0.port == 11434 })
            ?? endpoints.first(where: { $0.port == 1234 })
            ?? endpoints[0]
    }
    var isOllama: Bool {
        endpoints.contains { $0.port == 11434 || $0.processName.localizedCaseInsensitiveContains("ollama") }
    }
    var isLMStudio: Bool { !isOllama && endpoints.contains(where: \.isLMStudio) }
    var isDocker: Bool {
        endpoints.contains {
            let name = $0.processName.lowercased()
            return name == "docker" || name.hasPrefix("com.docker")
                || name.hasPrefix("docker-proxy") || name.hasPrefix("vpnkit")
        }
    }

    func representative(preserving selection: SidebarSelection?) -> ListeningEndpoint {
        if case .endpoint(let id) = selection, let selected = endpoints.first(where: { $0.id == id }) {
            return selected
        }
        return representative
    }
}

struct ServiceListIndex {
    let endpoints: [ListeningEndpoint]

    let processGroups: [EndpointProcessGroup]

    init(endpoints: [ListeningEndpoint]) {
        self.endpoints = endpoints
        processGroups = Dictionary(grouping: endpoints.filter { $0.managedServiceID == nil }, by: \.processID)
            .map { pid, endpoints in
                EndpointProcessGroup(processID: pid, endpoints: endpoints.sorted {
                    if $0.port != $1.port { return $0.port < $1.port }
                    return $0.id < $1.id
                })
            }
            .sorted {
                if $0.endpoints[0].port != $1.endpoints[0].port { return $0.endpoints[0].port < $1.endpoints[0].port }
                return $0.processID < $1.processID
            }
    }

    func displayedProcessGroups(using visibility: SidebarToolVisibility) -> [EndpointProcessGroup] {
        processGroups.filter(visibility.includes)
    }

    func filteredProcessGroups(
        using visibility: SidebarToolVisibility,
        query: String,
        filter: ServiceListFilter,
        runtimeStates: [UUID: ServiceRuntimeState]
    ) -> [EndpointProcessGroup] {
        var statesByPID: [Int32: [ServiceRuntimeState]] = [:]
        for state in runtimeStates.values {
            if let pid = state.externalProcessID { statesByPID[pid, default: []].append(state) }
        }
        return displayedProcessGroups(using: visibility).filter { group in
            // A socket alone cannot establish whether an unassociated process is paused.
            let states = statesByPID[group.processID] ?? []
            let included = filter == .all || (states.isEmpty ? filter == .external : states.contains(where: filter.includes))
            return included && Self.matches(query, fields: group.endpoints.flatMap(Self.searchFields))
        }
    }

    func retainedProcessGroup(
        for selection: SidebarSelection?,
        outside filteredGroups: [EndpointProcessGroup],
        using visibility: SidebarToolVisibility
    ) -> EndpointProcessGroup? {
        guard case .endpoint(let id) = selection,
              let group = displayedProcessGroups(using: visibility).first(where: { $0.endpoints.contains { $0.id == id } }),
              !filteredGroups.contains(where: { $0.id == group.id }) else { return nil }
        return group
    }

    static func filteredContainers(
        _ containers: [DockerContainer],
        using visibility: SidebarToolVisibility,
        query: String,
        filter: ServiceListFilter
    ) -> [DockerContainer] {
        guard visibility.showDocker else { return [] }
        return containers.filter {
            filter.includes($0) && matches(query, fields: [$0.name, $0.image, $0.id] + $0.ports.map { ":\($0.hostPort)" })
        }
    }

    func visibleSelection(_ selection: SidebarSelection?, using visibility: SidebarToolVisibility) -> SidebarSelection? {
        switch selection {
        case .endpoint(let id):
            if let endpoint = endpoints.first(where: { $0.id == id }) {
                let process = EndpointProcessGroup(processID: endpoint.processID, endpoints: endpoints.filter { $0.processID == endpoint.processID })
                if !visibility.includes(process) { return nil }
            }
        case .dockerContainer:
            if !visibility.showDocker { return nil }
        case .lmStudio:
            if !visibility.showLMStudio { return nil }
        case .service, nil:
            break
        }
        return selection
    }

    func relatedEndpoints(for service: ManagedService, state: ServiceRuntimeState) -> [ListeningEndpoint] {
        endpoints.filter {
            $0.managedServiceID == service.id
                || (state.externalProcessID != nil && $0.processID == state.externalProcessID)
        }
    }

    func matches(_ query: String, service: ManagedService, state: ServiceRuntimeState, group: String? = nil) -> Bool {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        var fields = [service.name, service.executable, service.workingDirectory, group ?? ""]
        if let port = service.expectedPort { fields.append(":\(port)") }
        if case .running(let pid) = state { fields.append("PID \(pid)") }
        if let pid = state.externalProcessID { fields.append("PID \(pid)") }
        fields += relatedEndpoints(for: service, state: state).flatMap(Self.searchFields)
        return Self.matches(query, fields: fields)
    }

    static func matches(_ query: String, fields: [String]) -> Bool {
        let tokens = query.split(whereSeparator: \.isWhitespace)
        return tokens.allSatisfy { token in
            fields.contains { $0.range(of: String(token), options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
    }

    static func searchFields(_ endpoint: ListeningEndpoint) -> [String] {
        [endpoint.processName, "PID \(endpoint.processID)", ":\(endpoint.port)", endpoint.address,
         endpoint.port == 11434 ? "Ollama" : (endpoint.isLMStudio ? "LM Studio" : "")]
    }

    /// Preserve an endpoint selection if a refresh removes one address but keeps its process.
    static func reconcile(_ selection: SidebarSelection?, old: [ListeningEndpoint], new: [ListeningEndpoint]) -> SidebarSelection? {
        guard case .endpoint(let id) = selection,
              !new.contains(where: { $0.id == id }),
              let previous = old.first(where: { $0.id == id }),
              let replacement = new.filter({
                  $0.processID == previous.processID && $0.processName == previous.processName
              }).sorted(by: { $0.id < $1.id }).first else { return selection }
        return .endpoint(replacement.id)
    }
}
