import SwiftUI

struct OllamaHomeView: View {
    @Environment(AppStore.self) private var store
    @State private var modelName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ollama 模型").font(.largeTitle.weight(.semibold))
                    Text("管理本机 Ollama 模型").foregroundStyle(.secondary)
                }
                Spacer()
                Button { store.openOllamaModelsFolder() } label: {
                    Label("打开模型目录", systemImage: "folder")
                }
            }

            GroupBox("下载模型") {
                VStack(alignment: .leading, spacing: 12) {
                    Text("输入 Ollama 模型名称，例如 qwen3:8b、llama3.2:3b。")
                        .foregroundStyle(.secondary)
                    HStack {
                        TextField("模型名称", text: $modelName)
                        Button {
                            let name = modelName
                            Task { await store.pullOllamaModel(named: name) }
                        } label: {
                            Label("下载", systemImage: "arrow.down.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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

            if case .unavailable(let message) = store.ollamaStatus {
                Text(message).foregroundStyle(.orange).textSelection(.enabled)
            } else {
                Text("模型下载需要 Ollama 已安装并运行。")
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: 860, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Ollama")
    }
}
