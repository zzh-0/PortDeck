import Foundation

enum LaunchCommandParser {
    static func parse(_ input: String, baseDirectory: String) throws -> ParsedLaunchCommand {
        let lines = input
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        guard !lines.isEmpty else { throw LaunchCommandParseError.empty }
        guard lines.count <= 2 else { throw LaunchCommandParseError.tooManyCommands }

        var workingDirectory = baseDirectory
        var commandLine: String

        if lines[0].hasPrefix("cd ") || lines[0] == "cd" {
            guard lines.count == 2 else { throw LaunchCommandParseError.missingCommand }
            let directoryTokens = try tokenize(lines[0])
            guard directoryTokens.count == 2, directoryTokens[0] == "cd" else {
                throw LaunchCommandParseError.invalidDirectory
            }
            workingDirectory = resolveDirectory(directoryTokens[1], relativeTo: baseDirectory)
            commandLine = lines[1]
        } else {
            guard lines.count == 1 else { throw LaunchCommandParseError.tooManyCommands }
            commandLine = lines[0]
        }

        let tokens = try tokenize(commandLine)
        guard let executable = tokens.first else { throw LaunchCommandParseError.missingCommand }
        return ParsedLaunchCommand(
            workingDirectory: workingDirectory,
            executable: executable,
            arguments: Array(tokens.dropFirst())
        )
    }

    static func tokenize(_ input: String) throws -> [String] {
        if input.contains("$(") || input.contains("`") {
            throw LaunchCommandParseError.unsupportedShellSyntax
        }

        var tokens: [String] = []
        var token = ""
        var quote: Character?
        var escaping = false

        func finishToken() {
            if !token.isEmpty {
                tokens.append(token)
                token = ""
            }
        }

        for character in input {
            if escaping {
                token.append(character)
                escaping = false
                continue
            }
            if character == "\\" && quote != "'" {
                escaping = true
                continue
            }
            if let activeQuote = quote {
                if character == activeQuote {
                    quote = nil
                } else {
                    token.append(character)
                }
                continue
            }
            if character == "'" || character == "\"" {
                quote = character
            } else if character.isWhitespace {
                finishToken()
            } else {
                token.append(character)
            }
        }

        guard quote == nil, !escaping else { throw LaunchCommandParseError.unclosedQuote }
        finishToken()

        let unsupported = Set(["&&", "||", ";", "|", ">", ">>", "<"])
        guard tokens.allSatisfy({ !unsupported.contains($0) }) else {
            throw LaunchCommandParseError.unsupportedShellSyntax
        }
        return tokens
    }

    private static func resolveDirectory(_ path: String, relativeTo baseDirectory: String) -> String {
        let expanded = NSString(string: path).expandingTildeInPath
        if expanded.hasPrefix("/") {
            return URL(fileURLWithPath: expanded).standardizedFileURL.path
        }
        return URL(fileURLWithPath: baseDirectory, isDirectory: true)
            .appendingPathComponent(expanded)
            .standardizedFileURL.path
    }
}

enum LaunchCommandParseError: LocalizedError {
    case empty
    case tooManyCommands
    case missingCommand
    case invalidDirectory
    case unclosedQuote
    case unsupportedShellSyntax

    var errorDescription: String? {
        switch self {
        case .empty: "请粘贴启动命令。"
        case .tooManyCommands: "首版只支持一条 cd 和一条启动命令。"
        case .missingCommand: "cd 后面还需要一条启动命令。"
        case .invalidDirectory: "无法识别 cd 路径。"
        case .unclosedQuote: "命令中的引号或转义符没有闭合。"
        case .unsupportedShellSyntax: "不支持管道、重定向、命令替换或复合 Shell 命令。"
        }
    }
}
