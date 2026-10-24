import AppKit
import SwiftUI

struct ServiceDetailView: View {
    @Environment(AppStore.self) private var store
    let service: ManagedService

    @State private var showingEditor = false
    @State private var showingTunnelWarning = false
    @State private var showingDeleteWarning = false

    private var state: ServiceRuntimeState {
        store.runtimeStates[service.id] ?? .stopped
    }

    private var endpoints: [ListeningEndpoint] {
        store.endpoints(for: service.id)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                actionBar
                if state.externalProcessID != nil {
                    Text(state.isPaused
                         ? "外部进程已暂停，端口仍被占用。点击“继续”恢复；暂停状态会在刷新及重新打开 PortDeck 后按实际进程状态识别。"
                         : "此服务在 PortDeck 之外启动，可暂停、继续或停止。控制会作用于监听端口的整个进程，操作前需要确认。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                configuration
                endpointSection
                tunnelSection
                ServiceLogView(service: service)
            }
            .padding(24)
            .frame(maxWidth: 920, alignment: .leading)
        }
        .navigationTitle(service.name)
        .sheet(isPresented: $showingEditor) {
            ServiceEditorView(service: service) { store.updateService($0) }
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
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 5) {
                Text(service.name)
                    .font(.largeTitle.weight(.semibold))
                Text(service.workingDirectory)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            StatusBadge(state: state)
        }
    }

    private var actionBar: some View {
        HStack(spacing: 10) {
            if state.externalProcessID != nil {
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
            } else {
                Button {
                    store.startService(service)
                } label: {
                    Label("启动", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isActive)
            }

            BrowserOpenMenu { browserID in
                Task { await store.openService(service, browserID: browserID) }
            }
            .disabled(!state.isRunning)

            Spacer()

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
        GroupBox("启动配置") {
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
            .padding(.vertical, 4)
        }
    }

    private var endpointSection: some View {
        GroupBox("监听端口") {
            if endpoints.isEmpty {
                Text(state.isRunning ? "等待进程开始监听端口…" : "服务启动后会自动关联端口。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(endpoints, id: \.id) { endpoint in
                        HStack {
                            Text(":\(String(endpoint.port))").font(.body.monospaced().weight(.medium))
                            Text(endpoint.address).foregroundStyle(.secondary)
                            Spacer()
                            Text(endpoint.exposureLabel)
                                .font(.caption)
                                .foregroundStyle(endpoint.isLoopback ? Color.secondary : Color.orange)
                        }
                        .padding(.vertical, 6)
                        if endpoint.id != endpoints.last?.id { Divider() }
                    }
                }
            }
        }
    }

    private var tunnelSection: some View {
        GroupBox("公网分享") {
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
                                .disabled(store.isPreparingToQuit)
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
                    .disabled(!state.isRunning || store.isPreparingToQuit)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func detailRow(_ label: String, value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced()).textSelection(.enabled)
        }
    }
}

private struct StatusBadge: View {
    let state: ServiceRuntimeState

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(state.isManaged ? Color.green : (state.externalProcessID != nil ? Color.orange : Color.secondary.opacity(0.55)))
                .frame(width: 8, height: 8)
            Text(state.label)
        }
        .font(.callout.weight(.medium))
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }
}
