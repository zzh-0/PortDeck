import Foundation

struct ServiceLogRun: Codable, Identifiable, Hashable {
    let id: UUID
    let serviceID: UUID
    let startedAt: Date
    var endedAt: Date?
    var exitCode: Int32?
    var outcome: LogRunOutcome
    let command: String

    // The terminal header already shows the command. Keep the original text for copy and disk.
    func outputBody(from text: String) -> String {
        let prompt = "$ " + command + "\n"
        guard text.hasPrefix(prompt) else { return text }
        return String(text.dropFirst(prompt.count))
    }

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

extension String {
    /// Bound the live tail even for a single long line or a UTF-8 scalar crossing the byte limit.
    mutating func appendLiveOutput(_ chunk: String) {
        append(chunk)
        let bytes = utf8
        let tail = bytes.suffix(1_024 * 1_024)
        var start = tail.startIndex
        if let newline = tail.indices.reversed().lazy.filter({ tail[$0] == 10 }).dropFirst(1_999).first {
            start = tail.index(after: newline)
        }
        while start < tail.endIndex, tail[start] & 0xC0 == 0x80 { start = tail.index(after: start) }
        if start != bytes.startIndex { self = String(decoding: tail[start...], as: UTF8.self) }
    }
}
