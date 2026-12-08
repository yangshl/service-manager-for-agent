import AppKit
import ServiceManagerCore

/// 顶部菜单栏 CPU / GPU / 内存 / 磁盘 状态项管理。
/// 每个指标独立开关、独立刷新间隔；仅在显示方式包含菜单栏图标时生效。
@MainActor
final class MenuBarMetricsController {
    private let sampler = SystemMetricsSampler()
    private var items: [MenuBarMetricKind: NSStatusItem] = [:]
    private var timers: [MenuBarMetricKind: Timer] = [:]
    private var renderedText: [MenuBarMetricKind: String] = [:]
    private var isSamplingGPU = false
    private var isStopped = false
    /// 阻止 App Nap 节流后台定时器，否则 CPU 只能采到一次基线、始终显示「—」
    private var activityToken: NSObjectProtocol?

    private lazy var byteFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useGB, .useMB]
        return formatter
    }()

    private var settings: MenuBarMetricsSettings {
        AppModel.current?.store.settings.menuBarMetrics ?? MenuBarMetricsSettings()
    }

    private var showsInMenuBar: Bool {
        AppModel.current?.store.settings.displayMode.showsMenuBarIcon ?? true
    }

    /// 按当前设置与显示方式切换状态项显示。
    /// 参考 Stats 的做法：状态项的创建与移除都放到主线程异步执行，
    /// 且 autosaveName 必须在状态项创建后的下一个主循环再设置，
    /// 否则系统会沿用旧的隐藏状态，导致运行中新增的指标不显示。
    func apply() {
        isStopped = false
        var visibleCount = 0
        for kind in MenuBarMetricKind.allCases {
            let setting = settings[kind]
            if showsInMenuBar && setting.enabled {
                visibleCount += 1
                showItem(for: kind, interval: setting.refreshInterval)
            } else {
                hideItem(for: kind)
            }
        }
        updateActivity(active: visibleCount > 0)
    }

    /// 销毁后重建全部状态项（激活策略切换后需要，否则状态项会被系统移除）
    func rebuild() {
        for kind in Array(items.keys) { removeItem(for: kind) }
        apply()
    }

    func stop() {
        isStopped = true
        for timer in timers.values { timer.invalidate() }
        timers.removeAll()
        for kind in Array(items.keys) { removeItem(for: kind) }
        updateActivity(active: false)
    }

    private func updateActivity(active: Bool) {
        if active {
            guard activityToken == nil else { return }
            activityToken = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiatedAllowingIdleSystemSleep, .background],
                reason: "菜单栏系统指标刷新"
            )
        } else if let token = activityToken {
            ProcessInfo.processInfo.endActivity(token)
            activityToken = nil
        }
    }

    // MARK: - 状态项

    private func showItem(for kind: MenuBarMetricKind, interval: Int) {
        if let item = items[kind] {
            item.length = NSStatusItem.variableLength
            item.button?.isHidden = false
            schedule(kind: kind, interval: interval)
            return
        }

        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isStopped, self.items[kind] == nil else { return }
            guard self.showsInMenuBar, self.settings[kind].enabled else { return }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            self.items[kind] = item
            if let button = item.button {
                button.imagePosition = .imageOnly
                button.image = self.makeTwoLineImage(label: kind.displayName, value: "—")
                button.target = self
                button.action = #selector(self.openMainWindow)
                button.toolTip = L("%@ 占用", kind.displayName)
            }
            if !item.isVisible { item.isVisible = true }
            self.schedule(kind: kind, interval: self.settings[kind].refreshInterval)
        }
    }

    private func hideItem(for kind: MenuBarMetricKind) {
        timers[kind]?.invalidate()
        timers.removeValue(forKey: kind)
        renderedText.removeValue(forKey: kind)
        guard let item = items.removeValue(forKey: kind) else { return }
        DispatchQueue.main.async {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    private func removeItem(for kind: MenuBarMetricKind) {
        timers[kind]?.invalidate()
        timers.removeValue(forKey: kind)
        renderedText.removeValue(forKey: kind)
        if let item = items.removeValue(forKey: kind) {
            NSStatusBar.system.removeStatusItem(item)
        }
    }

    private func schedule(kind: MenuBarMetricKind, interval: Int) {
        timers[kind]?.invalidate()
        let seconds = TimeInterval(min(max(interval, 1), 60))
        let timer = Timer(timeInterval: seconds, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refresh(kind)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        timers[kind] = timer
        refresh(kind)

        // CPU 需要两次采样求差值，额外补一次快速采样，避免首次显示「—」过久
        if kind == .cpu {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                guard let self, self.items[.cpu] != nil else { return }
                self.refresh(.cpu)
            }
        }
    }

    // MARK: - 采样与显示

    private func refresh(_ kind: MenuBarMetricKind) {
        guard items[kind] != nil else { return }

        switch kind {
        case .cpu:
            guard let percent = sampler.cpuPercent() else {
                setValue(kind, "—", tooltip: L("系统 CPU 占用采样中…"))
                return
            }
            setValue(
                kind,
                String(format: "%.0f%%", percent),
                tooltip: L("系统 CPU 占用 %.1f%%", percent)
            )

        case .memory:
            guard let usage = sampler.memoryUsage(), usage.total > 0 else {
                setValue(kind, "—", tooltip: L("无法读取内存占用"))
                return
            }
            let ratio = Double(usage.used) / Double(usage.total) * 100
            setValue(
                kind,
                String(format: "%.0f%%", ratio),
                tooltip: L("内存 %@ / %@（%.1f%%）", formatBytes(usage.used), formatBytes(usage.total), ratio)
            )

        case .disk:
            guard let usage = sampler.diskUsage(), usage.total > 0 else {
                setValue(kind, "—", tooltip: L("无法读取磁盘占用"))
                return
            }
            let ratio = Double(usage.used) / Double(usage.total) * 100
            setValue(
                kind,
                String(format: "%.0f%%", ratio),
                tooltip: L("磁盘 %@ / %@（%.1f%%）", formatBytes(usage.used), formatBytes(usage.total), ratio)
            )

        case .gpu:
            refreshGPU()
        }
    }

    private func refreshGPU() {
        guard !isSamplingGPU else { return }
        isSamplingGPU = true
        let cacheSeconds = TimeInterval(max(1, settings[.gpu].refreshInterval))

        // SystemGPUSampler 内部走 IOKit，仍在后台线程采样，避免影响主线程
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let percent = SystemGPUSampler.percent(cacheSeconds: cacheSeconds)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSamplingGPU = false
                guard self.items[.gpu] != nil else { return }
                if let percent {
                    self.setValue(
                        .gpu,
                        String(format: "%.0f%%", percent),
                        tooltip: L("系统 GPU 占用 %.1f%%", percent)
                    )
                } else {
                    self.setValue(.gpu, "—", tooltip: L("当前系统无法读取 GPU 占用"))
                }
            }
        }
    }

    /// 菜单栏图标为上下两行：第一行指标名，第二行数值，宽度更紧凑
    private func setValue(_ kind: MenuBarMetricKind, _ value: String, tooltip: String) {
        guard let button = items[kind]?.button else { return }
        button.toolTip = tooltip

        let cacheKey = "\(kind.displayName)|\(value)"
        guard renderedText[kind] != cacheKey else { return }
        renderedText[kind] = cacheKey

        button.title = ""
        button.imagePosition = .imageOnly
        button.image = makeTwoLineImage(label: kind.displayName, value: value)
    }

    private func makeTwoLineImage(label: String, value: String) -> NSImage {
        // 第一行指标名更小，第二行数值更大，突出比例值
        let labelFont = NSFont.systemFont(ofSize: 7, weight: .medium)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont]
        let valueAttrs: [NSAttributedString.Key: Any] = [.font: valueFont]

        let labelWidth = (label as NSString).size(withAttributes: labelAttrs).width
        let valueWidth = (value as NSString).size(withAttributes: valueAttrs).width
        let width = max(22, ceil(max(labelWidth, valueWidth)) + 6)
        let height: CGFloat = 22

        let image = NSImage(size: NSSize(width: width, height: height), flipped: false) { _ in
            let style = NSMutableParagraphStyle()
            style.alignment = .center
            style.lineBreakMode = .byClipping
            let labelRect = NSRect(x: 0, y: height - 9, width: width, height: 9)
            let valueRect = NSRect(x: 0, y: 0, width: width, height: height - 9)

            var labelDrawAttrs = labelAttrs
            labelDrawAttrs[.paragraphStyle] = style
            labelDrawAttrs[.foregroundColor] = NSColor.black
            var valueDrawAttrs = valueAttrs
            valueDrawAttrs[.paragraphStyle] = style
            valueDrawAttrs[.foregroundColor] = NSColor.black

            (label as NSString).draw(in: labelRect, withAttributes: labelDrawAttrs)
            (value as NSString).draw(in: valueRect, withAttributes: valueDrawAttrs)
            return true
        }
        image.isTemplate = true
        return image
    }

    private func formatBytes(_ value: UInt64) -> String {
        byteFormatter.string(fromByteCount: Int64(clamping: value))
    }

    @objc private func openMainWindow() {
        AppModel.current?.showMainWindow()
    }
}
