import AppKit
import ServiceManagerCore
import SwiftUI

// MARK: - 编辑草稿

struct ServiceDraft {
    var originalID: String?
    var id: String = ""
    var name: String = ""
    var command: String = ""
    var stopCommand: String = ""
    var workingDirectory: String = NSHomeDirectory()
    var webURL: String = ""
    var groupID: String = ""
    var autoStart: Bool = false
    var restartOnCrash: Bool = false
    var environmentText: String = ""
    var notes: String = ""
    var createdAt: Date = Date()

    init() {}

    init(config: ServiceConfig) {
        originalID = config.id
        id = config.id
        name = config.name
        command = config.command
        stopCommand = config.stopCommand
        workingDirectory = config.workingDirectory
        webURL = config.webURL
        groupID = config.groupID ?? ""
        autoStart = config.autoStart
        restartOnCrash = config.restartOnCrash
        environmentText = config.environment.keys.sorted()
            .map { "\($0)=\(config.environment[$0] ?? "")" }
            .joined(separator: "\n")
        notes = config.notes
        createdAt = config.createdAt
    }
}

private enum DraftError: LocalizedError {
    case invalidEnvironment(String)

    var errorDescription: String? {
        switch self {
        case .invalidEnvironment(let line):
            return L("环境变量格式错误：%@（应为 KEY=VALUE）", line)
        }
    }
}

// MARK: - 服务编辑

struct ServiceEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ServiceStore
    @EnvironmentObject private var runtime: ServiceRuntime

    let isNew: Bool

    @State private var draft: ServiceDraft
    @State private var errorMessage: String?

    init(draft: ServiceDraft, isNew: Bool) {
        self.isNew = isNew
        _draft = State(initialValue: draft)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L(isNew ? "添加服务" : "编辑服务"))
                    .font(.title3.bold())
                Spacer()
                Button(L("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                Form {
                    Section(header: Text(L("基本信息"))) {
                        TextField(L("服务名称"), text: $draft.name, prompt: Text(L("例如：本地 API")))
                            .textFieldStyle(.roundedBorder)

                        TextField(L("唯一标识"), text: $draft.id, prompt: Text(L("例如：my-api")))
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.body, design: .monospaced))
                            .disabled(!isNew)

                        Text(L(isNew
                             ? "唯一标识用于 API 调用与日志文件名，仅允许字母、数字、点、下划线、短横线，创建后不可修改。"
                             : "唯一标识创建后不可修改，如需更换请新建服务。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Section(header: Text(L("命令与目录"))) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("启动命令"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $draft.command)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 64)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .strokeBorder(Color.primary.opacity(0.12))
                                        )
                                )
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(L("停止命令（可选）"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextEditor(text: $draft.stopCommand)
                                .font(.system(size: 12, design: .monospaced))
                                .frame(height: 50)
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(nsColor: .textBackgroundColor))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 6)
                                                .strokeBorder(Color.primary.opacity(0.12))
                                        )
                                )
                            Text(L("留空时默认向进程组发送 SIGTERM，3 秒后强制结束。"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            TextField(L("工作目录（绝对路径）"), text: $draft.workingDirectory)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.body, design: .monospaced))
                            Button(L("选择…")) { chooseDirectory() }
                        }

                        Text(L("必须是已存在的绝对路径（以 / 开头），例如 /Users/you/code/api；不接受 ~ 或相对路径。"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)

                        TextField(
                            L("访问地址（可选）"),
                            text: $draft.webURL,
                            prompt: Text("https://localhost:3000")
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))

                        Text(L("服务运行时，列表与任务栏面板会显示打开图标，点击即可用浏览器访问该地址。"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Section(header: Text(L("分组与启动规则"))) {
                        Picker(L("所属分组"), selection: $draft.groupID) {
                            Text(L("未分组")).tag("")
                            ForEach(store.groups) { group in
                                Text(group.name).tag(group.id)
                            }
                        }

                        Toggle(L("应用启动时自动启动"), isOn: $draft.autoStart)
                        Toggle(L("异常退出后自动重启（最多 5 次）"), isOn: $draft.restartOnCrash)
                    }

                    Section(header: Text(L("环境变量"))) {
                        TextEditor(text: $draft.environmentText)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(height: 70)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .background(
                                RoundedRectangle(cornerRadius: 6)
                                    .fill(Color(nsColor: .textBackgroundColor))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .strokeBorder(Color.primary.opacity(0.12))
                                    )
                            )
                        Text(L("每行一个，格式 KEY=VALUE，例如 PORT=3000。"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Section(header: Text(L("备注"))) {
                        TextField(L("备注（可选）"), text: $draft.notes)
                            .textFieldStyle(.roundedBorder)
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.callout)
                                .foregroundStyle(.red)
                        }
                    }
                }
                .formStyle(.grouped)
                .padding(.horizontal, 8)
            }

            Divider()

            HStack {
                if !isNew {
                    Button(L("查看日志")) {
                        model.route = .logs(draft.id)
                    }
                }
                Spacer()
                Button(L("取消")) { dismiss() }
                Button(L(isNew ? "添加" : "保存")) { save() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 620, height: 700)
    }

    private func chooseDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = L("选择")
        if panel.runModal() == .OK, let url = panel.url {
            draft.workingDirectory = url.path
        }
    }

    private func save() {
        do {
            let environment = try parsedEnvironment()
            let config = ServiceConfig(
                id: draft.originalID ?? draft.id,
                name: draft.name,
                command: draft.command,
                stopCommand: draft.stopCommand,
                workingDirectory: draft.workingDirectory,
                webURL: draft.webURL.trimmingCharacters(in: .whitespacesAndNewlines),
                groupID: draft.groupID.isEmpty ? nil : draft.groupID,
                autoStart: draft.autoStart,
                restartOnCrash: draft.restartOnCrash,
                environment: environment,
                notes: draft.notes,
                createdAt: draft.createdAt
            )

            if isNew {
                try store.addService(config)
                model.showToast(L("已添加服务：%@", config.name))
            } else {
                try store.updateService(config)
                model.showToast(L("已保存服务：%@（运行中的服务需重启后生效）", config.name))
            }
            runtime.refresh(id: config.id)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func parsedEnvironment() throws -> [String: String] {
        var result: [String: String] = [:]
        for rawLine in draft.environmentText.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let separator = line.firstIndex(of: "=") else {
                throw DraftError.invalidEnvironment(line)
            }
            let key = String(line[..<separator]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else {
                throw DraftError.invalidEnvironment(line)
            }
            result[key] = value
        }
        return result
    }
}
