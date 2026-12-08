import Foundation

// MARK: - 分组

public struct ServiceGroup: Codable, Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var createdAt: Date

    public init(id: String, name: String, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
    }

    private enum CodingKeys: String, CodingKey { case id, name, createdAt }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }
}

// MARK: - 服务配置

public struct ServiceConfig: Codable, Identifiable, Hashable, Sendable {
    /// 唯一标识（slug），同时用于 HTTP API 路由与日志文件名
    public var id: String
    public var name: String
    public var command: String
    public var stopCommand: String
    public var workingDirectory: String
    /// 服务访问地址（http/https），服务运行时可在列表点击打开
    public var webURL: String
    public var groupID: String?
    public var autoStart: Bool
    public var restartOnCrash: Bool
    public var environment: [String: String]
    public var notes: String
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: String,
        name: String,
        command: String,
        stopCommand: String = "",
        workingDirectory: String = NSHomeDirectory(),
        webURL: String = "",
        groupID: String? = nil,
        autoStart: Bool = false,
        restartOnCrash: Bool = false,
        environment: [String: String] = [:],
        notes: String = "",
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.stopCommand = stopCommand
        self.workingDirectory = workingDirectory
        self.webURL = webURL
        self.groupID = groupID
        self.autoStart = autoStart
        self.restartOnCrash = restartOnCrash
        self.environment = environment
        self.notes = notes
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, command, stopCommand, workingDirectory, webURL, groupID, group
        case autoStart, restartOnCrash, environment, notes, createdAt, updatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id
        command = try c.decodeIfPresent(String.self, forKey: .command) ?? ""
        stopCommand = try c.decodeIfPresent(String.self, forKey: .stopCommand) ?? ""
        workingDirectory = try c.decodeIfPresent(String.self, forKey: .workingDirectory) ?? NSHomeDirectory()
        webURL = try c.decodeIfPresent(String.self, forKey: .webURL) ?? ""
        groupID = try c.decodeIfPresent(String.self, forKey: .groupID)
            ?? c.decodeIfPresent(String.self, forKey: .group)
        autoStart = try c.decodeIfPresent(Bool.self, forKey: .autoStart) ?? false
        restartOnCrash = try c.decodeIfPresent(Bool.self, forKey: .restartOnCrash) ?? false
        environment = try c.decodeIfPresent([String: String].self, forKey: .environment) ?? [:]
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? createdAt
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(command, forKey: .command)
        try c.encode(stopCommand, forKey: .stopCommand)
        try c.encode(workingDirectory, forKey: .workingDirectory)
        try c.encode(webURL, forKey: .webURL)
        try c.encodeIfPresent(groupID, forKey: .groupID)
        try c.encode(autoStart, forKey: .autoStart)
        try c.encode(restartOnCrash, forKey: .restartOnCrash)
        try c.encode(environment, forKey: .environment)
        try c.encode(notes, forKey: .notes)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(updatedAt, forKey: .updatedAt)
    }

    public var expandedWorkingDirectory: String {
        (workingDirectory as NSString).expandingTildeInPath
    }

    /// 可打开的访问地址（仅接受 http/https）
    public var openableURL: URL? {
        let trimmed = webURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }
}

// MARK: - 设置

public enum DisplayMode: String, Codable, Sendable, CaseIterable {
    /// Dock 与菜单栏图标都显示
    case both
    /// 仅 Dock（任务栏）图标，不显示菜单栏图标
    case dock
    /// 仅菜单栏图标，不显示 Dock 图标
    case menuBar

    public var displayName: String {
        switch self {
        case .both: return L("Dock 与菜单栏")
        case .dock: return L("Dock（任务栏）")
        case .menuBar: return L("菜单栏")
        }
    }

    /// 是否显示 Dock 图标
    public var showsDockIcon: Bool {
        self != .menuBar
    }

    /// 是否显示菜单栏图标
    public var showsMenuBarIcon: Bool {
        self != .dock
    }
}

// MARK: - 界面语言

