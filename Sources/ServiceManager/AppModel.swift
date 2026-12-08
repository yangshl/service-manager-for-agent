import AppKit
import Combine
import ServiceManagement
import ServiceManagerCore
import SwiftUI

// MARK: - 侧边栏选中项

enum SidebarSelection: Hashable {
    case all
    case ungrouped
    case group(String)
}

enum BatchAction {
    case start
    case stop
    case restart

    var label: String {
        switch self {
        case .start: return L("启动")
        case .stop: return L("停止")
        case .restart: return L("重启")
        }
    }
}

enum APIState: Equatable {
    case starting
    case running(UInt16)
    case failed(String)
}

// MARK: - 应用模型

@MainActor
final class AppModel: ObservableObject {
    static weak var current: AppModel?
    /// SwiftUI 生命周期下 NSApp.delegate 是内部代理，需由 AppDelegate 显式注册
    static weak var appDelegate: AppDelegate?

    let store: ServiceStore
    let runtime: ServiceRuntime
    let monitor: MetricsMonitor

    @Published private(set) var token: String
    @Published var selection: SidebarSelection? = .all
    @Published var route: Route?
    @Published var apiState: APIState = .starting
    @Published var toast: String = ""
    /// 当前界面语言（跟随设置）
    @Published private(set) var language: AppLanguage = .system
    /// 当前界面外观（跟随设置）
    @Published private(set) var appearance: AppAppearance = .system
    /// 各服务最新资源指标
    @Published private(set) var metrics: [String: ServiceMetrics] = [:]
    /// 已触发资源预警的服务及其指标
    @Published private(set) var alertingMetrics: [String: Set<MetricKind>] = [:]

    enum Route: Identifiable, Equatable {
        case addService
        case editService(String)
        case logs(String)
        case settings

        var id: String {
            switch self {
            case .addService: return "add-service"
            case .editService(let id): return "edit-\(id)"
            case .logs(let id): return "logs-\(id)"
            case .settings: return "settings"
            }
        }
    }

    private var server: LocalAPIServer?
    private var toastResetTask: Task<Void, Never>?
    private var didScheduleAutoStart = false
    private var didShutdown = false
    private var openMainWindowAction: (() -> Void)?
    private let alertCenter = AlertCenter()
    private var cancellables = Set<AnyCancellable>()

    init() {
        let store = ServiceStore()
        let runtime = ServiceRuntime()
        let monitor = MetricsMonitor()
        self.store = store
        self.runtime = runtime
        self.monitor = monitor
        self.token = APIToken.loadOrCreate()
        installBundledCLI()

        L10n.language = store.settings.language
        language = store.settings.language
        appearance = store.settings.appearance

        AppModel.current = self

        runtime.configProvider = { [weak store] id in store?.service(id: id) }
        runtime.servicesProvider = { [weak store] in store?.services ?? [] }
        store.onServicesRemoved = { [weak self] ids in
            guard let self else { return }
            for id in ids {
                Task { @MainActor in
                    await self.runtime.stopService(id: id)
                    self.runtime.forget(id: id)
                    self.clearAlertState(for: id)
                }
            }
        }

        configureMonitoring()
        observeRuntimeStatus()

        startAPI(port: store.settings.apiPort)
        scheduleAutoStart()
        DispatchQueue.main.async { [weak self] in
            self?.applyDisplayMode()
            AppModel.appDelegate?.applyAppearance()
        }
    }

    // MARK: 资源监控

    private func configureMonitoring() {
        monitor.provider = { [weak self] in
            guard let self else { return [] }
            return self.store.services.compactMap { service in
                let pids = self.runtime.processTreePIDs(for: service.id)
                guard !pids.isEmpty else { return nil }
                return MetricsTarget(
                    id: service.id,
                    pids: pids,
                    startedAt: self.runtime.startDate(for: service.id)
                )
            }
        }

        monitor.onSample = { [weak self] samples in
            self?.handleMetrics(samples)
        }

        monitor.start(interval: TimeInterval(max(1, store.settings.refreshInterval)))
    }

