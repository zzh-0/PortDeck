import SwiftUI

struct OllamaEndpointPanel: View {
    @Environment(AppStore.self) private var store
    @State private var modelName = ""

    var body: some View {
        GroupBox("Ollama 模型管理") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    TextField("模型名称，例如 qwen3:8b", text: $modelName)
                    Button("下载") {
                        let name = modelName
                        Task { await store.pullOllamaModel(named: name) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button {
                        store.openOllamaModelsFolder()
                    } label: {
                        Image(systemName: "folder")
                    }
                    .help("在 Finder 中打开模型目录")
                }

                HStack {
                    Button("刷新模型") { Task { await store.refreshOllama() } }
                    if store.ollamaStatus == .checking {
                        ProgressView().controlSize(.small)
                    } else {
                        Text(store.ollamaStatus.label).foregroundStyle(.secondary)
                    }
                }

                if store.ollamaModels.isEmpty {
                    Text("暂无已安装模型。输入模型名称后即可下载。")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(store.ollamaModels) { model in
                        HStack {
                            Image(systemName: "cube").foregroundStyle(.secondary)
                            Text(model.name)
                            Spacer()
                            Text(model.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                let key = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
                if let progress = store.ollamaPulls[key] {
                    Text(progress.errorMessage ?? progress.status)
                    if let total = progress.total, total > 0, let completed = progress.completed {
                        ProgressView(value: Double(completed), total: Double(total))
                    } else if !progress.isFinished {
                        ProgressView().controlSize(.small)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 4)
        }
        .task {
            if store.ollamaStatus == .checking { await store.refreshOllama() }
        }
    }
}