/// 界面显示语言，支持运行时切换
public enum AppLanguage: String, Codable, Sendable, CaseIterable {
    /// 跟随系统
    case system
    case zh
    case en

    /// 解析后的本地化代码（zh-Hans / en）
    public var resolvedCode: String {
        switch self {
        case .zh: return "zh-Hans"
        case .en: return "en"
        case .system:
            let code = Locale.preferredLanguages.first ?? "en"
            return code.hasPrefix("zh") ? "zh-Hans" : "en"
        }
    }

    public var locale: Locale {
        switch self {
        case .system: return .autoupdatingCurrent
        default: return Locale(identifier: resolvedCode)
        }
    }

    public var displayName: String {
        switch self {
        case .system: return L("跟随系统")
        case .zh: return "简体中文"
        case .en: return "English"
        }
    }
}

// MARK: - 设置

/// 界面外观
public enum AppAppearance: String, Codable, Sendable, CaseIterable {
    /// 跟随系统
    case system
    case light
    case dark

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }
}

public struct AppSettings: Codable, Hashable, Sendable {
    public var apiPort: Int
    public var stopServicesOnQuit: Bool
    public var displayMode: DisplayMode
    /// 界面显示语言
    public var language: AppLanguage
    /// 界面外观
    public var appearance: AppAppearance
    /// 主界面指标刷新间隔（秒）
    public var refreshInterval: Int
    /// 资源占用预警设置
    public var alert: AlertSettings
    /// 菜单栏系统指标显示设置
    public var menuBarMetrics: MenuBarMetricsSettings

    public init(
        apiPort: Int = 47821,
        stopServicesOnQuit: Bool = true,
        displayMode: DisplayMode = .both,
        language: AppLanguage = .system,
        appearance: AppAppearance = .system,
        refreshInterval: Int = 3,
        alert: AlertSettings = AlertSettings(),
        menuBarMetrics: MenuBarMetricsSettings = MenuBarMetricsSettings()
    ) {
        self.apiPort = apiPort
        self.stopServicesOnQuit = stopServicesOnQuit
        self.displayMode = displayMode
        self.language = language
        self.appearance = appearance
        self.refreshInterval = refreshInterval
        self.alert = alert
        self.menuBarMetrics = menuBarMetrics
    }

    private enum CodingKeys: String, CodingKey {
        case apiPort, stopServicesOnQuit, displayMode, language, appearance, refreshInterval, alert, menuBarMetrics
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        apiPort = try c.decodeIfPresent(Int.self, forKey: .apiPort) ?? 47821
        stopServicesOnQuit = try c.decodeIfPresent(Bool.self, forKey: .stopServicesOnQuit) ?? true
        displayMode = try c.decodeIfPresent(DisplayMode.self, forKey: .displayMode) ?? .both
        language = try c.decodeIfPresent(AppLanguage.self, forKey: .language) ?? .system
        appearance = try c.decodeIfPresent(AppAppearance.self, forKey: .appearance) ?? .system
        refreshInterval = try c.decodeIfPresent(Int.self, forKey: .refreshInterval) ?? 3
        alert = try c.decodeIfPresent(AlertSettings.self, forKey: .alert) ?? AlertSettings()
        menuBarMetrics = try c.decodeIfPresent(MenuBarMetricsSettings.self, forKey: .menuBarMetrics)
            ?? MenuBarMetricsSettings()
    }
}

// MARK: - 菜单栏状态显示

/// 菜单栏可显示的系统整体指标
public enum MenuBarMetricKind: String, Codable, Sendable, CaseIterable {
    case cpu
    case gpu
    case memory
    case disk

    public var displayName: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return L("内存")
        case .disk: return L("磁盘")
        }
    }
}

/// 单个指标在菜单栏的显示配置
public struct MenuBarMetricSetting: Codable, Hashable, Sendable {
    /// 是否在菜单栏显示
    public var enabled: Bool
    /// 独立刷新间隔（秒）
    public var refreshInterval: Int

    public init(enabled: Bool = false, refreshInterval: Int = 3) {
        self.enabled = enabled
        self.refreshInterval = refreshInterval
    }