    private func handleMetrics(_ samples: [String: ServiceMetrics]) {
        metrics = samples

        let alert = store.settings.alert
        let names = Dictionary(uniqueKeysWithValues: store.services.map { ($0.id, $0.name) })
        let evaluation = alertCenter.evaluate(
            samples: samples,
            names: names,
            settings: alert,
            totalMemory: ProcessInfo.processInfo.physicalMemory
        )
        alertingMetrics = evaluation.activeMetrics
        refreshAlertBadge()

        guard alert.enabled, !evaluation.events.isEmpty else { return }
        for event in evaluation.events {
            if alert.channelNotification { NotificationManager.shared.notify(event) }
            if alert.channelWebhook {
                WebhookSender.send(urlString: alert.webhookURL, kind: alert.webhookKind, event: event)
            }
        }
    }

    /// 无论服务是界面操作还是 API 停止，都及时清理指标与预警状态
    private func observeRuntimeStatus() {
        runtime.$statuses
            .sink { [weak self] statuses in
                guard let self else { return }
                for (id, status) in statuses where status.state == .stopped || status.state == .error {
                    guard self.alertingMetrics[id] != nil || self.metrics[id] != nil else { continue }
                    self.clearAlertState(for: id)
                }
            }
            .store(in: &cancellables)
    }

    func updateRefreshInterval(_ seconds: Int) {
        let clamped = min(max(seconds, 1), 60)
        guard store.settings.refreshInterval != clamped else { return }
        var settings = store.settings
        settings.refreshInterval = clamped
        store.updateSettings(settings)
        monitor.setInterval(TimeInterval(clamped))
    }

    func updateMenuBarMetrics(_ metrics: MenuBarMetricsSettings) {
        var settings = store.settings
        settings.menuBarMetrics = metrics
        store.updateSettings(settings)
        AppModel.appDelegate?.applyMenuBarMetrics()
    }

    func updateAlertSettings(_ alert: AlertSettings) {
        var settings = store.settings
        settings.alert = alert
        store.updateSettings(settings)

        if alert.enabled, alert.channelNotification {
            NotificationManager.shared.ensureAuthorization()
        }
        if !alert.enabled {
            alertCenter.resetAll()
            alertingMetrics = [:]
        }
        refreshAlertBadge()
    }

    /// 按当前提醒渠道刷新 Dock 角标 / 菜单栏图标
    func refreshAlertBadge() {
        let alert = store.settings.alert
        let count = alert.enabled && alert.channelDockBadge ? alertingMetrics.count : 0
        AppModel.appDelegate?.updateAlertBadge(count)
    }

    private func clearAlertState(for id: String) {
        alertCenter.reset(serviceID: id)
        alertingMetrics.removeValue(forKey: id)
        monitor.reset(serviceID: id)
        metrics.removeValue(forKey: id)
        refreshAlertBadge()
    }

    // MARK: API

    var apiBaseURL: String {
        if case .running(let port) = apiState {
            return "http://127.0.0.1:\(port)"
        }
        return "http://127.0.0.1:\(store.settings.apiPort)"
    }

    var apiStatusText: String {
        switch apiState {
        case .starting: return L("启动中")
        case .running(let port): return L("运行中 · 127.0.0.1:%d", Int(port))
        case .failed(let message): return L("启动失败：%@", message)
        }
    }

    var apiStatusColor: Color {
        switch apiState {
        case .starting: return .orange
        case .running: return .green
        case .failed: return .red
        }
    }

    func startAPI(port: Int) {
        server?.stop()
        apiState = .starting

        let router = APIRouter(store: store, runtime: runtime, token: token)
        router.metricsProvider = { [weak self] id in self?.metrics[id] }
        router.alertingProvider = { [weak self] id in self?.alertingMetrics[id] ?? [] }
        let server = LocalAPIServer()
        self.server = server
        let safePort = UInt16(clamping: max(1, min(port, 65535)))

        Task { @MainActor in
            do {
                let bound = try await server.start(port: safePort) { request in
                    await router.handle(request)
                }
                if self.server === server {
                    self.apiState = .running(bound)
                }
            } catch {
                if self.server === server {
                    self.apiState = .failed(error.localizedDescription)
                }
            }
        }
    }

