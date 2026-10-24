import Foundation

struct ParsedLaunchCommand: Equatable {
    let workingDirectory: String
    let executable: String
    let arguments: [String]
}