    private enum CodingKeys: String, CodingKey { case enabled, refreshInterval }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        refreshInterval = try c.decodeIfPresent(Int.self, forKey: .refreshInterval) ?? 3
    }
}

public struct MenuBarMetricsSettings: Codable, Hashable, Sendable {
    public var cpu: MenuBarMetricSetting
    public var gpu: MenuBarMetricSetting
    public var memory: MenuBarMetricSetting
    public var disk: MenuBarMetricSetting

    public init(
        cpu: MenuBarMetricSetting = MenuBarMetricSetting(enabled: true),
        gpu: MenuBarMetricSetting = MenuBarMetricSetting(enabled: false),
        memory: MenuBarMetricSetting = MenuBarMetricSetting(enabled: true),
        disk: MenuBarMetricSetting = MenuBarMetricSetting(enabled: true)
    ) {
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.disk = disk
    }

    public subscript(kind: MenuBarMetricKind) -> MenuBarMetricSetting {
        get {
            switch kind {
            case .cpu: return cpu
            case .gpu: return gpu
            case .memory: return memory
            case .disk: return disk
            }
        }
        set {
            switch kind {
            case .cpu: cpu = newValue
            case .gpu: gpu = newValue
            case .memory: memory = newValue
            case .disk: disk = newValue
            }
        }
    }

    private enum CodingKeys: String, CodingKey { case cpu, gpu, memory, disk }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cpu = try c.decodeIfPresent(MenuBarMetricSetting.self, forKey: .cpu) ?? MenuBarMetricSetting(enabled: true)
        gpu = try c.decodeIfPresent(MenuBarMetricSetting.self, forKey: .gpu) ?? MenuBarMetricSetting(enabled: false)
        memory = try c.decodeIfPresent(MenuBarMetricSetting.self, forKey: .memory) ?? MenuBarMetricSetting(enabled: true)
        disk = try c.decodeIfPresent(MenuBarMetricSetting.self, forKey: .disk) ?? MenuBarMetricSetting(enabled: true)
    }
}

// MARK: - 持久化状态

public struct AppState: Codable, Sendable {
    public var version: Int
    public var groups: [ServiceGroup]
    public var services: [ServiceConfig]
    public var settings: AppSettings
    /// 置顶分组（同一时间只允许一个）
    public var pinnedGroupID: String?

    public init(
        version: Int = 1,
        groups: [ServiceGroup] = [],
        services: [ServiceConfig] = [],
        settings: AppSettings = AppSettings(),
        pinnedGroupID: String? = nil
    ) {
        self.version = version
        self.groups = groups
        self.services = services
        self.settings = settings
        self.pinnedGroupID = pinnedGroupID
    }

    private enum CodingKeys: String, CodingKey { case version, groups, services, settings, pinnedGroupID }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        groups = try c.decodeIfPresent([ServiceGroup].self, forKey: .groups) ?? []
        services = try c.decodeIfPresent([ServiceConfig].self, forKey: .services) ?? []
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        pinnedGroupID = try c.decodeIfPresent(String.self, forKey: .pinnedGroupID)
    }
}

// MARK: - 运行状态

public enum ServiceState: String, Codable, Sendable, CaseIterable {
    case stopped
    case starting
    case running
    case stopping
    case error

    public var displayName: String {
        switch self {
        case .stopped: return L("已停止")
        case .starting: return L("启动中")
        case .running: return L("运行中")
        case .stopping: return L("停止中")
        case .error: return L("异常")
        }
    }
}

public struct ServiceStatus: Codable, Sendable, Equatable {
    public var state: ServiceState
    public var pid: Int32?
    public var message: String?
    public var updatedAt: Date

    public init(
        state: ServiceState = .stopped,
        pid: Int32? = nil,
        message: String? = nil,
        updatedAt: Date = Date()
    ) {
        self.state = state
        self.pid = pid
        self.message = message
        self.updatedAt = updatedAt
    }

    public static let stopped = ServiceStatus(state: .stopped)
}

// MARK: - 资源指标与预警

