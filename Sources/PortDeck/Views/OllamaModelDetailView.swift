import SwiftUI

struct OllamaModelDetailView: View {
    @Environment(AppStore.self) private var store
    let model: OllamaModel
    @State private var prompt = "你好，请用一句话介绍你自己。"
    @State private var pullName = ""
    @State private var showingDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.name).font(.largeTitle.weight(.semibold))
                        Text("Ollama 本机模型").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { showingDelete = true } label: { Label("删除", systemImage: "trash") }
                }
                GroupBox("模型信息") {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        info("大小", model.size.map(Self.byteString) ?? "未知")
                        info("Family", model.details?.family ?? "未知")
                        info("参数量", model.details?.parameterSize ?? "未知")
                        info("量化", model.details?.quantizationLevel ?? "未知")
                        info("格式", model.details?.format ?? "未知")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                }
                GroupBox("测试对话") {
                    VStack(alignment: .leading, spacing: 10) {
                        TextField("输入提示词", text: $prompt, axis: .vertical).lineLimit(3...6)
                        HStack {
                            Button("发送") { Task { await store.chatWithOllama(model: model, prompt: prompt) } }
                                .buttonStyle(.borderedProminent)
                            if store.ollamaChatText.isEmpty { Text("响应会显示在这里").foregroundStyle(.secondary) }
                        }
                        if !store.ollamaChatText.isEmpty {
                            Text(store.ollamaChatText).textSelection(.enabled).padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                GroupBox("下载模型") {
                    HStack {
                        TextField("例如 qwen3:8b", text: $pullName)
                        Button("拉取") {
                            let name = pullName
                            Task { await store.pullOllamaModel(named: name) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    if let progress = store.ollamaPulls[pullName.trimmingCharacters(in: .whitespacesAndNewlines)], !progress.status.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(progress.errorMessage ?? progress.status)
                            if let total = progress.total, total > 0, let completed = progress.completed {
                                ProgressView(value: Double(completed), total: Double(total))
                                Text("已完成 \(ByteCountFormatter.string(fromByteCount: completed, countStyle: .file)) / \(ByteCountFormatter.string(fromByteCount: total, countStyle: .file))")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else if !progress.isFinished {
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                }
                Button {
                    store.openOllamaModelsFolder()
                } label: {
                    Label("在 Finder 中打开模型目录", systemImage: "folder")
                }
            }.padding(24).frame(maxWidth: 860, alignment: .leading)
        }
        .navigationTitle(model.name)
        .confirmationDialog("删除模型？", isPresented: $showingDelete) {
            Button("删除", role: .destructive) { Task { await store.deleteOllamaModel(model) } }
            Button("取消", role: .cancel) {}
        } message: { Text("将从本机 Ollama 删除 \(model.name)，不会影响 PortDeck 服务配置。") }
    }

    private func info(_ label: String, _ value: String) -> some View {
        GridRow { Text(label).foregroundStyle(.secondary); Text(value).textSelection(.enabled) }
    }

    private static func byteString(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
