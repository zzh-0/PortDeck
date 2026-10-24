import SwiftUI

struct SettingsView: View {
    @Environment(AppStore.self) private var store
    @AppStorage(PortDeckDefaults.browserBundleIdentifier)
    private var browserBundleIdentifier = BrowserOption.chromeBundleIdentifier
    private var displayPreferences = SidebarDisplayPreferences()

    var body: some View {
        Form {
            Section("关于 PortDeck") {
                LabeledContent("版本", value: versionDescription)
            }

            Section("侧边栏显示") {
                Toggle("显示 Docker", isOn: displayPreferences.$showDocker)
                Toggle("显示 Ollama", isOn: displayPreferences.$showOllama)
                Toggle("显示 LM Studio", isOn: displayPreferences.$showLMStudio)
                Text("Docker 默认显示，Ollama 和 LM Studio 默认隐藏。开关仅影响侧边栏入口、自动发现的对应进程和计数；不会停止进程，也不会删除“我的服务”或日志。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("端口扫描") {
                LabeledContent("范围", value: "TCP LISTEN")
                LabeledContent("刷新间隔", value: "2 秒")
                Text("PortDeck 使用 netstat 快照扫描并只更新发生变化的结果，不读取其他 App 的文件数据。macOS 没有公开接口可订阅所有应用的端口变化。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("浏览器") {
                Picker("默认打开浏览器", selection: $browserBundleIdentifier) {
                    ForEach(browserOptions) { browser in
                        Text(browser.name).tag(browser.id)
                    }
                }
                Text("主按钮使用这里的默认值；每个打开菜单也能临时选择其他浏览器。如果所选浏览器已卸载，会回退到系统默认浏览器。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Docker") {
                LabeledContent("Docker CLI", value: store.isDockerAvailable ? "已找到" : "未安装")
                LabeledContent("Docker Desktop", value: store.isDockerDesktopInstalled ? "已安装" : "未安装")
                LabeledContent("运行状态", value: store.dockerRuntimeState.label)
                if store.isDockerDesktopInstalled && store.dockerRuntimeState != .running {
                    Button {
                        Task { await store.startDockerDesktop() }
                    } label: {
                        Label(
                            store.dockerRuntimeState == .starting ? "正在启动 Docker Desktop…" : "启动 Docker Desktop",
                            systemImage: store.dockerRuntimeState == .starting ? "hourglass" : "play.fill"
                        )
                    }
                    .disabled(store.dockerRuntimeState == .starting)
                }
                if case .failed(let message) = store.dockerRuntimeState {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                } else {
                    Text("Docker Desktop 未运行属于正常状态。PortDeck 只在运行时读取容器，并且只能打开已发布到 macOS 主机的端口。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("Ollama") {
                LabeledContent("地址", value: store.ollamaManagerBaseURLString)
                LabeledContent("状态", value: store.ollamaStatus.label)
                LabeledContent("模型目录", value: store.ollamaModelsDirectoryURL.path)
                    .textSelection(.enabled)
                Text("PortDeck 仅调用本机 Ollama HTTP API，不会管理远程实例或把 Ollama 暴露到外网。默认地址为 http://127.0.0.1:11434。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("刷新模型") { Task { await store.refreshOllama() } }
                    Button("在 Finder 中打开模型目录") { store.openOllamaModelsFolder() }
                }
            }

            Section("Cloudflare Quick Tunnel") {
                LabeledContent("cloudflared") {
                    Text(store.cloudflaredInstallation ?? "未安装")
                        .foregroundStyle(store.cloudflaredInstallation == nil ? .orange : .secondary)
                        .textSelection(.enabled)
                }
                Text("安装命令：brew install cloudflared")
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                Link("查看 Quick Tunnel 文档", destination: URL(string: "https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/do-more-with-tunnels/trycloudflare/")!)
                Text("Quick Tunnel 仅适合临时测试：无访问鉴权、无 SLA、不支持 SSE，且最多允许 200 个同时进行中的请求。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 540)
        .padding()
    }

    private var versionDescription: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        return "v\(version)"
    }

    private var browserOptions: [BrowserOption] {
        let options = store.availableBrowsers
        guard !options.contains(where: { $0.id == browserBundleIdentifier }) else { return options }
        return options + [BrowserOption(
            id: browserBundleIdentifier,
            name: "Google Chrome（未安装，将回退）",
            applicationURL: nil
        )]
    }
}
