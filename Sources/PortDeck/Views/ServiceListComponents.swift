import SwiftUI

struct EndpointProcessSidebarRow: View {
    let group: EndpointProcessGroup

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(group.isOllama ? "Ollama" : (group.isLMStudio ? "LM Studio" : group.representative.processName))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("PID \(String(group.processID))")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                }
                Text(group.ports.map { ":\($0)" }.joined(separator: ", "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .help("\(group.representative.processName) · PID \(group.processID)\n\(group.ports.map(String.init).joined(separator: ", "))")
    }
}

struct ServiceGroupEditor: View {
    @Environment(\.dismiss) private var dismiss
    let service: ManagedService
    let existingGroups: [String]
    let save: (String) -> Void
    @State private var name: String

    init(service: ManagedService, currentGroup: String, existingGroups: [String], save: @escaping (String) -> Void) {
        self.service = service
        self.existingGroups = existingGroups
        self.save = save
        _name = State(initialValue: currentGroup)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置服务分组").font(.headline)
            Text(service.name).foregroundStyle(.secondary).lineLimit(2)
            TextField("分组名称（留空取消分组）", text: $name)
                .textFieldStyle(.roundedBorder)
            if !existingGroups.isEmpty {
                Menu("选择已有分组") {
                    ForEach(existingGroups, id: \.self) { group in Button(group) { name = group } }
                }
            }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save(name); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 360)
    }
}

extension ServiceRuntimeState {
    var shortLabel: String {
        switch self {
        case .runningExternally: "外部运行"
        case .pausedExternally: "已暂停"
        case .portOccupied: "端口占用"
        case .failed: "运行失败"
        default: label
        }
    }

    var pid: Int32? {
        if case .running(let pid) = self { return pid }
        return externalProcessID
    }

    var symbol: String {
        switch self {
        case .running: "play.circle.fill"
        case .runningExternally: "arrow.up.right.circle.fill"
        case .pausedExternally: "pause.circle.fill"
        case .failed, .portOccupied: "exclamationmark.triangle.fill"
        case .starting, .stopping: "clock.fill"
        case .stopped: "stop.circle"
        }
    }

    var tint: Color {
        switch self {
        case .running: .green
        case .runningExternally: .accentColor
        case .pausedExternally, .portOccupied: .orange
        case .failed: .red
        case .starting, .stopping, .stopped: .secondary
        }
    }
}

struct ListenerRow: View {
    @Environment(AppStore.self) private var store
    let endpoint: ListeningEndpoint
    let canOpen: Bool
    @State private var copied = false

    var body: some View {
        let host = endpoint.address.contains(":") ? "[\(endpoint.address)]" : endpoint.address
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(host):\(String(endpoint.port))")
                    .font(.body.monospaced().weight(.medium)).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(endpoint.ipVersion.rawValue) · \(endpoint.exposureLabel)")
                    .font(.caption).foregroundStyle(endpoint.isLoopback ? Color.secondary : Color.orange)
            }
            Spacer(minLength: 4)
            if let address = endpoint.localSocketAddress {
                Button {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(address, forType: .string)
                } label: {
                    Label(copied ? "已复制" : "复制本机地址", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .labelStyle(.iconOnly)
                .help("复制 \(address)")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    if !Task.isCancelled { copied = false }
                }
                Button("打开") { Task { await store.openEndpoint(endpoint) } }
                    .disabled(!canOpen || store.scanError != nil)
                    .help("在默认浏览器中打开 \(address)")
            } else {
                Text("未绑定本机回环地址").font(.caption).foregroundStyle(.secondary)
            }
        }
        .controlSize(.small)
    }
}
