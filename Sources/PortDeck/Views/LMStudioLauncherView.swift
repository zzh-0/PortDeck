import SwiftUI

struct LMStudioLauncherView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("LM Studio")
                    .font(.largeTitle.weight(.semibold))
                Text(store.isLMStudioInstalled ? "应用已安装，当前未检测到本地服务端口。" : "未检测到 LM Studio 应用。")
                    .foregroundStyle(.secondary)
            }

            Button {
                store.openLMStudio()
            } label: {
                Label("打开 LM Studio", systemImage: "arrow.up.forward.app")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!store.isLMStudioInstalled)

            Text("启动 LM Studio 的本地服务器后，PortDeck 会自动发现监听端口，并在这里显示端口详情。")
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: 820, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("LM Studio")
    }
}
