import AppKit
import ServiceManagerCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ServiceStore

    @State private var portText = ""
    @State private var launchAtLogin = false
    @State private var tokenVisible = false
    @State private var errorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(L("设置"))
                    .font(.title3.bold())
                Spacer()
                Button(L("完成")) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            TabView {
                generalPage
                    .tabItem { Label(L("通用"), systemImage: "gearshape") }
                displayPage
                    .tabItem { Label(L("显示方式"), systemImage: "macwindow.on.rectangle") }
                monitorPage
                    .tabItem { Label(L("资源监控与预警"), systemImage: "gauge.with.dots.needle.67percent") }
                mcpPage
                    .tabItem { Label(L("AI Agent 接入（MCP）"), systemImage: "point.3.connected.trianglepath.dotted") }
                apiPage
                    .tabItem { Label(L("本地 API"), systemImage: "network") }
                dataPage
                    .tabItem { Label(L("数据与日志"), systemImage: "folder") }
                aboutPage
                    .tabItem { Label(L("关于"), systemImage: "info.circle") }
            }
            .padding(.horizontal, 8)
            .padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 6)
            }

            Divider()

            HStack {
                Text(L("Service Manager for Agent %@ · macOS 14+ · 本地运行", APIRouter.version))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
        }
        .frame(width: 760, height: 700)
        .onAppear {
            portText = String(store.settings.apiPort)
            launchAtLogin = model.launchAtLoginEnabled
        }
    }

    // MARK: - 通用

    private var generalPage: some View {
        Form {
            Section(header: Text(L("语言"))) {
                Picker(L("界面语言"), selection: Binding(
                    get: { store.settings.language },
                    set: { model.setLanguage($0) }
                )) {
                    ForEach(AppLanguage.allCases, id: \.self) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section(header: Text(L("外观"))) {
                Picker(L("显示外观"), selection: Binding(
                    get: { store.settings.appearance },
                    set: { model.setAppearance($0) }
                )) {
                    ForEach(AppAppearance.allCases, id: \.self) { appearance in
                        Text(L(appearance.displayName)).tag(appearance)
                    }
                }
                .pickerStyle(.radioGroup)
            }

            Section(header: Text(L("启动与退出"))) {
                Toggle(L("开机自动启动应用"), isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, newValue in
                        guard launchAtLogin != model.launchAtLoginEnabled else { return }
                        if let message = model.setLaunchAtLogin(newValue) {
                            errorMessage = L("设置开机启动失败：%@", message)
                            launchAtLogin = model.launchAtLoginEnabled
                        } else {
                            errorMessage = nil
                        }
                    }

                Toggle(L("退出应用时停止所有由本应用启动的服务"), isOn: Binding(
                    get: { store.settings.stopServicesOnQuit },
                    set: { newValue in
                        var settings = store.settings
                        settings.stopServicesOnQuit = newValue
                        store.updateSettings(settings)
                    }
                ))

                Text(L("关闭主窗口后应用继续驻留，已启动的服务保持运行；在终端等应用外部启动的服务不受此项影响。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 显示方式

    private var displayPage: some View {
        Form {
            Section(header: Text(L("应用图标位置"))) {
                Picker(L("显示方式"), selection: Binding(
                    get: { store.settings.displayMode },
                    set: { model.setDisplayMode($0) }
                )) {
                    ForEach(DisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)

                Text(displayModeHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(header: Text(L("菜单栏图标权限"))) {
                Text(L("macOS 26（Tahoe）起，第三方应用需在「系统设置 › 菜单栏 › 允许在菜单栏中显示」中开启后，菜单栏图标才会出现；若图标被拖出菜单栏，系统会自动关闭该开关。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Button(L("打开菜单栏设置")) { openMenuBarSettings() }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 资源监控与预警

    private var monitorPage: some View {
        Form {
            Section(header: Text(L("指标刷新"))) {
                LabeledContent(L("指标刷新间隔")) {
                    Stepper(value: Binding(
                        get: { store.settings.refreshInterval },
                        set: { model.updateRefreshInterval($0) }
                    ), in: 1...60) {
                        Text(L("每 %d 秒", store.settings.refreshInterval))
                            .monospacedDigit()
                    }
                    .fixedSize()
                }

                Text(L("主界面列表展示运行中服务的 CPU、GPU、内存占用与运行时长。GPU 为系统整体占用（macOS 不提供按进程统计），无法获取时显示「—」。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(header: Text(L("菜单栏状态显示"))) {
                Text(L("在顶部菜单栏显示系统整体占用，每项可独立开关并设置各自的刷新间隔。需在「显示方式」中保留菜单栏图标。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                ForEach(MenuBarMetricKind.allCases, id: \.self) { kind in
                    menuBarMetricRow(kind)
                }
            }

            Section(header: Text(L("预警规则"))) {
                Toggle(L("启用资源预警"), isOn: alertBinding(\.enabled))

                metricRuleRow(L("CPU 阈值"), keyPath: \.cpu)
                metricRuleRow(L("GPU 阈值"), keyPath: \.gpu)
                metricRuleRow(L("内存阈值"), keyPath: \.memory)

                LabeledContent(L("持续时间")) {
                    Stepper(value: alertBinding(\.durationSeconds), in: 5...3600, step: 5) {
                        Text(L("连续超过 %d 秒", store.settings.alert.durationSeconds))
                            .monospacedDigit()
                    }
                    .fixedSize()
                    .disabled(!store.settings.alert.enabled)
                }

                Text(L("指标连续超过阈值达到设定时长后提醒一次，恢复后自动解除；服务停止或重启会重置计时。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section(header: Text(L("提醒方式（可多选）"))) {
                Toggle(L("Dock 角标 / 菜单栏图标（预警时图标变红）"), isOn: alertBinding(\.channelDockBadge))
                Toggle(L("系统通知"), isOn: alertBinding(\.channelNotification))
                Toggle(L("Webhook 消息推送"), isOn: alertBinding(\.channelWebhook))

                if store.settings.alert.channelWebhook {
                    Picker(L("推送渠道"), selection: alertBinding(\.webhookKind)) {
                        ForEach(WebhookKind.allCases, id: \.self) { kind in
                            Text(kind.displayName).tag(kind)
                        }
                    }

                    TextField(
                        L("推送地址"),
                        text: alertBinding(\.webhookURL),
                        prompt: Text(store.settings.alert.webhookKind.placeholder)
                    )
                    .textFieldStyle(.roundedBorder)

                    Text(store.settings.alert.webhookKind.hint)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - AI Agent 接入（MCP）

    private var mcpPage: some View {
        Form {
            Section(header: Text(L("MCP 配置"))) {
                Text(L("复制下面的配置，粘贴到支持 MCP 的客户端（Cursor、Claude Desktop、Trae 等）的 MCP 配置中，即可用 MCP 工具注册、启停和查看服务。配置不含 Token，smctl 会自动读取本机 Token。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(mcpConfig)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.primary.opacity(0.08))
                            )
                    )

                HStack(spacing: 8) {
                    Button(L("复制 MCP 配置")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(mcpConfig, forType: .string)
                        model.showToast(L("MCP 配置已复制到剪贴板"))
                    }
                    Text(L("应用需保持运行；命令路径固定在不含空格的目录中，改名、移动或重新安装应用后依然可用"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Text(L("MCP 工具：list_services、start_service、stop_service、restart_service、add_service、remove_service、get_logs、get_metrics"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 本地 API

    private var apiPage: some View {
        Form {
            Section(header: Text(L("连接信息"))) {
                LabeledContent(L("监听端口")) {
                    HStack(spacing: 8) {
                        TextField("", text: $portText, prompt: Text("47821"))
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 90)
                            .font(.system(.body, design: .monospaced))
                        Button(L("应用")) { applyPort() }
                    }
                }

                LabeledContent(L("状态")) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(model.apiStatusColor)
                            .frame(width: 7, height: 7)
                        Text(model.apiStatusText)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent(L("地址")) {
                    Text(model.apiBaseURL)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                }

                LabeledContent("Token") {
                    HStack(spacing: 6) {
                        Text(tokenVisible ? model.token : "••••••••••••••••")
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                        Button(L(tokenVisible ? "隐藏" : "显示")) { tokenVisible.toggle() }
                            .controlSize(.small)
                        Button(L("复制")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(model.token, forType: .string)
                            model.showToast(L("Token 已复制到剪贴板"))
                        }
                        .controlSize(.small)
                        Button(L("重置")) {
                            model.regenerateToken()
                            errorMessage = nil
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section(header: Text(L("调用示例"))) {
                Text(L("API 仅监听 127.0.0.1，所有请求需携带 X-API-Token。AI Agent 可通过该接口注册、移除、启停服务。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(L("注册规则：id 为 2-64 位字母/数字/.-_ 且全局唯一；command 必填；workingDirectory 必填且必须是已存在的绝对路径（不接受 ~ 或相对路径）；group 可填分组 ID 或名称，不存在时自动创建。"))
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Text(curlExample)
                    .font(.system(size: 10, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 6)
                            .fill(Color(nsColor: .textBackgroundColor))
                            .overlay(
                                RoundedRectangle(cornerRadius: 6)
                                    .strokeBorder(Color.primary.opacity(0.08))
                            )
                    )
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 数据与日志

    private var dataPage: some View {
        Form {
            Section(header: Text(L("存储位置"))) {
                LabeledContent(L("配置存储")) {
                    HStack(spacing: 8) {
                        Text(store.root.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(L("打开")) { NSWorkspace.shared.open(store.root) }
                            .controlSize(.small)
                    }
                }

                LabeledContent(L("日志目录")) {
                    HStack(spacing: 8) {
                        Text(store.logsDirectory.path)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button(L("打开")) { NSWorkspace.shared.open(store.logsDirectory) }
                            .controlSize(.small)
                    }
                }

                Text(L("服务配置以 state.json 保存在本机；每个服务的运行输出写入日志目录下的 <服务 id>.log。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - 关于

    private var aboutPage: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 56, height: 56)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("Service Manager for Agent")
                            .font(.headline)
                        Text(L("版本 %@ · macOS 14 及以上 · 完全本地运行", APIRouter.version))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(L("面向 AI Agent 的 macOS 本地服务管家：把散落在终端里的本地服务集中注册，一键启停、异常自动重启，并统一查看 CPU、GPU、内存与运行时长，支持资源预警与 AI Agent 接入。"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            Section(header: Text(L("能力"))) {
                aboutLine(L("服务管理"), L("启动 / 停止 / 重启、分组与置顶、批量操作、外部进程识别"))
                aboutLine(L("运行监控"), L("CPU / GPU / 内存 / 运行时长，每 %d 秒刷新", store.settings.refreshInterval))
                aboutLine(L("资源预警"), L("阈值 + 持续时间触发，支持 Dock 角标、系统通知、Webhook（企微 / 微信 / Bark）"))
                aboutLine(L("AI Agent"), L("本地 HTTP API、MCP stdio、smctl 命令行三种接入方式"))
                aboutLine(L("隐私"), L("配置、日志、Token 均保存在本机，不上传任何数据"))
            }

            Section(header: Text(L("数据目录"))) {
                Text(store.root.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: 显示方式说明

    private var displayModeHint: String {
        switch store.settings.displayMode {
        case .both:
            return L("Dock 与菜单栏图标同时显示：单击 Dock 图标打开主界面，单击菜单栏图标弹出运行中服务列表，右键均可显示主界面、服务列表与退出。")
        case .dock:
            return L("仅显示 Dock（任务栏）图标：单击图标打开主界面，右键显示服务列表、显示主界面与退出。")
        case .menuBar:
            return L("仅显示菜单栏图标：单击图标弹出运行中服务列表，右键显示主界面、服务列表与退出。")
        }
    }

    private func aboutLine(_ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.caption.bold())
                .frame(width: 56, alignment: .leading)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: 菜单栏设置

    /// 直达系统设置「菜单栏」页面，用于开启「允许在菜单栏中显示」
    private func openMenuBarSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: 菜单栏指标行

    private func menuBarMetricRow(_ kind: MenuBarMetricKind) -> some View {
        let setting = store.settings.menuBarMetrics[kind]
        return HStack(spacing: 12) {
            Toggle(L("显示 %@", kind.displayName), isOn: Binding(
                get: { store.settings.menuBarMetrics[kind].enabled },
                set: { value in
                    var metrics = store.settings.menuBarMetrics
                    metrics[kind].enabled = value
                    model.updateMenuBarMetrics(metrics)
                }
            ))
            .toggleStyle(.checkbox)

            Spacer()

            Stepper(value: Binding(
                get: { store.settings.menuBarMetrics[kind].refreshInterval },
                set: { value in
                    var metrics = store.settings.menuBarMetrics
                    metrics[kind].refreshInterval = min(max(value, 1), 60)
                    model.updateMenuBarMetrics(metrics)
                }
            ), in: 1...60) {
                Text(L("每 %d 秒", setting.refreshInterval))
                    .monospacedDigit()
                    .foregroundStyle(setting.enabled ? .primary : .secondary)
            }
            .fixedSize()
            .disabled(!setting.enabled)
        }
    }

    // MARK: 预警设置绑定

    private func alertBinding<T>(_ keyPath: WritableKeyPath<AlertSettings, T>) -> Binding<T> {
        Binding(
            get: { store.settings.alert[keyPath: keyPath] },
            set: { newValue in
                var alert = store.settings.alert
                alert[keyPath: keyPath] = newValue
                model.updateAlertSettings(alert)
            }
        )
    }

    // MARK: MCP 配置

    private var mcpCommandPath: String {
        AppModel.mcpCommandPath
    }

    private var mcpConfig: String {
        """
        {
          "mcpServers": {
            "service-manager": {
              "command": "\(mcpCommandPath)",
              "args": ["mcp"]
            }
          }
        }
        """
    }

    private func metricRuleRow(
        _ title: String,
        keyPath: WritableKeyPath<AlertSettings, MetricAlertRule>
    ) -> some View {
        let rule = store.settings.alert[keyPath: keyPath]
        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(
                get: { store.settings.alert[keyPath: keyPath].enabled },
                set: { value in
                    var alert = store.settings.alert
                    alert[keyPath: keyPath].enabled = value
                    model.updateAlertSettings(alert)
                }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .disabled(!store.settings.alert.enabled)

            Text(title)
                .frame(width: 70, alignment: .leading)
                .foregroundStyle(rule.enabled && store.settings.alert.enabled ? .primary : .secondary)

            Slider(value: Binding(
                get: { store.settings.alert[keyPath: keyPath].thresholdPercent },
                set: { value in
                    var alert = store.settings.alert
                    alert[keyPath: keyPath].thresholdPercent = (value / 5).rounded() * 5
                    model.updateAlertSettings(alert)
                }
            ), in: 10...100, step: 5)
            .disabled(!store.settings.alert.enabled || !rule.enabled)

            Text("\(Int(rule.thresholdPercent))%")
                .font(.system(.body, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }

    private var curlExample: String {
        let base = model.apiBaseURL
        return """
        # 查看所有服务状态（用上方「复制」获取真实 Token）
        curl -s -H "X-API-Token: <TOKEN>" \(base)/services

        # AI Agent 注册服务（workingDirectory 必须是已存在的绝对路径）
        curl -s -X POST -H "X-API-Token: <TOKEN>" -H "Content-Type: application/json" \\
          -d '{"id":"my-api","name":"My API","command":"npm run dev","workingDirectory":"/Users/you/code/api","group":"Web"}' \\
          \(base)/services

        # 启动 / 停止 / 移除
        curl -s -X POST -H "X-API-Token: <TOKEN>" \(base)/services/my-api/start
        curl -s -X POST -H "X-API-Token: <TOKEN>" \(base)/services/my-api/stop
        curl -s -X DELETE -H "X-API-Token: <TOKEN>" \(base)/services/my-api
        """
    }

    private func applyPort() {
        let trimmed = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = Int(trimmed) else {
            errorMessage = L("端口必须是数字")
            return
        }
        if model.updatePort(port) {
            errorMessage = nil
        }
    }
}
