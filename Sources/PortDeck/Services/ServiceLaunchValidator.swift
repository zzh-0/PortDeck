import Darwin
import Foundation

protocol ServiceLaunchValidating: Sendable {
    func validate(_ service: ManagedService) throws
}

struct ResolvedServiceLaunch: Sendable {
    let workingDirectory: URL
    let executable: URL
    let environment: [String: String]
}

protocol ServiceLaunchFileSystem: Sendable {
    func isDirectory(_ path: String) -> Bool
    func isReadableAndSearchableDirectory(_ path: String) -> Bool
    func isExecutableFile(_ path: String) -> Bool
    func shebang(at path: String) -> [String]?
    func defaultNodeBin() -> String?
}

extension ServiceLaunchFileSystem {
    func shebang(at path: String) -> [String]? { nil }
    func defaultNodeBin() -> String? { nil }
}

struct LocalServiceLaunchFileSystem: ServiceLaunchFileSystem {
    var nvmDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".nvm")

    func isDirectory(_ path: String) -> Bool {
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &directory) && directory.boolValue
    }

    func isReadableAndSearchableDirectory(_ path: String) -> Bool {
        isDirectory(path) && access(path, R_OK | X_OK) == 0
    }

    func isExecutableFile(_ path: String) -> Bool {
        !isDirectory(path) && FileManager.default.isExecutableFile(atPath: path)
    }

    func shebang(at path: String) -> [String]? {
        guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else { return nil }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 4096), bytes.starts(with: [35, 33]),
              let firstLine = String(bytes: bytes.prefix(while: { $0 != 10 }), encoding: .utf8) else { return nil }
        return firstLine.dropFirst(2).split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\r" }).map(String.init)
    }

    // Finder does not run nvm's shell setup. Read the user's default alias only,
    // never a project's .nvmrc or an executable shell profile.
    func defaultNodeBin() -> String? {
        let versions = nvmDirectory.appendingPathComponent("versions/node")
        guard let prefix = defaultNodeVersion(),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: versions.path) else { return nil }
        let candidates = entries.filter { name in
            guard name.hasPrefix("v"), let numbers = Self.versionComponents(String(name.dropFirst())) else { return false }
            return numbers.count == 3 && numbers.starts(with: prefix)
        }
        guard let version = candidates.max(by: { $0.compare($1, options: .numeric) == .orderedAscending }) else {
            return nil
        }
        let bin = versions.appendingPathComponent(version).appendingPathComponent("bin")
        let canonicalRoot = nvmDirectory.resolvingSymlinksInPath()
        guard !bin.path.contains(":"), isReadableAndSearchableDirectory(bin.path),
              bin.resolvingSymlinksInPath().path == canonicalRoot.appendingPathComponent("versions/node/\(version)/bin").path,
              isExecutableFile(bin.appendingPathComponent("node").path) else { return nil }
        return bin.path
    }

    private func defaultNodeVersion() -> [Int]? {
        let aliases = nvmDirectory.appendingPathComponent("alias")
        var alias = "default"
        // nvm typically maps default -> lts/* -> lts/<name> -> vX.Y.Z.
        for _ in 0..<8 {
            let file = aliases.appendingPathComponent(alias)
            guard let attributes = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  attributes.isRegularFile == true, let size = attributes.fileSize, size <= 256,
                  let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if value == "node" || value == "stable" { return [] }
            if let numbers = Self.versionComponents(value.hasPrefix("v") ? String(value.dropFirst()) : value) {
                return numbers
            }
            let name = value.hasPrefix("lts/") ? value.dropFirst(4) : value[...]
            let validName = !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
            guard value == "lts/*" || validName else { return nil }
            alias = value
        }
        return nil
    }

    private static func versionComponents(_ text: String) -> [Int]? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return nil }
        var components: [Int] = []
        for part in parts {
            guard let number = Int(part), String(number) == part, number >= 0 else { return nil }
            components.append(number)
        }
        return components
    }
}

