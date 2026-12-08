import AppKit
import ServiceManagerCore
import SwiftUI

@main
struct ServiceManagerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        Window("Service Manager for Agent", id: "main") {
            ContentView()
                .environmentObject(model)
                .environmentObject(model.store)
                .environmentObject(model.runtime)
                .environment(\.locale, model.language.locale)
                .frame(minWidth: 1000, minHeight: 660)
        }
        .defaultSize(width: 1080, height: 720)
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu(L("服务")) {
                Button(L("添加服务")) { model.route = .addService }
                    .keyboardShortcut("n", modifiers: [.command])
                Button(L("刷新全部")) {
                    for service in model.store.services {
                        model.runtime.refresh(service)
                    }
                    model.showToast(L("已刷新全部服务状态"))
                }
                .keyboardShortcut("r", modifiers: [.command])
                Divider()
                Button(L("服务列表面板")) {
                    model.toggleServicePanel()
                }
                Button(L("设置…")) { model.route = .settings }
                    .keyboardShortcut(",", modifiers: [.command])
            }
        }
    }
}

// MARK: - 应用代理：Dock / 菜单栏交互与显示模式

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private let menuBarMetrics = MenuBarMetricsController()
    private var statusRebuildWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.appDelegate = self
        NotificationManager.shared.setup()
        applyDisplayMode()
        applyAppearance()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        statusRebuildWorkItem?.cancel()
        menuBarMetrics.stop()
        AppModel.current?.shutdown()
    }

    // MARK: 显示模式

    func applyDisplayMode() {
        guard let model = AppModel.current else { return }
        ServicePanelController.shared.close()

        let mode = model.store.settings.displayMode
        NSApp.setActivationPolicy(mode.showsDockIcon ? .regular : .accessory)

        let alert = model.store.settings.alert
        updateAlertBadge(alert.enabled && alert.channelDockBadge ? model.alertingMetrics.count : 0)

        // 切换激活策略会移除已存在的菜单栏项（Dock 与菜单栏模式尤其明显），
        // 需等策略生效后统一重建，否则菜单栏没有任何图标。
        statusRebuildWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let model = AppModel.current else { return }
            let current = model.store.settings.displayMode
            self.removeStatusItem()
            if current.showsMenuBarIcon {
                self.setupStatusItem()
            }
            self.menuBarMetrics.rebuild()
            let alert = model.store.settings.alert
            self.updateAlertBadge(alert.enabled && alert.channelDockBadge ? model.alertingMetrics.count : 0)
        }
        statusRebuildWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// 菜单栏指标设置变化后调用
    func applyMenuBarMetrics() {
        menuBarMetrics.apply()
    }

    /// 应用暗色 / 浅色外观
    func applyAppearance() {
        guard let model = AppModel.current else { return }
        switch model.store.settings.appearance {
        case .system:
            NSApp.appearance = nil
        case .light:
            NSApp.appearance = NSAppearance(named: .aqua)
        case .dark:
            NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    /// 界面语言切换后刷新菜单栏文案
    func applyLanguage() {
        menuBarMetrics.rebuild()
        if let model = AppModel.current {
            updateAlertBadge(model.store.settings.alert.enabled && model.store.settings.alert.channelDockBadge
                ? model.alertingMetrics.count : 0)
            if model.store.settings.displayMode.showsMenuBarIcon {
                statusItem?.button?.toolTip = L("Service Manager for Agent · 单击查看运行中的服务")
            }
        }
    }

    // MARK: 预警标记

    /// 按显示方式同时刷新 Dock 角标与菜单栏图标
    func updateAlertBadge(_ count: Int) {
        guard let model = AppModel.current else { return }
        let mode = model.store.settings.displayMode

        if mode.showsDockIcon {
            NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
        } else {
            NSApp.dockTile.badgeLabel = nil
        }

        guard mode.showsMenuBarIcon, let button = statusItem?.button else { return }
        let symbol = count > 0 ? "exclamationmark.triangle.fill" : "square.stack.3d.up.fill"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Service Manager for Agent")
        button.image?.isTemplate = true
        button.contentTintColor = count > 0 ? .systemRed : nil
        button.toolTip = count > 0
            ? L("Service Manager for Agent · %d 个服务资源预警", count)
            : L("Service Manager for Agent · 单击查看运行中的服务")
    }

    // MARK: Dock 交互

    /// 右键 Dock 图标时的菜单
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard AppModel.current?.store.settings.displayMode.showsDockIcon == true else { return nil }
        return makeActionMenu()
    }

    /// 左键单击 Dock 图标：打开主界面
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        AppModel.current?.showMainWindow()
        return false
    }

    // MARK: 菜单栏交互

    private func setupStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "ServiceManagerMain"
        item.isVisible = true
        if let button = item.button {
            let image = NSImage(systemSymbolName: "square.stack.3d.up.fill", accessibilityDescription: "Service Manager for Agent")
            image?.isTemplate = true
            button.image = image
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = L("Service Manager for Agent · 单击查看运行中的服务")
            button.title = ""
        }
        statusItem = item
    }

    private func removeStatusItem() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
        statusItem = nil
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRightClick = event?.type == .rightMouseUp
            || event?.modifierFlags.contains(.control) == true

        if isRightClick {
            showStatusMenu()
            return
        }

        guard let model = AppModel.current else { return }
        guard let window = sender.window else { return }
        let rect = window.convertToScreen(sender.convert(sender.bounds, to: nil))
        ServicePanelController.shared.toggle(
            model: model,
            at: NSPoint(x: rect.midX, y: rect.minY)
        )
    }

    private func showStatusMenu() {
        guard let statusItem else { return }
        let menu = makeActionMenu()
        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: 菜单与动作

    private func makeActionMenu() -> NSMenu {
        let menu = NSMenu()

        let mainItem = NSMenuItem(title: L("显示主界面"), action: #selector(showMainAction), keyEquivalent: "")
        mainItem.target = self
        menu.addItem(mainItem)

        let panelItem = NSMenuItem(title: L("服务列表…"), action: #selector(showPanelAction), keyEquivalent: "")
        panelItem.target = self
        menu.addItem(panelItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: L("退出 Service Manager for Agent"), action: #selector(quitAction), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        return menu
    }

    @objc private func showMainAction() {
        AppModel.current?.showMainWindow()
    }

    @objc private func showPanelAction() {
        guard let model = AppModel.current else { return }
        ServicePanelController.shared.show(model: model, at: NSEvent.mouseLocation)
    }

    @objc private func quitAction() {
        if let model = AppModel.current {
            model.quitApp()
        } else {
            NSApp.terminate(nil)
        }
    }
}
