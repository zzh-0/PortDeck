import AppKit
import SwiftUI

struct ServiceDetailView: View {
    @Environment(AppStore.self) private var store
    let service: ManagedService

    @State private var showingConfiguration = false
    @State private var showingShareOptions = false
    @State private var showingEditor = false
    @State private var showingTunnelWarning = false
    @State private var showingDeleteWarning = false
    @State private var pendingAction: AppStore.OccupiedProcessRequest?

    private var state: ServiceRuntimeState {
        store.runtimeStates[service.id] ?? .stopped
    }

    private var endpoints: [ListeningEndpoint] {
        store.endpoints(for: service.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                actionBar
                statusNotice
                VStack(alignment: .leading, spacing: 12) {
                    endpointSection
                    Divider()
                    configuration
                    Divider()
                    if store.tunnels[service.id] != nil {
                        Label("公网分享", systemImage: "globe").font(.headline)
                        tunnelContent
                    } else {
                        DisclosureGroup(isExpanded: $showingShareOptions) {
                            tunnelContent.padding(.top, 8)
                        } label: {
                            panelLabel("公网分享", symbol: "globe", note: "未开启")
                        }
                    }
                }
                .padding(14)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
                ServiceLogView(service: service)
            }
            .padding(22)
            .frame(maxWidth: 1024, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle(service.name)
        .sheet(isPresented: $showingEditor) {
            ServiceEditorView(service: service) { try store.updateService($0) }
        }
        .confirmationDialog(
            "临时公开此服务？",
            isPresented: $showingTunnelWarning,
            titleVisibility: .visible
        ) {
            Button("创建公开链接") {
                Task { await store.startTunnel(for: service) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("拥有链接的任何人都能访问此服务。Quick Tunnel 不提供访问鉴权，仅适合临时开发测试。")
        }
        .confirmationDialog(
            "删除服务配置？",
            isPresented: $showingDeleteWarning,
            titleVisibility: .visible
        ) {
            Button("删除", role: .destructive) { store.removeService(service) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会删除 PortDeck 中的服务配置和历史日志，但不会删除项目文件。")
        }
        .alert(item: $pendingAction) { request in
            let ports = request.ports.map(String.init).joined(separator: ", ")
            let target = "\(request.endpoint.processName)（PID \(request.identity.processID)）监听端口 \(ports)。"
            let action: () -> Void = { Task { await store.confirmOccupiedProcess(request) } }
            if request.replacing {
                return Alert(title: Text("停止占用进程并启动「\(request.service.name)」？"),
                             message: Text(target + "将结束整个进程，所有关联端口都会受影响。端口释放后按保存的配置启动。"),
                             primaryButton: .destructive(Text("停止占用并启动")) { action() },
                             secondaryButton: .cancel(Text("取消")))
            }
            return Alert(title: Text("将这个进程接管到「\(request.service.name)」？"),
                         message: Text(target + "请确认它属于当前项目。接管后可以控制进程，实时日志仍在原终端。"),
                         primaryButton: .default(Text("接管服务")) { action() },
                         secondaryButton: .cancel(Text("取消")))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(service.name).font(.title.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 10)
                Label(state.shortLabel, systemImage: state.symbol)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(state.tint)
                    .fixedSize()
            }
            HStack {
                Image(systemName: "folder").accessibilityHidden(true)
                Text(service.workingDirectory).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(service.workingDirectory)
                Spacer(minLength: 4)
                if let pid = state.pid {
                    Text("PID \(String(pid))").textSelection(.enabled).fixedSize()
                }
            }
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var statusNotice: some View {
        switch state {
        case .failed(let message):
            notice(message, symbol: "exclamationmark.triangle.fill", color: .red)
        case .portOccupied(let port, let pid):
            notice("端口 \(port) 已由 PID \(pid) 占用。请核对项目后选择接管或重新启动。",
                   symbol: "exclamationmark.triangle.fill", color: .orange)
        case .pausedExternally:
            notice("进程已暂停，端口仍被占用。继续运行后即可处理请求。", symbol: "pause.circle")
        case .runningExternally:
            notice(store.recoveredServiceIDs.contains(service.id)
                   ? "已恢复上次运行的进程。暂停或停止前需要确认。"
                   : "此进程由其他程序启动。暂停或停止会影响它的所有端口，操作前需要确认。",
                   symbol: "info.circle")
        default:
            EmptyView()
        }
    }

    private func notice(_ message: String, symbol: String, color: Color = .secondary) -> some View {
        Label(message, systemImage: symbol)
            .font(.callout).foregroundStyle(color).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func confirmConflict(replacing: Bool) {
        pendingAction = store.occupiedProcessRequest(service, replacing: replacing)
        if pendingAction == nil { store.lastError = "无法核对占用进程，请刷新端口列表后重试。" }
    }

    private var actionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                serviceControls
                browserButton
                Spacer(minLength: 8)
                editingControls
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack { serviceControls; Spacer(); editingControls }
                browserButton
            }
        }
    }

    @ViewBuilder
    private var serviceControls: some View {
        if case .portOccupied = state {
            Button { confirmConflict(replacing: false) } label: {
                Label("接管", systemImage: "link")
            }
            Button { confirmConflict(replacing: true) } label: {
                Label("停止占用并启动", systemImage: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(.borderedProminent)
        } else if state.externalProcessID != nil {
            ExternalServiceControlButton(service: service, action: state.isPaused ? .resume : .pause)
            ExternalServiceControlButton(service: service, action: .stop)
        } else if state.isRunning {
            Button {
                Task { await store.stopService(service) }
            } label: {
                Label("停止", systemImage: "stop.fill")
            }
            .keyboardShortcut(".", modifiers: [.command])

            Button {
                Task { await store.restartService(service) }
            } label: {
                Label("重启", systemImage: "arrow.clockwise")
            }
        } else if state == .starting {
            Button("取消启动") { Task { await store.stopService(service) } }
        } else if state == .stopping {
            ProgressView().controlSize(.small)
            Text("正在停止…").foregroundStyle(.secondary)
        } else {
            Button {
                store.startService(service)
            } label: {
                Label("启动", systemImage: "play.fill")
            }
            .buttonStyle(.borderedProminent)
            .disabled(state.isActive)
        }
    }

    private var browserButton: some View {
        BrowserOpenMenu { browserID in
            Task { await store.openService(service, browserID: browserID) }
        }
        .disabled(!store.canOpenService(service))
    }

    private var editingControls: some View {
        HStack(spacing: 8) {
            Button {
                showingEditor = true
            } label: {
                Label("编辑", systemImage: "pencil")
            }

            Button(role: .destructive) {
                showingDeleteWarning = true
            } label: {
                Image(systemName: "trash")
            }
            .help("删除服务配置")
            .disabled(state.isActive)
        }
    }

    private var configuration: some View {
        DisclosureGroup(isExpanded: $showingConfiguration) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                detailRow("命令", value: ([service.executable] + service.arguments).joined(separator: " "))
                detailRow("启动端口", value: service.expectedPort.map(String.init) ?? "自动发现")
                if service.expectedPort != nil {
                    detailRow("端口传递", value: service.effectivePortLaunchMode.displayName)
                }
                detailRow("网页协议", value: service.preferredScheme.displayName)
                detailRow("环境变量", value: service.environment.isEmpty ? "继承当前环境" : "\(service.environment.count) 项")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            panelLabel("启动配置", symbol: "slider.horizontal.3",
                       note: ServiceLaunchOptions(port: service.expectedPort, portMode: service.effectivePortLaunchMode)
                        .commandPreview(for: service))
        }
    }

    private func panelLabel(_ title: String, symbol: String, note: String) -> some View {
        HStack(spacing: 12) {
            Label(title, systemImage: symbol).font(.headline).fixedSize()
            Spacer(minLength: 0)
            Text(note).font(.callout.monospaced()).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle).help(note)
        }
    }

    private var endpointSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("监听端口", systemImage: "network").font(.headline)
                Spacer()
                if let port = service.expectedPort {
                    Text("预期 :\(String(port))").font(.callout.monospaced()).foregroundStyle(.secondary)
                }
            }
            if store.scanError != nil {
                Text("扫描失败，以下为上次结果。").foregroundStyle(.orange)
            }
            if endpoints.isEmpty {
                if state.isRunning {
                    Label("进程已启动，正在等待监听端口…", systemImage: "clock")
                        .foregroundStyle(.secondary)
                } else if !state.isActive {
                    Text("启动后自动识别监听地址。").foregroundStyle(.secondary)
                }
            } else {
                ForEach(endpoints) { endpoint in
                    ListenerRow(endpoint: endpoint, canOpen: store.canOpenService(service))
                }
            }
        }
    }

