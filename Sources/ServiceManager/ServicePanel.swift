import AppKit
import ServiceManagerCore
import SwiftUI

// MARK: - 服务列表面板控制器

@MainActor
final class ServicePanelController {
    static let shared = ServicePanelController()

    private var panel: NSPanel?
    private var resignObserver: NSObjectProtocol?
    private var deactivateObserver: NSObjectProtocol?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var lastShowAt = Date.distantPast

    var isVisible: Bool { panel?.isVisible == true }

    func toggle(model: AppModel, at point: NSPoint) {
        if isVisible {
            close()
        } else {
            show(model: model, at: point)
        }
    }

    func show(model: AppModel, at point: NSPoint) {
        close()

        let size = NSSize(width: 344, height: 440)
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .popUpMenu
        panel.isMovable = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.worksWhenModal = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.animationBehavior = .utilityWindow

        let hosting = NSHostingView(
            rootView: ServicePanelView()
                .environmentObject(model)
                .environmentObject(model.store)
                .environmentObject(model.runtime)
                .environment(\.locale, model.language.locale)
        )
        hosting.frame = NSRect(origin: .zero, size: size)
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        panel.setContentSize(size)

        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            var x = point.x - size.width / 2
            x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
            var y = point.y + 12
            if y + size.height > visible.maxY {
                y = point.y - size.height - 12
            }
            y = min(y, visible.maxY - size.height - 8)
            y = max(y, visible.minY + 8)
            panel.setFrameOrigin(NSPoint(x: x, y: y))
        }

        panel.makeKeyAndOrderFront(nil)
        self.panel = panel
        lastShowAt = Date()

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.close()
            }
        }

        deactivateObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: NSApp,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.close()
            }
        }

        startClickMonitors()
    }

    // MARK: 点击面板外部收起

    private func startClickMonitors() {
        stopClickMonitors()
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

        // 点击其它应用 / 桌面时收起
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
            Task { @MainActor in
                self?.closeIfClickedOutside()
            }
        }

        // 点击本应用其它窗口时收起
        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            Task { @MainActor in
                guard let self, let panel = self.panel else { return }
                if event.window !== panel {
                    self.closeIfClickedOutside()
                }
            }
            return event
        }
    }

    private func stopClickMonitors() {
        if let globalClickMonitor {
            NSEvent.removeMonitor(globalClickMonitor)
        }
        if let localClickMonitor {
            NSEvent.removeMonitor(localClickMonitor)
        }
        globalClickMonitor = nil
        localClickMonitor = nil
    }

    private func closeIfClickedOutside() {
        guard let panel, panel.isVisible else { return }
        // 刚弹出时的同一次点击（例如菜单栏图标）不算外部点击
        if Date().timeIntervalSince(lastShowAt) < 0.25 { return }
        let point = NSEvent.mouseLocation
        // 菜单栏区域的点击交给图标自身处理，避免「关闭又立即弹出」
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
           point.y >= screen.frame.maxY - 24 {
            return
        }
        if !panel.frame.contains(point) {
            close()
        }
    }

    func close() {
        stopClickMonitors()
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
        }
        if let deactivateObserver {
            NotificationCenter.default.removeObserver(deactivateObserver)
        }
        resignObserver = nil
        deactivateObserver = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

// MARK: - 面板界面（方向 A · 深色状态仪表盘）

private enum PanelPalette {
    static let text = Color(white: 0.95)
    static let sub = Color(white: 0.62)
    static let faint = Color(white: 0.44)
    static let line = Color.white.opacity(0.09)
    static let green = Color(red: 0.26, green: 0.82, blue: 0.48)
    static let red = Color(red: 1.0, green: 0.37, blue: 0.34)
    static let amber = Color(red: 1.0, green: 0.70, blue: 0.25)
    static let blue = Color(red: 0.36, green: 0.62, blue: 1.0)
    static let purple = Color(red: 0.65, green: 0.55, blue: 0.98)
}