    func updatePort(_ rawPort: Int) -> Bool {
        guard (1024...65535).contains(rawPort) else {
            showToast(L("端口需在 1024-65535 之间"))
            return false
        }
        var settings = store.settings
        settings.apiPort = rawPort
        store.updateSettings(settings)
        startAPI(port: rawPort)
        showToast(L("API 端口已更新为 %d", rawPort))
        return true
    }

    func regenerateToken() {
        token = APIToken.regenerate()
        startAPI(port: store.settings.apiPort)
        showToast(L("API Token 已重置"))
    }

    // MARK: MCP 命令行

    /// MCP 客户端启动 CLI 的路径：优先使用不含空格的固定副本
    static var mcpCommandPath: String {
        let stable = AppPaths.cliFile.path
        if FileManager.default.isExecutableFile(atPath: stable) { return stable }
        return Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/smctl").path
    }

    /// 把内置 smctl 复制到固定路径，避免应用名含空格 / 应用被移动或重新构建后 MCP 无法启动
    private func installBundledCLI() {
        let fm = FileManager.default
        let target = AppPaths.cliFile
        guard let source = Bundle.main.executableURL?
            .deletingLastPathComponent()
            .appendingPathComponent("smctl"),
            fm.fileExists(atPath: source.path) else { return }

        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)

