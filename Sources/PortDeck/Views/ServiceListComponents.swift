import SwiftUI

struct EndpointProcessSidebarRow: View {
    let group: EndpointProcessGroup

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .foregroundStyle(.secondary).frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.isOllama ? "Ollama" : (group.isLMStudio ? "LM Studio" : group.representative.processName))
                    .lineLimit(1)
                Text(group.ports.map { ":\($0)" }.joined(separator: ", "))
                    .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                Text("PID \(String(group.processID)) · \(group.endpoints.count) 个监听地址")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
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