struct DefaultServiceLaunchValidator: ServiceLaunchValidating {
    var inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment
    var fileSystem: any ServiceLaunchFileSystem = LocalServiceLaunchFileSystem()

    func validate(_ service: ManagedService) throws {
        _ = try ServiceLaunchResolution.resolve(
            service, inheritedEnvironment: inheritedEnvironment, fileSystem: fileSystem
        )
    }
}

/// Shared by preflight and the launcher so both resolve the exact same command.
enum ServiceLaunchResolution {
    static func resolve(
        _ service: ManagedService,
        inheritedEnvironment: [String: String] = ProcessInfo.processInfo.environment,
        fileSystem: any ServiceLaunchFileSystem = LocalServiceLaunchFileSystem()
    ) throws -> ResolvedServiceLaunch {
        if let port = service.expectedPort, !(1...65535).contains(port) {
            throw ServiceLaunchValidationError.invalidPort(port)
        }
        guard service.workingDirectory.hasPrefix("/") else {
            throw ServiceLaunchValidationError.invalidWorkingDirectory(service.workingDirectory)
        }
        let directory = URL(fileURLWithPath: service.workingDirectory, isDirectory: true).standardizedFileURL
        guard fileSystem.isReadableAndSearchableDirectory(directory.path) else {
            throw ServiceLaunchValidationError.invalidWorkingDirectory(directory.path)
        }
        guard !service.executable.isEmpty, !service.executable.utf8.contains(0),
              service.arguments.allSatisfy({ !$0.utf8.contains(0) }),
              service.environment.allSatisfy({ !$0.key.isEmpty && !$0.key.contains("=") && !$0.key.utf8.contains(0) && !$0.value.utf8.contains(0) }) else {
            throw ServiceLaunchValidationError.invalidCommand
        }
        var environment = environment(for: service.environment, inherited: inheritedEnvironment, fileSystem: fileSystem)
        func find(_ command: String) throws -> URL {
            try resolveExecutable(command, directory: directory, environment: environment, fileSystem: fileSystem)
        }
        func resolveCommand(_ command: String) throws -> URL {
            do {
                return try find(command)
            } catch {
                // Keep explicit PATH and existing toolchains authoritative. In particular,
                // do not pair nvm's npm with another installation's node via its shebang.
                guard service.environment["PATH"] == nil,
                      ["node", "npm", "npx", "corepack", "pnpm", "yarn"].contains(command),
                      command == "node" || (try? find("node")) == nil,
                      let bin = fileSystem.defaultNodeBin() else { throw error }
                let path = environment["PATH"] ?? ""
                environment["PATH"] = path.isEmpty ? bin : path + ":" + bin
                return try find(command)
            }
        }
        let executable = try resolveCommand(service.executable)
        // /usr/bin/env is an explicit interpreter dispatcher, not a shell.
        var interpreter = executable
        if executable.path == "/usr/bin/env", let command = service.arguments.first, !command.hasPrefix("-"), !command.contains("=") {
            interpreter = try resolveCommand(command)
        }
        if let shebang = fileSystem.shebang(at: executable.path) {
            guard let command = shebang.first else { throw ServiceLaunchValidationError.invalidCommand }
            // The kernel resolves a shebang path directly; it does not search PATH.
            interpreter = try resolveExecutable(path(command, relativeTo: directory).path, directory: directory, environment: environment, fileSystem: fileSystem)
            if interpreter.path == "/usr/bin/env", let command = shebang.dropFirst().first,
               !command.hasPrefix("-"), !command.contains("=") {
                interpreter = try resolveCommand(command)
            }
        }

        for key in ["VIRTUAL_ENV", "CONDA_PREFIX", "PYTHONHOME"] {
            guard let value = service.environment[key] else { continue }
            let prefix = path(value, relativeTo: directory)
            let requiredSubdirectory = key == "PYTHONHOME" ? "lib" : "bin"
            guard !value.isEmpty, fileSystem.isReadableAndSearchableDirectory(prefix.path),
                  fileSystem.isReadableAndSearchableDirectory(prefix.appendingPathComponent(requiredSubdirectory).path) else {
                throw ServiceLaunchValidationError.invalidEnvironment(key, value)
            }
            if key == "VIRTUAL_ENV" {
                let python = prefix.appendingPathComponent("bin/python").path
                let python3 = prefix.appendingPathComponent("bin/python3").path
                guard fileSystem.isExecutableFile(python) || fileSystem.isExecutableFile(python3) else {
                    throw ServiceLaunchValidationError.invalidEnvironment(key, value)
                }
            }
            // Setting VIRTUAL_ENV alone does not activate it. Catch the common case
            // where a configured Python command would silently run another environment.
            if key != "PYTHONHOME", interpreter.lastPathComponent.hasPrefix("python"),
               !interpreter.path.hasPrefix(prefix.path + "/") {
                throw ServiceLaunchValidationError.interpreterOutsideEnvironment(key, value, interpreter.path)
            }
        }
        return ResolvedServiceLaunch(workingDirectory: directory, executable: executable, environment: environment)
    }

