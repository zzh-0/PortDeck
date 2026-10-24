import Darwin
import Foundation

enum ExternalProcessAction: Equatable, Sendable {
    case pause
    case resume
    case stop
}

struct ExternalProcessIdentity: Equatable, Sendable {
    let processID: Int32
    let startSeconds: UInt64
    let startMicroseconds: UInt64
}

struct ExternalProcessSnapshot: Equatable, Sendable {
    let identity: ExternalProcessIdentity
    let isPaused: Bool
}

protocol ExternalProcessControlling: Sendable {
    func snapshot(processID: Int32) throws -> ExternalProcessSnapshot
    func send(_ action: ExternalProcessAction, to identity: ExternalProcessIdentity) throws
}

struct DefaultExternalProcessController: ExternalProcessControlling {
    func snapshot(processID: Int32) throws -> ExternalProcessSnapshot {
        guard processID > 1, processID != getpid() else {
            throw ExternalProcessControlError.protectedProcess(processID)
        }

        var info = proc_bsdinfo()
        let expectedSize = Int32(MemoryLayout<proc_bsdinfo>.size)
        errno = 0
        let bytesRead = proc_pidinfo(processID, PROC_PIDTBSDINFO, 0, &info, expectedSize)
        let errorCode = errno
        guard bytesRead == expectedSize else {
            if errorCode == ESRCH {
                throw ExternalProcessControlError.processUnavailable(processID)
            }
            throw ExternalProcessControlError.inspectionFailed(processID, errorCode)
        }
        guard info.pbi_uid == geteuid(), info.pbi_ruid == getuid() else {
            throw ExternalProcessControlError.differentUser(processID)
        }
        guard info.pbi_status != SZOMB else {
            throw ExternalProcessControlError.processUnavailable(processID)
        }

        return ExternalProcessSnapshot(
            identity: ExternalProcessIdentity(
                processID: processID,
                startSeconds: info.pbi_start_tvsec,
                startMicroseconds: info.pbi_start_tvusec
            ),
            isPaused: info.pbi_status == SSTOP
        )
    }

    func send(_ action: ExternalProcessAction, to identity: ExternalProcessIdentity) throws {
        let current = try verifiedSnapshot(for: identity)
        switch action {
        case .pause:
            try deliver(SIGSTOP, to: identity)
        case .resume:
            try deliver(SIGCONT, to: identity)
        case .stop:
            try deliver(SIGTERM, to: identity)
            if current.isPaused {
                // A stopped process cannot handle SIGTERM until it is continued.
                // Recheck its identity before sending the second signal as well.
                do {
                    try verifiedSnapshot(for: identity)
                    try deliver(SIGCONT, to: identity)
                } catch ExternalProcessControlError.processUnavailable {
                    // Another actor may have continued it and it already exited.
                }
            }
        }
    }

    @discardableResult
    private func verifiedSnapshot(for identity: ExternalProcessIdentity) throws -> ExternalProcessSnapshot {
        let current = try snapshot(processID: identity.processID)
        guard current.identity == identity else {
            throw ExternalProcessControlError.identityChanged(identity.processID)
        }
        return current
    }

    private func deliver(_ signal: Int32, to identity: ExternalProcessIdentity) throws {
        guard Darwin.kill(identity.processID, signal) == 0 else {
            let errorCode = errno
            if errorCode == ESRCH {
                throw ExternalProcessControlError.processUnavailable(identity.processID)
            }
            throw ExternalProcessControlError.signalFailed(identity.processID, errorCode)
        }
    }
}

enum ExternalProcessControlError: LocalizedError, Equatable {
    case protectedProcess(Int32)
    case differentUser(Int32)
    case processUnavailable(Int32)
    case identityChanged(Int32)
    case inspectionFailed(Int32, Int32)
    case signalFailed(Int32, Int32)

    var errorDescription: String? {
        switch self {
        case .protectedProcess(let processID):
            "不能控制系统保留进程或 PortDeck 自身（PID \(processID)）"
        case .differentUser(let processID):
            "不能控制其他用户的进程（PID \(processID)）"
        case .processUnavailable(let processID):
            "进程已退出或不存在（PID \(processID)），请刷新后重试"
        case .identityChanged(let processID):
            "进程已变化（PID \(processID)），为避免操作错误进程，请刷新后重试"
        case .inspectionFailed(let processID, let code):
            "无法读取进程信息（PID \(processID)）：\(systemMessage(for: code))"
        case .signalFailed(let processID, let code):
            "无法控制进程（PID \(processID)）：\(systemMessage(for: code))"
        }
    }

    private func systemMessage(for code: Int32) -> String {
        code == 0 ? "进程信息不完整" : String(cString: strerror(code))
    }
}
