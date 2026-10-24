import Foundation

struct ServiceLogRun: Codable, Identifiable, Hashable {
    let id: UUID
    let serviceID: UUID
    let startedAt: Date
    var endedAt: Date?
    var exitCode: Int32?
    var outcome: LogRunOutcome
    let command: String

    var statusLabel: String {
        switch outcome {
        case .running: "运行中"
        case .succeeded: "已完成"
        case .stopped: "已停止"
        case .failed: exitCode.map { "失败（\($0)）" } ?? "失败"
        case .interrupted: "已中断"
        }
    }
}

enum LogRunOutcome: String, Codable {
    case running
    case succeeded
    case stopped
    case failed
    case interrupted
}
