import SwiftUI

struct DockerContainerDetailView: View {
    @Environment(AppStore.self) private var store
    let container: DockerContainer
    @State private var showingStopWarning = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                actions
                information
                ports
            }
            .padding(24)
            .frame(maxWidth: 920, alignment: .leading)
        }
        .navigationTitle(container.name)
        .confirmationDialog(
            "停止 Docker 容器？",
            isPresented: $showingStopWarning,
            titleVisibility: .visible
        ) {
            Button("停止 \(container.name)", role: .destructive) {
                Task { await store.stopDockerContainer(container) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("PortDeck 将通过 Docker CLI 请求容器在 2 秒内停止。")
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 5) {
                Text(container.name)
                    .font(.largeTitle.weight(.semibold))
                Text(container.image)
                    .font(.callout.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Label(container.isRunning ? "运行中" : "已停止", systemImage: "shippingbox.fill")
                .foregroundStyle(container.isRunning ? Color.green : Color.secondary)
        }
    }

    private var actions: some View {
        HStack {
            if container.isRunning {
                Button(role: .destructive) {
                    showingStopWarning = true
                } label: {
                    Label("停止容器", systemImage: "stop.fill")
                }
            } else {
                Button {
                    Task { await store.startDockerContainer(container) }
                } label: {
                    Label("启动容器", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
        }
    }

    private var information: some View {
        GroupBox("容器信息") {
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                row("容器 ID", container.id)
                row("镜像", container.image)
                row("Docker 状态", container.status)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
    }

    private var ports: some View {
        GroupBox("已发布端口") {
            if container.ports.isEmpty {
                Text("此容器没有发布到 macOS 主机的端口。容器内部端口无法从浏览器直接访问。")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 0) {
                    ForEach(container.ports) { mapping in
                        HStack(spacing: 12) {
                            Text(mapping.mappingLabel)
                                .font(.body.monospaced().weight(.medium))
                            Text(mapping.exposureLabel)
                                .font(.caption)
                                .foregroundStyle(
                                    mapping.exposureLabel == "仅本机" ? Color.secondary : Color.orange
                                )
                            Spacer()
                            if mapping.transport.lowercased() == "tcp" && container.isRunning && mapping.hostEndpoint.localSocketAddress != nil {
                                BrowserOpenMenu { browserID in
                                    Task { await store.openDockerPort(mapping, browserID: browserID) }
                                }
                            }
                        }
                        .padding(.vertical, 7)
                        if mapping.id != container.ports.last?.id { Divider() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).font(.body.monospaced()).textSelection(.enabled)
        }
    }
}
