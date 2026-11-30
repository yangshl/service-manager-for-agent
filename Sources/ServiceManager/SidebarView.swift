import ServiceManagerCore
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ServiceStore
    @EnvironmentObject private var runtime: ServiceRuntime

    @State private var groupSheet: GroupSheet?
    @State private var deleteTarget: ServiceGroup?

    private enum GroupSheet: Identifiable {
        case create
        case rename(ServiceGroup)

        var id: String {
            switch self {
            case .create: return "create"
            case .rename(let group): return "rename-\(group.id)"
            }
        }
    }

    private var ungroupedCount: Int {
        store.services.filter { $0.groupID == nil }.count
    }

    private var runningCount: Int {
        store.services.filter { runtime.status(for: $0.id).state == .running }.count
    }

    var body: some View {
        List(selection: $model.selection) {
            Section {
                SidebarSmartRow(
                    title: L("全部服务"),
                    icon: "square.stack.3d.up.fill",
                    count: store.services.count
                )
                .tag(SidebarSelection.all)

                SidebarSmartRow(
                    title: L("未分组"),
                    icon: "tray",
                    count: ungroupedCount
                )
                .tag(SidebarSelection.ungrouped)
                .modifier(ServiceDropTarget(groupID: nil) { serviceID in
                    model.moveService(id: serviceID, toGroup: nil)
                })
            }

            Section(header: Text(L("分组"))) {
                ForEach(store.orderedGroups) { group in
                    SidebarGroupRow(
                        group: group,
                        count: store.services(inGroup: group.id).count,
                        isPinned: store.pinnedGroupID == group.id
                    )
                    .tag(SidebarSelection.group(group.id))
                    .modifier(ServiceDropTarget(groupID: group.id) { serviceID in
                        model.moveService(id: serviceID, toGroup: group.id)
                    })
                    .contextMenu {
                        Button(L("批量启动")) { runBatch(.start, group: group) }
                        Button(L("批量停止")) { runBatch(.stop, group: group) }
                        Button(L("批量重启")) { runBatch(.restart, group: group) }
                        Divider()
                        if store.pinnedGroupID == group.id {
                            Button(L("取消置顶")) {
                                store.unpinGroup()
                                model.showToast(L("已取消置顶：%@", group.name))
                            }
                        } else {
                            Button(L("置顶分组")) {
                                store.pinGroup(id: group.id)
                                model.showToast(L("已置顶：%@", group.name))
                            }
                        }
                        Button(L("重命名…")) { groupSheet = .rename(group) }
                        Button(L("删除分组"), role: .destructive) { deleteTarget = group }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
        .navigationTitle("Service Manager for Agent")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    groupSheet = .create
                } label: {
                    Label(L("新建分组"), systemImage: "folder.badge.plus")
                }
                .help(L("新建分组"))
            }
        }
        .sheet(item: $groupSheet) { sheet in
            switch sheet {
            case .create:
                GroupNameSheet(title: L("新建分组")) { name in
                    do {
                        let group = try store.addGroup(name: name)
                        model.selection = .group(group.id)
                        model.showToast(L("已创建分组：%@", group.name))
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
            case .rename(let group):
                GroupNameSheet(title: L("重命名分组"), initialName: group.name) { name in
                    do {
                        try store.renameGroup(id: group.id, to: name)
                        model.showToast(L("分组已重命名"))
                        return nil
                    } catch {
                        return error.localizedDescription
                    }
                }
            }
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L("删除分组"), role: .destructive) {
                if let group = deleteTarget {
                    if case .group(let selectedID)? = model.selection, selectedID == group.id {
                        model.selection = .all
                    }
                    store.deleteGroup(id: group.id)
                    model.showToast(L("已删除分组：%@", group.name))
                }
                deleteTarget = nil
            }
            Button(L("取消"), role: .cancel) { deleteTarget = nil }
        } message: {
            Text(L("组内服务会移动到「未分组」，服务配置不会被删除。"))
        }
    }

    private var deleteTitle: String {
        guard let group = deleteTarget else { return L("删除分组？") }
        return L("删除分组「%@」？", group.name)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack(spacing: 6) {
                Circle()
                    .fill(model.apiStatusColor)
                    .frame(width: 7, height: 7)
                Text(model.apiStatusText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            HStack(spacing: 10) {
                Text(L("运行中 %d/%d", runningCount, store.services.count))
                Text(L("分组 %d", store.groups.count))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)

            if let error = store.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(.red)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 10)
        .padding(.top, 4)
    }

    private func runBatch(_ action: BatchAction, group: ServiceGroup) {
        let services = store.services(inGroup: group.id)
        Task { await model.batch(action, services: services) }
    }
}

// MARK: - 侧边栏行

private struct SidebarSmartRow: View {
    let title: String
    let icon: String
    let count: Int

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text(title)
            Spacer()
            Text("\(count)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

private struct SidebarGroupRow: View {
    let group: ServiceGroup
    let count: Int
    var isPinned: Bool = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "folder.fill")
                .foregroundStyle(Color.accentColor.opacity(0.85))
                .frame(width: 18)
            Text(group.name)
                .lineLimit(1)
            if isPinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                    .help(L("已置顶"))
            }
            Spacer()
            Text("\(count)")
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

// MARK: - 拖拽投放

private struct ServiceDropTarget: ViewModifier {
    let groupID: String?
    let onDropService: (String) -> Void

    @State private var isTargeted = false

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(isTargeted ? Color.accentColor.opacity(0.18) : Color.clear)
                    .padding(.horizontal, -4)
            )
            .onDrop(of: [.plainText], isTargeted: $isTargeted) { providers in
                var handled = false
                for provider in providers where provider.canLoadObject(ofClass: NSString.self) {
                    handled = true
                    _ = provider.loadObject(ofClass: NSString.self) { value, _ in
                        guard let serviceID = value as? String else { return }
                        Task { @MainActor in
                            onDropService(serviceID)
                        }
                    }
                }
                return handled
            }
    }
}

// MARK: - 分组命名

private struct GroupNameSheet: View {
    let title: String
    let onSave: (String) -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var errorMessage: String?

    init(title: String, initialName: String = "", onSave: @escaping (String) -> String?) {
        self.title = title
        self.onSave = onSave
        _name = State(initialValue: initialName)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.headline)

            TextField(L("分组名称"), text: $name)
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button(L("取消")) { dismiss() }
                Button(L("保存"), action: save)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func save() {
        if let message = onSave(name.trimmingCharacters(in: .whitespacesAndNewlines)) {
            errorMessage = message
        } else {
            dismiss()
        }
    }
}
