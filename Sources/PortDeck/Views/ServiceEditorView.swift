import AppKit
import SwiftUI

struct ServiceEditorView: View {
    @Environment(\.dismiss) private var dismiss
    private let originalID: UUID
    private let onSave: (ManagedService) -> Void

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

    init(service: ManagedService?, onSave: @escaping (ManagedService) -> Void) {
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
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    onSave(makeService())
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!isValid)
            }
            .padding()
        }
        .frame(width: 620, height: 720)
    }

    private var isValid: Bool {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !workingDirectory.isEmpty,
              !executable.isEmpty else { return false }
        guard FileManager.default.fileExists(atPath: workingDirectory) else { return false }
        if expectedPortText.isEmpty { return true }
        guard let port = Int(expectedPortText) else { return false }
        return (1...65_535).contains(port)
    }

    private func makeService() -> ManagedService {
        ManagedService(
            id: originalID,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            workingDirectory: workingDirectory,
            executable: executable.trimmingCharacters(in: .whitespacesAndNewlines),
            arguments: argumentsText.split(whereSeparator: \.isNewline).map(String.init),
            environment: parseEnvironment(),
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

    private func parseEnvironment() -> [String: String] {
        var result: [String: String] = [:]
        for line in environmentText.split(whereSeparator: \.isNewline) {
            guard let separator = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...])
            if !key.isEmpty { result[key] = value }
        }
        return result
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
