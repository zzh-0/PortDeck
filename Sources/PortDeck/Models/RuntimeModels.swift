import Foundation

enum ServiceRuntimeState: Equatable {
    case stopped
    case starting
    case running(pid: Int32)
    case runningExternally(pid: Int32)
    case pausedExternally(pid: Int32)
    case portOccupied(port: Int, pid: Int32)
    case stopping
    case failed(String)

    var label: String {
        switch self {
        case .stopped: "已停止"
        case .starting: "启动中"
        case .running: "运行中"
        case .runningExternally(let pid): "外部运行（PID \(pid)）"
        case .pausedExternally(let pid): "外部已暂停（PID \(pid)）"
        case .portOccupied(let port, _): "端口 \(port) 被其他进程占用"
        case .stopping: "停止中"
        case .failed: "失败"
        }
    }

    var isRunning: Bool {
        switch self {
        case .running, .runningExternally: return true
        default: return false
        }
    }

    var isActive: Bool {
        switch self {
        case .starting, .running, .runningExternally, .pausedExternally, .stopping: true
        case .stopped, .failed, .portOccupied: false
        }
    }

    var isManaged: Bool {
        if case .running = self { return true }
        return false
    }

    var externalProcessID: Int32? {
        switch self {
        case .runningExternally(let pid), .pausedExternally(let pid): pid
        default: nil
        }
    }

    var isPaused: Bool {
        if case .pausedExternally = self { return true }
        return false
    }
}

struct TunnelSession: Equatable {
    enum Status: Equatable {
        case starting
        case active
        case failed
    }

    let serviceID: UUID
    var publicURL: URL?
    var processID: Int32?
    var status: Status
    var errorMessage: String?
}

enum SidebarSelection: Hashable {
    case service(UUID)
    case endpoint(String)
    case dockerContainer(String)
    case lmStudio
}