public enum MetricKind: String, Codable, Sendable, CaseIterable {
    case cpu
    case gpu
    case memory

    public var displayName: String {
        switch self {
        case .cpu: return "CPU"
        case .gpu: return "GPU"
        case .memory: return L("内存")
        }
    }
}

/// 预警推送渠道类型
public enum WebhookKind: String, Codable, Sendable, CaseIterable {
    /// 自定义 Webhook（通用 JSON）
    case generic
    /// 企业微信群机器人
    case wecom
    /// Bark（iOS 推送）
    case bark
    /// 微信（Server酱）
    case serverChan

    public var displayName: String {
        switch self {
        case .generic: return L("自定义 Webhook")
        case .wecom: return L("企业微信群机器人")
        case .bark: return "Bark"
        case .serverChan: return L("微信（Server酱）")
        }
    }

    public var placeholder: String {
        switch self {
        case .generic: return "https://example.com/hooks/service-alert"
        case .wecom: return L("Webhook 地址或 key")
        case .bark: return L("https://api.day.app/你的Key 或只填 Key")
        case .serverChan: return L("SendKey 或 https://sctapi.ftqq.com/你的SendKey.send")
        }
    }

    public var hint: String {
        switch self {
        case .generic:
            return L("POST JSON，包含 serviceID、serviceName、metric、value、thresholdPercent、durationSeconds、timestamp。")
        case .wecom:
            return L("企业微信群 → 添加机器人 → 复制 Webhook 地址；也可只填地址中的 key。")
        case .bark:
            return L("Bark App 首页的推送地址，也可只填设备 Key（https://api.day.app/Key）。")
        case .serverChan:
            return L("Server酱 SendKey；也可粘贴完整推送地址（https://sctapi.ftqq.com/Key.send）。")
        }
    }
}

public struct ServiceMetrics: Codable, Sendable, Equatable {
    public var cpuPercent: Double
    /// 系统整体 GPU 利用率（macOS 不提供按进程 GPU 统计，取不到时为 nil）
    public var gpuPercent: Double?
    public var memoryBytes: UInt64
    public var uptime: TimeInterval
    public var sampledAt: Date

    public init(
        cpuPercent: Double,
        gpuPercent: Double?,
        memoryBytes: UInt64,
        uptime: TimeInterval,
        sampledAt: Date = Date()
    ) {
        self.cpuPercent = cpuPercent
        self.gpuPercent = gpuPercent
        self.memoryBytes = memoryBytes
        self.uptime = uptime
        self.sampledAt = sampledAt
    }
}

public struct MetricAlertRule: Codable, Hashable, Sendable {
    public var enabled: Bool
    /// 触发比例，单位 %
    public var thresholdPercent: Double

    public init(enabled: Bool, thresholdPercent: Double) {
        self.enabled = enabled
        self.thresholdPercent = thresholdPercent
    }

    private enum CodingKeys: String, CodingKey { case enabled, thresholdPercent }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        thresholdPercent = try c.decodeIfPresent(Double.self, forKey: .thresholdPercent) ?? 90
    }
}

public struct AlertSettings: Codable, Hashable, Sendable {
    public var enabled: Bool
    public var cpu: MetricAlertRule
    public var gpu: MetricAlertRule
    public var memory: MetricAlertRule
    /// 连续超过阈值多少秒后提醒
    public var durationSeconds: Int
    public var channelDockBadge: Bool
    public var channelNotification: Bool
    public var channelWebhook: Bool
    public var webhookKind: WebhookKind
    public var webhookURL: String

