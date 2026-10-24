import AppKit
import SwiftUI

struct MenuBarContent: View {
    @Environment(AppStore.self) private var store
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ForEach(store.services.prefix(8)) { service in
            let state = store.runtimeStates[service.id] ?? .stopped
            if state.externalProcessID != nil {
                Menu("\(shortName(service.name)) · \(state.isPaused ? "已暂停" : "外部运行")") {
                    ExternalServiceControlButton(service: service, action: state.isPaused ? .resume : .pause)
                    ExternalServiceControlButton(service: service, action: .stop)
                }
            } else {
                Button(state.isRunning ? "停止 \(shortName(service.name))" : "启动 \(shortName(service.name))") {
                    if state.isRunning {
                        Task { await store.stopService(service) }
                    } else {
                        store.startService(service)
                    }
                }
                .disabled(state.isActive && !state.isRunning)
            }
        }

        if !store.services.isEmpty { Divider() }

        Button("打开 PortDeck") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Button("刷新") {
            Task { await store.refreshAll() }
        }

        Button("停止全部受管服务") {
            Task { await store.stopAllServices() }
        }
        .disabled(!store.hasManagedRunningServices)

        Divider()
        SettingsLink { Text("设置…") }
        Button("退出 PortDeck") { NSApp.terminate(nil) }
    }

    private func shortName(_ value: String) -> String {
        value.count <= 20 ? value : String(value.prefix(17)) + "..."
    }
}
