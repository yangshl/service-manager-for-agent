import ServiceManagerCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ServiceStore

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            ServiceListView(scope: model.selection ?? .all)
        }
        .background(WindowOpener())
        .sheet(item: $model.route) { route in
            switch route {
            case .addService:
                ServiceEditorView(draft: ServiceDraft(), isNew: true)
            case .editService(let id):
                if let config = store.service(id: id) {
                    ServiceEditorView(draft: ServiceDraft(config: config), isNew: false)
                } else {
                    MissingContentView()
                }
            case .logs(let id):
                if let config = store.service(id: id) {
                    LogsView(service: config)
                } else {
                    MissingContentView()
                }
            case .settings:
                SettingsView()
            }
        }
    }
}

private struct MissingContentView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            Text(L("服务已不存在"))
                .font(.headline)
            Button(L("关闭")) { dismiss() }
        }
        .padding(40)
        .frame(width: 320, height: 180)
    }
}

/// 记录打开主窗口的动作，供 Dock / 菜单栏入口复用
private struct WindowOpener: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                AppModel.current?.registerMainWindowOpener {
                    openWindow(id: "main")
                }
            }
    }
}

// MARK: - 通用状态指示

struct StatusDot: View {
    let state: ServiceState
    var size: CGFloat = 10

    var color: Color {
        switch state {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .error: return .red
        case .stopped: return Color(nsColor: .tertiaryLabelColor)
        }
    }

    var body: some View {
        ZStack {
            if state == .running {
                Circle()
                    .fill(color.opacity(0.25))
                    .frame(width: size * 2.2, height: size * 2.2)
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2.2, height: size * 2.2)
        .help(state.displayName)
    }
}

struct RowIconButton: View {
    let icon: String
    let help: String
    var disabled: Bool = false
    var tint: Color? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .disabled(disabled)
        .help(help)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : (tint ?? Color.primary))
    }
}