struct ServicePanelView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ServiceStore
    @EnvironmentObject private var runtime: ServiceRuntime

    private struct PanelSection: Identifiable {
        let id: String
        let title: String
        let isPinned: Bool
        let services: [ServiceConfig]
    }

    private func isRunning(_ service: ServiceConfig) -> Bool {
        let state = runtime.status(for: service.id).state
        return state == .running || state == .starting
    }

    private var runningCount: Int {
        store.services.filter(isRunning).count
    }

    private func sorted(_ services: [ServiceConfig]) -> [ServiceConfig] {
        services.sorted { lhs, rhs in
            let leftRunning = isRunning(lhs)
            let rightRunning = isRunning(rhs)
            if leftRunning != rightRunning { return leftRunning }
            return lhs.createdAt < rhs.createdAt
        }
    }

    private var sections: [PanelSection] {
        var result: [PanelSection] = []
        for group in store.orderedGroups {
            let services = sorted(store.services(inGroup: group.id))
            guard !services.isEmpty else { continue }
            result.append(PanelSection(
                id: group.id,
                title: group.name,
                isPinned: store.pinnedGroupID == group.id,
                services: services
            ))
        }
        let ungrouped = sorted(store.services(inGroup: nil))
        if !ungrouped.isEmpty {
            result.append(PanelSection(id: "__ungrouped", title: L("未分组"), isPinned: false, services: ungrouped))
        }
        return result
    }

    private var aggregate: (cpu: Double, gpu: Double?, memory: UInt64) {
        var cpu: Double = 0
        var memory: UInt64 = 0
        var gpu: Double?
        for service in store.services where isRunning(service) {
            guard let metrics = model.metrics[service.id] else { continue }
            cpu += metrics.cpuPercent
            memory &+= metrics.memoryBytes
            if let value = metrics.gpuPercent {
                gpu = max(gpu ?? 0, value)
            }
        }
        return (cpu, gpu, memory)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            summary
            if sections.isEmpty {
                emptyState
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                serviceList
            }
            footer
        }
        .frame(width: 344, height: 440)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.16, green: 0.17, blue: 0.20),
                            Color(red: 0.085, green: 0.09, blue: 0.105)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(PanelPalette.line, lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(PanelPalette.green)
                .frame(width: 7, height: 7)
                .shadow(color: PanelPalette.green.opacity(0.5), radius: 4)

            Text("Service Manager for Agent")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(PanelPalette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Text(L("%d/%d 运行中", runningCount, store.services.count))
                .font(.system(size: 10))
                .foregroundStyle(PanelPalette.sub)
                .lineLimit(1)
                .fixedSize()

            Spacer()

            panelIconButton("arrow.clockwise", help: L("刷新状态")) {
                for service in store.services {
                    runtime.refresh(service)
                }
                model.monitor.refreshNow()
            }

            panelIconButton("xmark", size: 10, help: L("关闭")) {
                ServicePanelController.shared.close()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 13)
        .padding(.bottom, 10)
    }

    private var summary: some View {
        let totals = aggregate
        return HStack(spacing: 14) {
            summaryItem("CPU", String(format: "%.0f%%", totals.cpu))
            summaryItem("GPU", totals.gpu.map { String(format: "%.0f%%", $0) } ?? "—")
            summaryItem(L("内存"), ServiceRowView.formatBytes(totals.memory))
            Spacer(minLength: 0)
            Text(L("%d 秒刷新", store.settings.refreshInterval))
                .font(.system(size: 9))
                .foregroundStyle(PanelPalette.faint)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.white.opacity(0.035))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(PanelPalette.line, lineWidth: 1)
                )
        )
        .padding(.horizontal, 14)
        .padding(.bottom, 8)
    }

    private func summaryItem(_ label: String, _ value: String) -> some View {
        HStack(spacing: 3) {
            Text(label)
                .font(.system(size: 9))
                .foregroundStyle(PanelPalette.sub)
            Text(value)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(PanelPalette.text)
        }
    }

    private var serviceList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(sections) { section in
                    sectionHeader(section)
                    ForEach(section.services) { service in
                        ServicePanelRow(service: service)
                    }
                }
            }
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func sectionHeader(_ section: PanelSection) -> some View {
        HStack(spacing: 6) {
            if section.isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(PanelPalette.amber)
            }
            Text(section.title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(PanelPalette.faint)
                .lineLimit(1)
            Text("\(section.services.count)")
                .font(.system(size: 9, design: .monospaced))
                .foregroundStyle(PanelPalette.faint.opacity(0.7))
            Rectangle()
                .fill(Color.white.opacity(0.06))
                .frame(height: 1)
        }
        .padding(.horizontal, 8)
        .padding(.top, 8)
        .padding(.bottom, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(PanelPalette.faint)
            Text(L("还没有服务"))
                .font(.system(size: 12))
                .foregroundStyle(PanelPalette.sub)
            Button(L("打开主界面")) {
                openMain()
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(PanelPalette.blue)
        }
        .padding(20)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openMain()
            } label: {
                Text(L("打开主界面"))
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.33, green: 0.58, blue: 0.98),
                                        Color(red: 0.24, green: 0.46, blue: 0.85)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                    )
            }
            .buttonStyle(.plain)

            Button(L("设置")) {
                ServicePanelController.shared.close()
                model.showSettings()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5))
            .foregroundStyle(PanelPalette.sub)
            .padding(.horizontal, 4)

            Button(L("退出")) {
                model.quitApp()
            }
            .buttonStyle(.plain)
            .font(.system(size: 10.5))
            .foregroundStyle(PanelPalette.red)
            .padding(.horizontal, 4)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 12)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(PanelPalette.line)
                .frame(height: 1)
        }
    }

    private func panelIconButton(
        _ symbol: String,
        size: CGFloat = 11,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(PanelPalette.sub)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func openMain() {
        ServicePanelController.shared.close()
        model.showMainWindow()
    }
}

