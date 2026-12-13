import SwiftUI

struct RootView: View {
    @Environment(AppStore.self) private var store
    @State private var selection: SidebarSelection?
    @State private var showingNewService = false
    @State private var searchText = ""
    @State private var filter: ServiceListFilter = .all
    @State private var preferences = ServiceListPreferences()
    private var displayPreferences = SidebarDisplayPreferences()
    @State private var groupingService: ManagedService?
    @FocusState private var searchFocused: Bool

    private var index: ServiceListIndex { store.serviceIndex }
    private var displayedGroups: [EndpointProcessGroup] { index.displayedProcessGroups(using: displayPreferences.visibility) }
    private var effectiveSelection: SidebarSelection? { index.visibleSelection(selection, using: displayPreferences.visibility) }
    private var visibleServices: [ManagedService] {
        let currentIndex = index
        return store.services.filter {
            let state = store.runtimeStates[$0.id] ?? .stopped
            return filter.includes(state)
                && currentIndex.matches(searchText, service: $0, state: state, group: preferences.group(for: $0.id))
        }
    }
    private var visibleGroups: [EndpointProcessGroup] {
        index.filteredProcessGroups(using: displayPreferences.visibility, query: searchText, filter: filter, runtimeStates: store.runtimeStates)
    }
    private var visibleContainers: [DockerContainer] {
        ServiceListIndex.filteredContainers(store.dockerContainers, using: displayPreferences.visibility, query: searchText, filter: filter)
    }
    private var isFiltering: Bool { !searchText.isEmpty || filter != .all }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                sidebarControls
                if let error = store.scanError {
                    VStack(alignment: .leading, spacing: 5) {
                        Label("端口扫描失败", systemImage: "exclamationmark.triangle.fill")
                            .font(.callout.weight(.medium)).foregroundStyle(.orange)
                        Text(store.hasScanned ? "保留上次结果，正在自动重试。" : "正在自动重试。")
                        Text(error).lineLimit(2).help(error).textSelection(.enabled)
                    }
                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 8)
                }
                List(selection: stableSelection) {
                    if let service = hiddenSelectedService {
                        Section("当前选择 · 不符合筛选") { serviceRow(service) }
                    }
                    if let group = hiddenSelectedGroup {
                        Section("当前选择 · 不符合筛选") { processRow(group) }
                    }
                    if let container = hiddenSelectedContainer {
                        Section("当前选择 · 不符合筛选") {
                            DockerContainerSidebarRow(container: container)
                                .tag(SidebarSelection.dockerContainer(container.id))
                        }
                    }
                    ForEach(preferences.groupNames, id: \.self) { name in
                        let services = visibleServices.filter { preferences.group(for: $0.id) == name }
                        if !services.isEmpty {
                            Section(name) { ForEach(services) { serviceRow($0) } }
                        }
                    }
                    Section("我的服务") {
                        ForEach(visibleServices.filter { preferences.group(for: $0.id) == nil }) { serviceRow($0) }
                        if store.services.isEmpty {
                            Text("点击 + 添加常用服务")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if isFiltering && visibleServices.isEmpty && visibleGroups.isEmpty && visibleContainers.isEmpty {
                        Section {
                            Text("没有匹配结果").foregroundStyle(.secondary)
                            Button("清除搜索和筛选", action: clearFilters)
                        }
                    }
                    if displayPreferences.showDocker {
                        Section("Docker 容器") {
                            DockerRuntimeSidebarRow(state: store.dockerRuntimeState, desktopInstalled: store.isDockerDesktopInstalled) {
                                Task { await store.startDockerDesktop() }
                            }
                            ForEach(visibleContainers) { container in
                                DockerContainerSidebarRow(container: container)
                                    .tag(SidebarSelection.dockerContainer(container.id))
                            }
                            if store.dockerRuntimeState == .running && store.dockerContainers.isEmpty {
                                Text("暂无容器").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if displayPreferences.showOllama {
                        Section("Ollama") {
                            ForEach(visibleGroups.filter(\.isOllama)) { processRow($0) }
                            if !displayedGroups.contains(where: \.isOllama) {
                                Text("未检测到 Ollama 端口").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if displayPreferences.showLMStudio {
                        Section("LM Studio") {
                            ForEach(visibleGroups.filter(\.isLMStudio)) { processRow($0) }
                            Label(store.isLMStudioInstalled ? "打开 LM Studio" : "LM Studio · 未安装", systemImage: "brain.head.profile")
                                .tag(SidebarSelection.lmStudio)
                        }
                    }
                    Section("发现的进程") {
                        let processes = visibleGroups.filter { !$0.isOllama && !$0.isLMStudio }
                        ForEach(processes) { processRow($0) }
                        if processes.isEmpty && !isFiltering && store.scanError == nil {
                            Text(store.hasScanned ? "暂无其他监听进程" : "正在扫描监听端口…")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if filter == .external {
                            Text("未关联的进程仅确认端口正在监听，无法从端口快照判断是否暂停。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        if filter == .running || filter == .paused || filter == .stopped {
                            Text("未关联的监听进程请在“外部运行”或“全部状态”中查看；端口快照无法判断暂停状态。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 240, ideal: 300, max: 420)
            .navigationTitle("PortDeck")
            .toolbar {
                ToolbarItemGroup {
                    Button { showingNewService = true } label: { Label("添加服务", systemImage: "plus") }
                        .help("添加服务")
                    Button { Task { await store.refreshAll() } } label: { Label("刷新", systemImage: "arrow.clockwise") }
                        .help("刷新端口和 Docker 容器")
                }
            }
        } detail: {
            detailContent
        }
        .sheet(isPresented: $showingNewService) {
            ServiceEditorView(service: nil) { service in
                try store.addService(service)
                clearFilters()
                selection = .service(service.id)
            }
        }
        .sheet(item: $groupingService) { service in
            ServiceGroupEditor(service: service, currentGroup: preferences.group(for: service.id) ?? "", existingGroups: preferences.groupNames) {
                preferences.setGroup($0, for: service.id)
            }
        }
        .alert("操作失败", isPresented: errorBinding) {
            Button("好") { store.lastError = nil }
        } message: { Text(store.lastError ?? "未知错误") }
        .task {
            if selection == nil, let first = store.services.first { selection = .service(first.id) }
        }
        .onChange(of: store.services.map(\.id)) { previous, current in
            for id in previous where !current.contains(id) { preferences.setGroup("", for: id) }
            if case .service(let id) = selection, !current.contains(id) {
                selection = current.first.map(SidebarSelection.service)
            }
        }
        .onChange(of: store.endpoints) { old, new in
            let reconciled = ServiceListIndex.reconcile(selection, old: old, new: new)
            selection = index.visibleSelection(reconciled, using: displayPreferences.visibility)
        }
        .onChange(of: displayPreferences.visibility) { _, visibility in
            selection = index.visibleSelection(selection, using: visibility)
        }
    }

    private var sidebarControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Button { searchFocused = true } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(.plain).keyboardShortcut("f", modifiers: .command)
                    .help("搜索服务、进程、端口或 PID（⌘F）")
                TextField("服务、进程、端口、PID", text: $searchText)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .onExitCommand { searchText = ""; searchFocused = false }
                    .accessibilityLabel("搜索服务、进程、端口或 PID")
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help("清除搜索").accessibilityLabel("清除搜索")
                }
            }
            .padding(7).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Picker("状态", selection: $filter) {
                    ForEach(ServiceListFilter.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).accessibilityLabel("按运行状态筛选")
                Spacer(minLength: 4)
                if isFiltering {
                    Button(action: clearFilters) { Image(systemName: "line.3.horizontal.decrease.circle") }
                        .buttonStyle(.plain).help("清除搜索和筛选").accessibilityLabel("清除搜索和筛选")
                }
            }
            Text(resultsSummary)
                .font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(12)
    }

    private var resultsSummary: String {
        let summary = "\(visibleServices.count) 个服务 · \(visibleGroups.count) 个监听进程"
        return displayPreferences.showDocker ? summary + " · \(visibleContainers.count) 个容器" : summary
    }

    // List may clear its binding when filtered rows disappear. Keep the explicit user selection.
    private var stableSelection: Binding<SidebarSelection?> {
        Binding(get: { effectiveSelection }, set: { if let value = $0 { selection = index.visibleSelection(value, using: displayPreferences.visibility) } })
    }
    private var hiddenSelectedService: ManagedService? {
        guard case .service(let id) = selection, !visibleServices.contains(where: { $0.id == id }) else { return nil }
        return store.service(withID: id)
    }
    private var hiddenSelectedGroup: EndpointProcessGroup? {
        index.retainedProcessGroup(for: selection, outside: visibleGroups, using: displayPreferences.visibility)
    }
    private var hiddenSelectedContainer: DockerContainer? {
        guard displayPreferences.showDocker, case .dockerContainer(let id) = selection, !visibleContainers.contains(where: { $0.id == id }) else { return nil }
        return store.dockerContainer(withID: id)
    }
    private func clearFilters() {
        searchText = ""
        filter = .all
    }

    private func serviceRow(_ service: ManagedService) -> some View {
        let state = store.runtimeStates[service.id] ?? .stopped
        let ports = Set(index.relatedEndpoints(for: service, state: state).map(\.port)).sorted()
        return ServiceSidebarRow(service: service, state: state, ports: ports)
            .tag(SidebarSelection.service(service.id))
            .contextMenu { serviceContextMenu(service) }
    }

    private func processRow(_ group: EndpointProcessGroup) -> some View {
        let endpoint = group.representative(preserving: effectiveSelection)
        return EndpointProcessSidebarRow(group: group)
            .tag(SidebarSelection.endpoint(endpoint.id))
            .contextMenu {
                ForEach(group.endpoints) { item in
                    Button(":\(item.port) · \(item.address) · \(item.ipVersion.rawValue)") { selection = .endpoint(item.id) }
                }
            }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch effectiveSelection {
        case .service(let id):
            if let service = store.service(withID: id) {
                ServiceDetailView(service: service).id(service)
            } else { ContentUnavailableView("服务不存在", systemImage: "questionmark.folder") }
        case .endpoint(let id):
            if let endpoint = store.endpoint(withID: id) {
                EndpointDetailView(endpoint: endpoint).id(endpoint.id)
            } else { ContentUnavailableView("端口已关闭", systemImage: "network.slash") }
        case .dockerContainer(let id):
            if let container = store.dockerContainer(withID: id) {
                DockerContainerDetailView(container: container).id(container)
            } else { ContentUnavailableView("容器不存在", systemImage: "shippingbox") }
        case .lmStudio: LMStudioLauncherView()
        case nil:
            ContentUnavailableView {
                Label("选择服务或端口", systemImage: "network")
            } description: {
                Text("从侧边栏查看监听地址，或添加常用项目的启动命令。")
            } actions: {
                Button("添加服务") { showingNewService = true }.buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func serviceContextMenu(_ service: ManagedService) -> some View {
        let state = store.runtimeStates[service.id] ?? .stopped
        Menu("移到分组") {
            Button("未分组") { preferences.setGroup("", for: service.id) }
            ForEach(preferences.groupNames, id: \.self) { name in
                Button(name) { preferences.setGroup(name, for: service.id) }
            }
            Divider()
            Button("新建或编辑分组…") { groupingService = service }
        }
        Divider()
        if state.externalProcessID != nil {
            ExternalServiceControlButton(service: service, action: state.isPaused ? .resume : .pause)
            ExternalServiceControlButton(service: service, action: .stop)
        } else {
            Button(state.isRunning ? "停止" : "启动") {
                if state.isRunning { Task { await store.stopService(service) } }
                else { store.startService(service) }
            }
            .disabled(state.isActive && !state.isRunning)
        }
        Button("在浏览器中打开") { Task { await store.openService(service) } }
            .disabled(!store.canOpenService(service))
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { store.lastError != nil }, set: { if !$0 { store.lastError = nil } })
    }
}

private struct ServiceSidebarRow: View {
    let service: ManagedService
    let state: ServiceRuntimeState
    let ports: [Int]

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: state.symbol).foregroundStyle(state.tint)
                .frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    Text(service.name).lineLimit(1)
                    Spacer(minLength: 2)
                    if let port = ports.first {
                        Text(":\(String(port))" + (ports.count > 1 ? " +\(ports.count - 1)" : ""))
                            .font(.caption.monospaced().weight(.medium)).fixedSize()
                    } else if let port = service.expectedPort {
                        Text(":\(String(port))").font(.caption.monospaced()).foregroundStyle(.secondary)
                            .help("预期端口").fixedSize()
                    }
                }
                Text(state.isRunning && ports.isEmpty ? "等待监听端口" : state.label)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 2)
        .help("\(service.name) · \(state.label) · \(ports.map(String.init).joined(separator: ", "))")
    }
}

private struct DockerContainerSidebarRow: View {
    let container: DockerContainer

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "shippingbox.fill")
                .foregroundStyle(container.isRunning ? Color.green : Color.secondary)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(container.name).lineLimit(1)
                Text(container.ports.isEmpty ? container.status : container.ports.map { ":\($0.hostPort)" }.joined(separator: ", "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

private struct DockerRuntimeSidebarRow: View {
    let state: DockerRuntimeState
    let desktopInstalled: Bool
    let start: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 2) {
                Text("Docker Desktop")
                Text(detailText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if desktopInstalled && canStart {
                Button(action: start) {
                    Image(systemName: state == .starting ? "hourglass" : "play.fill")
                }
                .buttonStyle(.borderless)
                .disabled(state == .starting)
                .help("启动 Docker Desktop")
            }
        }
    }

    private var canStart: Bool {
        switch state {
        case .stopped, .starting, .failed: true
        case .cliMissing, .running: false
        }
    }

    private var detailText: String {
        switch state {
        case .cliMissing: desktopInstalled ? "CLI 不可用" : "未安装"
        case .stopped: "未运行"
        case .starting: "正在启动…"
        case .running: "运行中"
        case .failed: "连接异常"
        }
    }

    private var statusColor: Color {
        switch state {
        case .running: .green
        case .starting: .orange
        case .failed: .red
        case .cliMissing, .stopped: .secondary.opacity(0.5)
        }
    }
}
