import Foundation

struct ExternalServiceControlRequest {
    let serviceID: UUID
    let identity: ExternalProcessIdentity
    let port: Int?
    let relatedPorts: [Int]
    let processName: String
    let action: ExternalProcessAction
}

extension ExternalProcessAction {
    var title: String {
        switch self {
        case .pause: "暂停"
        case .resume: "继续"
        case .stop: "停止"
        }
    }

    var systemImage: String {
        switch self {
        case .pause: "pause.fill"
        case .resume: "play.fill"
        case .stop: "stop.fill"
        }
    }
}
