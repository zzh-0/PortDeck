import AppKit
import SwiftUI

struct ExternalServiceControlButton: View {
    @Environment(AppStore.self) private var store
    let service: ManagedService
    let action: ExternalProcessAction
    @State private var isPreparing = false

    var body: some View {
        Button(role: action == .stop ? .destructive : nil) {
            isPreparing = true
            Task {
                defer { isPreparing = false }
                guard let request = await store.prepareExternalServiceControl(service, action: action) else { return }
                // A native alert remains visible after a context or menu-bar menu closes.
                let alert = NSAlert()
                alert.messageText = "\(action.title)外部进程？"
                alert.informativeText = confirmationMessage(for: request)
                alert.alertStyle = .warning
                alert.addButton(withTitle: "\(action.title)外部进程")
                alert.addButton(withTitle: "取消")
                NSApp.activate(ignoringOtherApps: true)
                if alert.runModal() == .alertFirstButtonReturn {
                    await store.controlExternalService(request)
                }
            }
        } label: {
            Label(action.title, systemImage: action.systemImage)
        }
        .disabled(isPreparing)
    }

    private func confirmationMessage(for request: ExternalServiceControlRequest) -> String {
        let ports = request.relatedPorts.isEmpty
            ? "当前未发现监听端口。"
            : "监听端口：\(request.relatedPorts.map(String.init).joined(separator: ", "))。"
        let target = "\(request.processName)（PID \(request.identity.processID)）" + ports
        switch action {
        case .pause:
            return target + "暂停会挂起整个进程，端口仍被占用，同进程的其他服务也会暂停。可稍后继续；已有公网分享会关闭。"
        case .resume:
            return target + "继续运行整个进程，恢复处理请求。"
        case .stop:
            return target + "将结束整个进程，同进程的其他服务也会停止，未保存的数据可能丢失。停止后可按保存的启动配置重新启动。若由其他工具托管，进程可能被自动拉起。"
        }
    }
}
