import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var store: AppStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        guard !store.isPreparingToQuit else { return .terminateLater }
        let hasServices = store.hasManagedRunningServices
        guard hasServices || store.hasActiveTunnels else { return .terminateNow }

        let alert = NSAlert()
        alert.messageText = hasServices ? "仍有服务正在运行或启动" : "仍有公网分享正在创建或运行"
        alert.informativeText = hasServices
            ? "退出会关闭所有公网分享。由 PortDeck 启动的本地服务可以停止，也可以保留运行；尚在预检的启动会取消。"
            : "退出前将关闭全部公网分享，本地服务保持运行。"
        alert.alertStyle = .warning
        alert.addButton(withTitle: hasServices ? "停止服务并退出" : "关闭分享并退出")
        if hasServices { alert.addButton(withTitle: "保留服务并退出") }
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        let stopServices: Bool
        if response == .alertFirstButtonReturn {
            stopServices = hasServices
        } else if hasServices && response == .alertSecondButtonReturn {
            stopServices = false
        } else {
            return .terminateCancel
        }
        Task {
            let canQuit = await store.prepareToQuit(stoppingServices: stopServices)
            sender.reply(toApplicationShouldTerminate: canQuit)
            if !canQuit {
                let failure = NSAlert()
                failure.messageText = "尚未退出 PortDeck"
                failure.informativeText = store.lastError ?? "仍有进程未停止，请检查服务或公网分享状态后重试。"
                failure.alertStyle = .warning
                failure.runModal()
            }
        }
        return .terminateLater
    }
}

@main
struct PortDeckApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: AppStore

    init() {
        ProcessLogCapture.runIfRequested()
        _store = State(initialValue: AppStore())
    }

    var body: some Scene {
        WindowGroup("PortDeck", id: "main") {
            RootView()
                .environment(store)
                .frame(minWidth: 820, minHeight: 560)
                .task {
                    appDelegate.store = store
                    store.startMonitoring()
                }
        }
        .defaultSize(width: 980, height: 680)
        .commands {
            CommandMenu("服务") {
                Button("刷新端口和容器") {
                    Task { await store.refreshAll() }
                }
                .keyboardShortcut("r")

                Button("停止全部受管服务") {
                    Task { await store.stopAllServices() }
                }
                .disabled(!store.hasManagedRunningServices)
            }
        }

        MenuBarExtra("PortDeck", systemImage: store.hasRunningServices ? "network.badge.shield.half.filled" : "network") {
            MenuBarContent()
                .environment(store)
        }

        Settings {
            SettingsView()
                .environment(store)
        }
    }
}
