import AppKit
import SwiftUI

struct ServiceEditorView: View {
    @Environment(\.dismiss) private var dismiss
    private let originalID: UUID
    private let onSave: (ManagedService) throws -> Void

    @State private var saveError: String?
    @State private var name: String
    @State private var workingDirectory: String
    @State private var executable: String
    @State private var argumentsText: String
    @State private var environmentText: String
    @State private var expectedPortText: String
    @State private var portLaunchMode: PortLaunchMode
    @State private var preferredScheme: WebScheme
    @State private var launchStepsText = ""
    @State private var importMessage: String?
    @State private var importSucceeded = false

    init(service: ManagedService?, onSave: @escaping (ManagedService) throws -> Void) {
        let service = service ?? ManagedService(
            name: "",
            workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path,
            executable: "npm",
            arguments: ["run", "dev"]
        )
        originalID = service.id
        self.onSave = onSave
        _name = State(initialValue: service.name)
        _workingDirectory = State(initialValue: service.workingDirectory)
        _executable = State(initialValue: service.executable)
        _argumentsText = State(initialValue: service.arguments.joined(separator: "\n"))
        _environmentText = State(initialValue: service.environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "\n"))
        _expectedPortText = State(initialValue: service.expectedPort.map(String.init) ?? "")
        _portLaunchMode = State(initialValue: service.effectivePortLaunchMode)
        _preferredScheme = State(initialValue: service.preferredScheme)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("快速导入") {
                    LabeledContent("启动步骤") {
                        TextEditor(text: $launchStepsText)
                            .font(.system(.body, design: .monospaced))
                            .multilineTextAlignment(.leading)
                            .frame(minHeight: 66)
                            .overlay(alignment: .topLeading) {
                                if launchStepsText.isEmpty {
                                    Text("cd /path/to/project\npython3 server.py")
                                        .foregroundStyle(.tertiary)
                                        .padding(.top, 8)
                                        .padding(.leading, 5)
                                        .allowsHitTesting(false)
                                }
                            }
                    }

                    if let importMessage {
                        Label(
                            importMessage,
                            systemImage: importSucceeded ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(importSucceeded ? Color.green : Color.orange)
                    }

                    Text("粘贴后自动拆分工作目录、可执行文件和参数；不会执行粘贴内容。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("服务配置") {
                TextField("名称", text: $name)

                LabeledContent("工作目录") {
                    HStack {
                        TextField("", text: $workingDirectory, prompt: Text("/path/to/project"))
                            .labelsHidden()
                        Button {
                            chooseDirectory()
                        } label: {
                            Image(systemName: "folder")
                        }
                        .help("选择目录")
                    }
                }

                TextField("可执行文件", text: $executable, prompt: Text("npm 或 /usr/bin/python3"))

                LabeledContent("参数") {
                    TextEditor(text: $argumentsText)
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 90)
                        .overlay(alignment: .topLeading) {
                            if argumentsText.isEmpty {
                                Text("每行一个参数")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                LabeledContent("环境变量") {
                    TextEditor(text: $environmentText)
                        .font(.system(.body, design: .monospaced))
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 72)
                        .overlay(alignment: .topLeading) {
                            if environmentText.isEmpty {
                                Text("每行 KEY=VALUE")
                                    .foregroundStyle(.tertiary)
                                    .padding(.top, 8)
                                    .padding(.leading, 5)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                LabeledContent("启动端口") {
                    TextField("自动发现", text: $expectedPortText)
                        .frame(width: 140)
                        .textFieldStyle(.roundedBorder)
                }

                Picker("端口传递方式", selection: $portLaunchMode) {
                    ForEach(PortLaunchMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .disabled(expectedPortText.isEmpty)

                Text(expectedPortText.isEmpty ? "未配置端口时直接执行原命令并自动发现监听端口。" : portLaunchMode.explanation)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if !expectedPortText.isEmpty {
                    LabeledContent("命令预览") {
                        Text(commandPreview)
                            .font(.body.monospaced())
                            .textSelection(.enabled)
                    }
                }

                Picker("网页协议", selection: $preferredScheme) {
                    ForEach(WebScheme.allCases) { scheme in
                        Text(scheme.displayName).tag(scheme)
                    }
                }
                }
            }
            .formStyle(.grouped)
            .onChange(of: launchStepsText) { _, newValue in
                importLaunchSteps(newValue)
            }

            Divider()

            HStack {
                if let message = validationMessage ?? saveError {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        try onSave(makeService())
                        dismiss()
                    } catch {
                        saveError = "保存失败：\(error.localizedDescription)"
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(validationMessage != nil)
            }
            .padding()
        }
        .frame(width: 600, height: 610)
    }

    private var validationMessage: String? {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "请填写服务名称" }
        guard !executable.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "请填写可执行文件" }
        guard workingDirectory.hasPrefix("/"),
              LocalServiceLaunchFileSystem().isReadableAndSearchableDirectory(workingDirectory) else {
            return "请选择可访问的工作目录"
        }
        if !expectedPortText.isEmpty {
            guard let port = Int(expectedPortText), (1...65_535).contains(port) else {
                return "端口应为 1 到 65535，留空可自动发现"
            }
        }
        return environment.error
    }

    private func makeService() -> ManagedService {
        ManagedService(
            id: originalID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            workingDirectory: workingDirectory,
            executable: executable.trimmingCharacters(in: .whitespacesAndNewlines),
            arguments: argumentsText.split(whereSeparator: \.isNewline).map(String.init),
            environment: environment.values,
            expectedPort: Int(expectedPortText),
            portLaunchMode: expectedPortText.isEmpty ? nil : portLaunchMode,
            preferredScheme: preferredScheme
        )
    }

    private var commandPreview: String {
        let service = makeService()
        let options = ServiceLaunchOptions(
            port: service.expectedPort,
            portMode: service.effectivePortLaunchMode
        )
        return options.commandPreview(for: service)
    }

    private var environment: (values: [String: String], error: String?) {
        var result: [String: String] = [:]
        for (index, line) in environmentText.components(separatedBy: "\n").enumerated() {
            if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let first = parts.first,
                  !first.trimmingCharacters(in: .whitespaces).isEmpty else {
                return (result, "环境变量第 \(index + 1) 行应为 KEY=VALUE")
            }
            let key = first.trimmingCharacters(in: .whitespaces)
            guard result[key] == nil else { return (result, "环境变量第 \(index + 1) 行的名称重复") }
            result[key] = String(parts[1])
        }
        return (result, nil)
    }

    private func importLaunchSteps(_ value: String) {
        guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            importMessage = nil
            return
        }

        do {
            let parsed = try LaunchCommandParser.parse(value, baseDirectory: workingDirectory)
            workingDirectory = parsed.workingDirectory
            executable = parsed.executable
            argumentsText = parsed.arguments.joined(separator: "\n")
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                name = URL(fileURLWithPath: parsed.workingDirectory).lastPathComponent
            }
            importSucceeded = true
            importMessage = "已识别启动配置"
        } catch {
            importSucceeded = false
            importMessage = error.localizedDescription
        }
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            workingDirectory = url.path
        }
    }
}