// MARK: - 面板服务行

private struct ServicePanelRow: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var runtime: ServiceRuntime

    let service: ServiceConfig

    private var status: ServiceStatus {
        runtime.status(for: service.id)
    }

    private var isRunning: Bool {
        status.state == .running || status.state == .starting
    }

    private var metrics: ServiceMetrics? {
        model.metrics[service.id]
    }

    private var alerting: Set<MetricKind> {
        model.alertingMetrics[service.id] ?? []
    }

    private var initials: String {
        let name = service.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(name.prefix(2)).uppercased()
    }

    private var cpuPercent: Double {
        metrics?.cpuPercent ?? 0
    }

    private var cpuBarColor: Color {
        if alerting.contains(.cpu) || cpuPercent >= 85 { return PanelPalette.red }
        if cpuPercent >= 50 { return PanelPalette.amber }
        return PanelPalette.blue
    }

    private var alertLabel: String {
        guard let kind = alerting.sorted(by: { $0.rawValue < $1.rawValue }).first else { return L("资源预警") }
        switch kind {
        case .cpu:
            return String(format: "CPU %.0f%%", cpuPercent)
        case .gpu:
            return String(format: "GPU %.0f%%", metrics?.gpuPercent ?? 0)
        case .memory:
            return L("内存预警")
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(initials)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(alerting.isEmpty ? Color(white: 0.82) : PanelPalette.red)
                .frame(width: 30, height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(alerting.isEmpty ? Color.white.opacity(0.06) : PanelPalette.red.opacity(0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            alerting.isEmpty ? PanelPalette.line : PanelPalette.red.opacity(0.35),
                            lineWidth: 1
                        )
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(service.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PanelPalette.text)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !alerting.isEmpty {
                        Text(alertLabel)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(PanelPalette.red)
                            .lineLimit(1)
                            .fixedSize()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(PanelPalette.red.opacity(0.12))
                            )
                    } else if !isRunning {
                        Text(L("已停止"))
                            .font(.system(size: 9))
                            .foregroundStyle(PanelPalette.faint)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }

                if isRunning {
                    HStack(spacing: 7) {
                        metricBar(cpuPercent, color: cpuBarColor)
                        Text(String(format: "%.0f%%", cpuPercent))
                        if let gpu = metrics?.gpuPercent, gpu >= 1 {
                            Text(String(format: "GPU %.0f%%", gpu))
                        }
                        Spacer(minLength: 2)
                        Text(ServiceRowView.formatBytes(metrics?.memoryBytes ?? 0))
                        Text(ServiceRowView.formatUptime(metrics?.uptime ?? 0))
                            .foregroundStyle(PanelPalette.faint)
                    }
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundStyle(PanelPalette.sub)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                } else {
                    HStack(spacing: 8) {
                        Text(service.id)
                            .font(.system(size: 9, design: .monospaced))
                            .foregroundStyle(PanelPalette.faint)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let pid = status.pid {
                            Text("PID \(pid)")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(PanelPalette.faint)
                                .lineLimit(1)
                                .fixedSize()
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .layoutPriority(1)

            Spacer(minLength: 4)

            HStack(spacing: 4) {
                rowButton(
                    "arrow.up.right.square",
                    tint: PanelPalette.blue,
                    help: service.openableURL == nil
                        ? (isRunning ? L("未配置访问地址，将探测监听端口") : L("未配置访问地址"))
                        : L("打开服务地址")
                ) {
                    model.openServicePage(service)
                }
                if isRunning {
                    rowButton("stop.fill", tint: PanelPalette.red, help: L("停止")) {
                        Task { await model.stop(service) }
                    }
                    rowButton("arrow.clockwise", tint: Color(white: 0.78), help: L("重启")) {
                        Task { await model.restart(service) }
                    }
                } else {
                    rowButton("play.fill", tint: PanelPalette.green, help: L("启动")) {
                        model.start(service)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(alerting.isEmpty ? Color.clear : PanelPalette.red.opacity(0.06))
        )
        .opacity(isRunning ? 1 : 0.62)
        .contentShape(Rectangle())
    }

    private func metricBar(_ value: Double, color: Color) -> some View {
        ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.10))
            Capsule()
                .fill(color)
                .frame(width: max(2, 34 * min(1, max(0, value / 100))))
        }
        .frame(width: 34, height: 3)
    }

    private func rowButton(
        _ symbol: String,
        tint: Color,
        help: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 9.5, weight: .medium))
                .foregroundStyle(disabled ? tint.opacity(0.28) : tint)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}