    private var tunnelContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let tunnel = store.tunnels[service.id] {
                switch tunnel.status {
                case .starting:
                    HStack {
                        ProgressView().controlSize(.small)
                        Text("正在创建 Quick Tunnel…")
                        Button("取消创建") { store.stopTunnel(for: service.id) }
                    }
                case .active:
                    if let url = tunnel.publicURL {
                        HStack {
                            Text(url.absoluteString)
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .help("复制链接")
                            BrowserOpenMenu { browserID in
                                Task { await store.openURL(url, browserID: browserID) }
                            }
                            Button("关闭分享") { store.stopTunnel(for: service.id) }
                        }
                    }
                case .failed:
                    Text(tunnel.errorMessage ?? "Tunnel 创建失败")
                        .foregroundStyle(.red)
                    if tunnel.processID != nil {
                        Text("分享进程仍在运行，公开链接可能仍可访问。")
                            .foregroundStyle(.orange)
                        Button("重试关闭分享") { store.stopTunnel(for: service.id) }
                    } else {
                        Button("重试") { showingTunnelWarning = true }
                            .disabled(!store.canOpenService(service) || store.isPreparingToQuit)
                    }
                }
            } else {
                Text("Quick Tunnel 会生成临时的 trycloudflare.com 地址。链接公开，无 SLA、不支持 SSE，并限制同时进行中的请求数量。")
                    .foregroundStyle(.secondary)
                Button {
                    showingTunnelWarning = true
                } label: {
                    Label("创建公开链接", systemImage: "globe")
                }
                .disabled(!store.canOpenService(service) || store.isPreparingToQuit)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func detailRow(_ label: String, value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced()).textSelection(.enabled)
        }
    }
}