    public init(
        enabled: Bool = false,
        cpu: MetricAlertRule = MetricAlertRule(enabled: true, thresholdPercent: 90),
        gpu: MetricAlertRule = MetricAlertRule(enabled: true, thresholdPercent: 90),
        memory: MetricAlertRule = MetricAlertRule(enabled: true, thresholdPercent: 80),
        durationSeconds: Int = 60,
        channelDockBadge: Bool = true,
        channelNotification: Bool = false,
        channelWebhook: Bool = false,
        webhookKind: WebhookKind = .generic,
        webhookURL: String = ""
    ) {
        self.enabled = enabled
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.durationSeconds = durationSeconds
        self.channelDockBadge = channelDockBadge
        self.channelNotification = channelNotification
        self.channelWebhook = channelWebhook
        self.webhookKind = webhookKind
        self.webhookURL = webhookURL
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, cpu, gpu, memory, durationSeconds
        case channelDockBadge, channelNotification, channelWebhook, webhookKind, webhookURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        cpu = try c.decodeIfPresent(MetricAlertRule.self, forKey: .cpu)
            ?? MetricAlertRule(enabled: true, thresholdPercent: 90)
        gpu = try c.decodeIfPresent(MetricAlertRule.self, forKey: .gpu)
            ?? MetricAlertRule(enabled: true, thresholdPercent: 90)
        memory = try c.decodeIfPresent(MetricAlertRule.self, forKey: .memory)
            ?? MetricAlertRule(enabled: true, thresholdPercent: 80)
        durationSeconds = try c.decodeIfPresent(Int.self, forKey: .durationSeconds) ?? 60
        channelDockBadge = try c.decodeIfPresent(Bool.self, forKey: .channelDockBadge) ?? true
        channelNotification = try c.decodeIfPresent(Bool.self, forKey: .channelNotification) ?? false
        channelWebhook = try c.decodeIfPresent(Bool.self, forKey: .channelWebhook) ?? false
        webhookKind = try c.decodeIfPresent(WebhookKind.self, forKey: .webhookKind) ?? .generic
        webhookURL = try c.decodeIfPresent(String.self, forKey: .webhookURL) ?? ""
    }
}

// MARK: - 校验错误

public enum ServiceValidationError: LocalizedError, Equatable {
    case invalidID(String)
    case duplicateID(String)
    case emptyName
    case emptyCommand
    case workingDirectoryNotAbsolute(String)
    case directoryNotFound(String)
    case invalidWebURL(String)
    case emptyGroupName
    case duplicateGroupName(String)

    public var errorDescription: String? {
        switch self {
        case .invalidID(let id):
            return L("唯一标识「%@」不合法：仅允许字母、数字、点、下划线、短横线，且需以字母或数字开头（2-64 位）", id)
        case .duplicateID(let id):
            return L("唯一标识「%@」已被其他服务占用", id)
        case .emptyName:
            return L("服务名称不能为空")
        case .emptyCommand:
            return L("启动命令不能为空")
        case .workingDirectoryNotAbsolute(let path):
            return L("工作目录必须是绝对路径（以 / 开头），当前值：「%@」。请勿使用相对路径或 ~，例如 /Users/yourname/code/api", path)
        case .directoryNotFound(let path):
            return L("工作目录不存在或不是文件夹：%@", path)
        case .invalidWebURL(let value):
            return L("访问地址必须是 http:// 或 https:// 开头的 URL，当前值：「%@」", value)
        case .emptyGroupName:
            return L("分组名称不能为空")
        case .duplicateGroupName(let name):
            return L("已存在同名分组「%@」", name)
        }
    }
}

// MARK: - 工具

public enum Slug {
    /// 校验服务唯一标识
    public static func isValidServiceID(_ value: String) -> Bool {
        let pattern = "^[A-Za-z0-9][A-Za-z0-9._-]{1,63}$"
        return value.range(of: pattern, options: .regularExpression) != nil
    }

    /// 由任意名称生成合法 slug（仅保留 ASCII 字母、数字与 -._）
    public static func make(_ raw: String, fallback: String = "group") -> String {
        var result = raw.lowercased()
        result = result.replacingOccurrences(
            of: "[^a-z0-9._-]+",
            with: "-",
            options: .regularExpression
        )
        result = result.trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        while result.contains("--") { result = result.replacingOccurrences(of: "--", with: "-") }
        if result.isEmpty { result = fallback }
        if let first = result.first, !(first.isASCII && (first.isLetter || first.isNumber)) {
            result = fallback + "-" + result
        }
        return String(result.prefix(64))
    }
}