    static func environment(
        for overrides: [String: String],
        inherited: [String: String] = ProcessInfo.processInfo.environment,
        fileSystem: any ServiceLaunchFileSystem = LocalServiceLaunchFileSystem()
    ) -> [String: String] {
        var environment = inherited
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let preferred = ["/opt/homebrew/bin", "/usr/local/bin", "\(home)/.pyenv/shims", "\(home)/.pyenv/bin"]
        let paths = preferred + (inherited["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin").split(separator: ":").map(String.init)
        environment["PATH"] = paths.filter { fileSystem.isDirectory($0) }
            .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: ":")
        return environment.merging(overrides) { _, new in new }
    }

    static func resolveExecutable(
        _ command: String,
        directory: URL,
        environment: [String: String],
        fileSystem: any ServiceLaunchFileSystem = LocalServiceLaunchFileSystem()
    ) throws -> URL {
        if command.contains("/") {
            let candidate = path(command, relativeTo: directory)
            guard fileSystem.isExecutableFile(candidate.path) else {
                throw ServiceLaunchValidationError.executableUnavailable(command)
            }
            return candidate
        }
        for entry in (environment["PATH"] ?? "").split(separator: ":", omittingEmptySubsequences: false) {
            let candidate = path(String(entry), relativeTo: directory).appendingPathComponent(command).standardizedFileURL
            if fileSystem.isExecutableFile(candidate.path) { return candidate }
        }
        throw ServiceLaunchValidationError.executableUnavailable(command)
    }

    private static func path(_ value: String, relativeTo directory: URL) -> URL {
        (value.hasPrefix("/") ? URL(fileURLWithPath: value) : directory.appendingPathComponent(value)).standardizedFileURL
    }
}

enum ServiceLaunchValidationError: LocalizedError, Equatable {
    case invalidPort(Int)
    case invalidWorkingDirectory(String)
    case invalidCommand
    case executableUnavailable(String)
    case invalidEnvironment(String, String)
    case interpreterOutsideEnvironment(String, String, String)

    var errorDescription: String? {
        switch self {
        case .invalidPort(let port):
            "端口 \(port) 无效。请在服务设置中填写 1 到 65535 之间的端口。"
        case .invalidWorkingDirectory(let path):
            "工作目录不存在或无法读取/进入：\(path)。请在服务设置中选择可访问的项目目录。"
        case .invalidCommand:
            "启动命令或环境变量无效。请检查可执行文件、参数和环境变量名称。"
        case .executableUnavailable(let command):
            "找不到可执行文件或没有执行权限：\(command)。请配置完整路径或修改服务的 PATH；PortDeck 不会自动安装依赖。"
        case .invalidEnvironment(let key, let value):
            "\(key) 指向的环境不可用：\(value)。请修正环境目录和解释器路径，或移除该配置。"
        case .interpreterOutsideEnvironment(let key, let value, let interpreter):
            "Python 解释器 \(interpreter) 不属于 \(key)=\(value)。请使用该环境 bin 目录中的解释器完整路径或修改 PATH。"
        }
    }
}
