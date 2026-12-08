import ServiceManagerCore
import SwiftUI

struct ServiceListView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var store: ServiceStore
    @EnvironmentObject private var runtime: ServiceRuntime
    @Environment(\.colorScheme) private var colorScheme

    let scope: SidebarSelection

    @State private var searchText = ""
    @State private var pendingDelete: ServiceConfig?

    private var scopedServices: [ServiceConfig] {
        switch scope {
        case .all:
            return store.servicesPinnedFirst
        case .ungrouped:
            return store.services.filter { $0.groupID == nil }
        case .group(let id):
            return store.services.filter { $0.groupID == id }
        }
    }

    private var visibleServices: [ServiceConfig] {
        let keyword = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !keyword.isEmpty else { return scopedServices }
        return scopedServices.filter {
            $0.name.lowercased().contains(keyword)
                || $0.id.lowercased().contains(keyword)
                || $0.command.lowercased().contains(keyword)
        }
    }

    private var title: String {
        switch scope {
        case .all:
            return L("全部服务")
        case .ungrouped:
            return L("未分组")
        case .group(let id):
            return store.group(id: id)?.name ?? L("分组")
        }
    }

    private var runningCount: Int {
        scopedServices.filter { runtime.status(for: $0.id).state == .running }.count
    }

    private var errorCount: Int {
        scopedServices.filter { runtime.status(for: $0.id).state == .error }.count
    }

    private var summaryText: String {
        var parts = [L("%d 个服务", scopedServices.count), L("%d 个运行中", runningCount)]
        if errorCount > 0 { parts.append(L("%d 个异常", errorCount)) }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .navigationTitle("Service Manager for Agent")
        .searchable(text: $searchText, placement: .toolbar, prompt: Text(L("搜索服务名称、标识或命令")))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    model.toggleAppearance(currentlyDark: colorScheme == .dark)
                } label: {
                    Label(
                        colorScheme == .dark ? L("浅色") : L("深色"),
                        systemImage: colorScheme == .dark ? "sun.max" : "moon"
                    )
                }
                .help(colorScheme == .dark ? L("切换到浅色外观") : L("切换到深色外观"))

                Button {
                    for service in store.services {
                        runtime.refresh(service)
                    }
                    model.showToast(L("已刷新全部服务状态"))
                } label: {
                    Label(L("刷新全部"), systemImage: "arrow.clockwise")
                }
                .help(L("刷新全部服务状态"))

                Button {
                    model.route = .settings
                } label: {
                    Label(L("设置"), systemImage: "gearshape")
                }
                .help(L("设置"))
            }
        }
        .confirmationDialog(
            pendingDelete.map { L("删除服务「%@」？", $0.name) } ?? L("删除服务？"),
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(L("删除"), role: .destructive) {
                if let service = pendingDelete {
                    model.delete(service)
                }
                pendingDelete = nil
            }
            Button(L("取消"), role: .cancel) { pendingDelete = nil }
        } message: {
            Text(L("若服务正在运行会先尝试停止，配置将从本地删除。"))
        }
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.title2.bold())
                Text(summaryText)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Menu {
                Button(L("全部启动")) { runBatch(.start) }
                Button(L("全部停止")) { runBatch(.stop) }
                Button(L("全部重启")) { runBatch(.restart) }
            } label: {
                Label(L("批量操作"), systemImage: "square.stack.3d.down.right")
            }
            .fixedSize()
            .disabled(scopedServices.isEmpty)
            .help(L("对当前分组的服务执行批量操作"))

            Button {
                model.route = .addService
            } label: {
                Label(L("添加服务"), systemImage: "plus")
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    @ViewBuilder
    private var content: some View {
        if visibleServices.isEmpty {
            emptyState
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(visibleServices) { service in
                        ServiceRowView(
                            service: service,
                            groupName: store.groupName(id: service.groupID),
                            status: runtime.status(for: service.id),
                            metrics: model.metrics[service.id],
                            alertingMetrics: model.alertingMetrics[service.id] ?? [],
                            onStart: { model.start(service) },
                            onStop: { Task { await model.stop(service) } },
                            onRestart: { Task { await model.restart(service) } },
                            onOpen: { model.openServicePage(service) },
                            onRefresh: { model.refresh(service) },
                            onLogs: { model.route = .logs(service.id) },
                            onEdit: { model.route = .editService(service.id) },
                            onDelete: { pendingDelete = service }
                        )
                    }
                }
                .padding(20)
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "square.stack.3d.up.slash")
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.tertiary)
            Text(searchText.isEmpty ? L("这里还没有服务") : L("没有匹配的服务"))
                .font(.headline)
            Text(searchText.isEmpty
                 ? L("点击「添加服务」配置启动命令，或将服务拖拽到左侧分组。")
                 : L("试试其他关键词。"))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
            if searchText.isEmpty {
                Button {
                    model.route = .addService
                } label: {
                    Label(L("添加服务"), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(40)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(model.apiStatusColor)
                .frame(width: 7, height: 7)
            Text("AI Agent API：\(model.apiBaseURL)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)

            Text(L("· 资源指标每 %d 秒刷新", store.settings.refreshInterval))
                .font(.caption2)
                .foregroundStyle(.tertiary)

            Spacer()

            if !model.toast.isEmpty {
                Text(model.toast)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(.bar)
        .animation(.easeInOut(duration: 0.2), value: model.toast)
    }

    private func runBatch(_ action: BatchAction) {
        let services = scopedServices
        Task { await model.batch(action, services: services) }
    }
}