        let sourceSize = (try? fm.attributesOfItem(atPath: source.path))?[.size] as? NSNumber
        let targetSize = (try? fm.attributesOfItem(atPath: target.path))?[.size] as? NSNumber
        if sourceSize?.intValue != targetSize?.intValue {
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: source, to: target)
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
    }

    // MARK: 服务操作

    func start(_ service: ServiceConfig) {
        guard !runtime.isRunning(service.id) else {
            runtime.refresh(id: service.id)
            showToast(L("「%@」已在运行", service.name))
            return
        }
        let previous = runtime.status(for: service.id)
        let ok = runtime.start(service)
        if ok {
            showToast(L("已启动：%@", service.name))
            monitor.refreshNow()
        } else {
            let reason = runtime.status(for: service.id).message ?? previous.message ?? L("未知错误")
            showToast(L("启动失败：%@ · %@", service.name, reason))
        }
    }

    /// 打开服务地址：优先使用配置的访问地址，未配置时探测监听端口
    func openServicePage(_ service: ServiceConfig) {
        if let url = service.openableURL {
            NSWorkspace.shared.open(url)
            return
        }
        guard runtime.isRunning(service.id) else {
            showToast(L("「%@」未运行，且未配置访问地址", service.name))
            return
        }
        Task { @MainActor in
            if let url = await runtime.suggestedURL(for: service.id) {
                NSWorkspace.shared.open(url)
            } else {
                showToast(L("未检测到「%@」的监听端口，请在服务设置中填写访问地址", service.name))
            }
        }
    }

    func stop(_ service: ServiceConfig) async {
        await runtime.stopService(id: service.id)
        clearAlertState(for: service.id)
        showToast(L("已停止：%@", service.name))
    }

    func restart(_ service: ServiceConfig) async {
        await runtime.restart(service)
        clearAlertState(for: service.id)
        monitor.refreshNow()
        showToast(L("已重启：%@", service.name))
    }

    func refresh(_ service: ServiceConfig) {
        runtime.refresh(service)
        showToast(L("已刷新：%@", service.name))
    }

    func batch(_ action: BatchAction, services: [ServiceConfig]) async {
        guard !services.isEmpty else {
            showToast(L("当前分组没有服务"))
            return
        }
        for service in services {
            switch action {
            case .start:
                runtime.start(service)
            case .stop:
                await runtime.stopService(id: service.id)
                clearAlertState(for: service.id)
            case .restart:
                await runtime.restart(service)
                clearAlertState(for: service.id)
            }
        }
        monitor.refreshNow()
        showToast(L("批量%@完成：%d 个服务", action.label, services.count))
    }

    func delete(_ service: ServiceConfig) {
        Task { @MainActor in
            await runtime.stopService(id: service.id)
            runtime.forget(id: service.id)
            clearAlertState(for: service.id)
            store.removeService(id: service.id)
            showToast(L("已删除：%@", service.name))
        }
    }

    func moveService(id: String, toGroup groupID: String?) {
        guard let service = store.service(id: id) else { return }
        guard service.groupID != groupID else { return }
        store.moveService(id: id, toGroup: groupID)
        let target = store.groupName(id: groupID) ?? L("未分组")
        showToast(L("已将「%@」移动到「%@」", service.name, target))
    }

    // MARK: 开机启动

    var launchAtLoginEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ enabled: Bool) -> String? {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: 显示方式与窗口

    var displayMode: DisplayMode { store.settings.displayMode }

    func setDisplayMode(_ mode: DisplayMode) {
        guard store.settings.displayMode != mode else { return }
        var settings = store.settings
        settings.displayMode = mode
        store.updateSettings(settings)
        ServicePanelController.shared.close()
        applyDisplayMode()
        refreshAlertBadge()
        showToast(L("已切换为「%@」显示方式", mode.displayName))
    }

    func applyDisplayMode() {
        AppModel.appDelegate?.applyDisplayMode()
    }

    /// 切换界面语言（立即生效并持久化）
    func setLanguage(_ language: AppLanguage) {
        guard store.settings.language != language else { return }
        L10n.language = language
        self.language = language
        var settings = store.settings
        settings.language = language
        store.updateSettings(settings)
        AppModel.appDelegate?.applyLanguage()
    }

    /// 切换界面外观（立即生效并持久化）
    func setAppearance(_ appearance: AppAppearance) {
        guard store.settings.appearance != appearance else { return }
        var settings = store.settings
        settings.appearance = appearance
        store.updateSettings(settings)
        self.appearance = appearance
        AppModel.appDelegate?.applyAppearance()
    }

    /// 按当前实际外观切换到相反模式
    func toggleAppearance(currentlyDark: Bool) {
        setAppearance(currentlyDark ? .light : .dark)
    }

    func registerMainWindowOpener(_ action: @escaping () -> Void) {
        openMainWindowAction = action
    }

    var mainWindow: NSWindow? {
        NSApp.windows.first {
            !($0 is NSPanel) && $0.canBecomeMain && $0.title.contains("Service Manager for Agent")
        }
    }

    func showMainWindow() {
        ServicePanelController.shared.close()
        NSApp.activate(ignoringOtherApps: true)
        if let window = mainWindow {
            window.makeKeyAndOrderFront(nil)
            return
        }
        openMainWindowAction?()
        pollForMainWindow(attempts: 12)
    }

    /// 菜单栏 / Dock 菜单动作发生在菜单跟踪循环内，立即置前可能被忽略，
    /// 因此延迟轮询，等菜单收起、窗口创建完成后再激活并置前
    private func pollForMainWindow(attempts: Int) {
        guard attempts > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            if let window = self.mainWindow {
                NSApp.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
            } else {
                self.pollForMainWindow(attempts: attempts - 1)
            }
        }
    }

    func showSettings() {
        showMainWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.route = .settings
        }
    }

    func quitApp() {
        ServicePanelController.shared.close()
        // 从菜单栏 / Dock 菜单触发时仍在菜单跟踪循环内，直接 terminate 可能被忽略
        DispatchQueue.main.async {
            NSApp.terminate(nil)
        }
    }

    func toggleServicePanel(at point: NSPoint? = nil) {
        let anchor = point ?? NSEvent.mouseLocation
        ServicePanelController.shared.toggle(model: self, at: anchor)
    }

    // MARK: 退出

    func shutdown() {
        guard !didShutdown else { return }
        didShutdown = true
        monitor.stop()
        server?.stop()
        if store.settings.stopServicesOnQuit {
            runtime.shutdown()
        }
    }

    // MARK: 提示

    func showToast(_ message: String) {
        toast = message
        toastResetTask?.cancel()
        toastResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard !Task.isCancelled else { return }
            if self.toast == message { self.toast = "" }
        }
    }

    // MARK: 自动启动

    private func scheduleAutoStart() {
        guard !didScheduleAutoStart else { return }
        didScheduleAutoStart = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self else { return }
            let targets = self.store.services.filter { $0.autoStart }
            guard !targets.isEmpty else { return }
            for config in targets {
                self.runtime.start(config)
            }
            self.showToast(L("已自动启动 %d 个服务", targets.count))
        }
    }
}
