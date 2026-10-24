import SwiftUI

struct EndpointDetailView: View {
    @Environment(AppStore.self) private var store
    let endpoint: ListeningEndpoint
    @State private var showingTerminateWarning = false

    private var relatedEndpoints: [ListeningEndpoint] {
        store.endpoints
            .filter { $0.processID == endpoint.processID }
            .sorted {
                if $0.port != $1.port { return $0.port < $1.port }
                return $0.id < $1.id
            }
    }

    private var relatedPorts: [Int] { Array(Set(relatedEndpoints.map(\.port))).sorted() }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                HStack {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(endpoint.port == 11434 ? "Ollama" : (endpoint.isLMStudio ? "LM Studio" : ":\(String(endpoint.port))"))
                            .font(.largeTitle.monospaced().weight(.semibold))
                        Text(endpoint.processName)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(endpoint.exposureLabel)
                        .foregroundStyle(endpoint.isLoopback ? Color.secondary : Color.orange)
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { endpointActions }
                    VStack(alignment: .leading, spacing: 10) { endpointActions }
                }

                GroupBox("监听信息") {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                        row("PID", String(endpoint.processID))
                        row("进程", endpoint.processName)
                        row("地址", endpoint.address)
                        row("端口", String(endpoint.port))
                        row("协议", endpoint.ipVersion.rawValue)
                        row("同进程端口", relatedPorts.map(String.init).joined(separator: ", "))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                GroupBox("此进程的全部监听地址（\(relatedEndpoints.count)）") {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(relatedEndpoints) { item in
                            HStack(alignment: .top, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("\(item.address.contains(":") ? "[\(item.address)]" : item.address):\(String(item.port))")
                                        .font(.body.monospaced()).textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                    Text("\(item.ipVersion.rawValue) · \(item.exposureLabel)")
                                        .font(.caption)
                                        .foregroundStyle(item.isLoopback ? Color.secondary : Color.orange)
                                }
                                Spacer(minLength: 4)
                                Button("打开") { Task { await store.openEndpoint(item) } }
                                    .help("在默认浏览器中打开端口 \(item.port)")
                            }
                            if item.id != relatedEndpoints.last?.id { Divider() }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 4)
                }

                if endpoint.port == 11434 {
                    OllamaEndpointPanel()
                }

                Text("这是 PortDeck 自动发现的外部进程。PortDeck 不知道它的启动命令，只能在重新核对 PID 和端口后发送普通 SIGTERM。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .confirmationDialog(
            "终止 \(endpoint.processName)？",
            isPresented: $showingTerminateWarning,
            titleVisibility: .visible
        ) {
            Button("发送 SIGTERM", role: .destructive) {
                Task { await store.terminateExternalEndpoint(endpoint) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("PID \(String(endpoint.processID)) 同时监听端口：\(relatedPorts.map(String.init).joined(separator: ", "))。未保存的数据可能丢失。")
        }
    }

    @ViewBuilder
    private var endpointActions: some View {
        if endpoint.isLMStudio {
            Button {
                store.openLMStudio()
            } label: {
                Label("打开 LM Studio", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.borderedProminent)
        }

        if endpoint.isLMStudio {
            BrowserOpenMenu { browserID in
                Task { await store.openEndpoint(endpoint, browserID: browserID) }
            }
        } else {
            BrowserOpenMenu { browserID in
                Task { await store.openEndpoint(endpoint, browserID: browserID) }
            }
            .buttonStyle(.borderedProminent)
        }

        Button(role: .destructive) {
            showingTerminateWarning = true
        } label: {
            Label("终止进程", systemImage: "stop.fill")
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
