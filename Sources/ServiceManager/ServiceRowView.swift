import AppKit
import ServiceManagerCore
import SwiftUI

struct ServiceRowView: View {
    let service: ServiceConfig
    let groupName: String?
    let status: ServiceStatus
    let metrics: ServiceMetrics?
    let alertingMetrics: Set<MetricKind>

    let onStart: () -> Void
    let onStop: () -> Void
    let onRestart: () -> Void
    let onOpen: () -> Void
    let onRefresh: () -> Void
    let onLogs: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    private var canStart: Bool {
        status.state != .running && status.state != .starting
    }

    private var canStop: Bool {
        status.state == .running || status.state == .starting
    }

    private var canRestart: Bool {
        status.state == .running || status.state == .error
    }

    private var stateColor: Color {
        switch status.state {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .error: return .red
        case .stopped: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            StatusDot(state: status.state, size: 9)
                .padding(.top, 5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(service.name)
                        .font(.headline)
                        .lineLimit(1)

                    Text(service.id)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(nsColor: .quaternaryLabelColor).opacity(0.35))
                        )

                    if let groupName {
                        Text(groupName)
                            .font(.caption2)
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    }

                    if service.autoStart {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 9))
                            .foregroundStyle(.yellow)
                            .help(L("应用启动时自动启动"))
                    }
                    if service.restartOnCrash {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .help(L("异常退出后自动重启"))
                    }
                    if !alertingMetrics.isEmpty {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.red)
                            .help(L("资源占用超过预警阈值"))
                    }

                    Spacer(minLength: 0)
                }

                Text(service.command)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(service.command)

                if status.state == .running || status.state == .starting {
                    HStack(spacing: 6) {
                        MetricChip(
                            title: "CPU",
                            value: metrics.map { String(format: "%.0f%%", $0.cpuPercent) } ?? "—",
                            systemImage: "cpu",
                            alerting: alertingMetrics.contains(.cpu)
                        )
                        MetricChip(
                            title: "GPU",
                            value: metrics?.gpuPercent.map { String(format: "%.0f%%", $0) } ?? "—",
                            systemImage: "display",
                            alerting: alertingMetrics.contains(.gpu)
                        )
                        MetricChip(
                            title: L("内存"),
                            value: metrics.map { Self.formatBytes($0.memoryBytes) } ?? "—",
                            systemImage: "memorychip",
                            alerting: alertingMetrics.contains(.memory)
                        )
                        MetricChip(
                            title: L("运行"),
                            value: metrics.map { Self.formatUptime($0.uptime) } ?? "—",
                            systemImage: "clock"
                        )
                    }
                }

                HStack(spacing: 8) {
                    Text(status.state.displayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(stateColor)

                    if status.state == .running, let pid = status.pid {
                        Text("PID \(pid)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }

                    if let message = status.message, !message.isEmpty {
                        Text(message)
                            .font(.system(size: 10))
                            .foregroundStyle(status.state == .error ? Color.red : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if status.state == .starting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                    }
                }
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                RowIconButton(icon: "play.fill", help: L("启动"), disabled: !canStart, tint: .green, action: onStart)
                RowIconButton(icon: "stop.fill", help: L("停止"), disabled: !canStop, tint: .red, action: onStop)
                RowIconButton(icon: "arrow.clockwise", help: L("重启"), disabled: !canRestart, action: onRestart)
                RowIconButton(
                    icon: "arrow.up.right.square",
                    help: service.openableURL == nil ? L("未配置访问地址（可在服务设置中填写）") : L("打开服务地址"),
                    tint: .blue,
                    action: onOpen
                )
                RowIconButton(icon: "arrow.triangle.2.circlepath.circle", help: L("刷新状态"), action: onRefresh)
                RowIconButton(icon: "text.alignleft", help: L("查看日志"), action: onLogs)
            }
            .padding(.top, 2)
            .opacity(hovering ? 1 : 0.55)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(nsColor: .controlBackgroundColor))
                .shadow(color: .black.opacity(hovering ? 0.12 : 0.04), radius: 7, y: 2)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    !alertingMetrics.isEmpty
                        ? Color.red.opacity(0.55)
                        : (status.state == .error ? Color.red.opacity(0.35) : Color.primary.opacity(0.06)),
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onHover { hovering = $0 }
        .onDrag {
            NSItemProvider(object: service.id as NSString)
        }
        .help(L("拖动到左侧分组可快速调整归属"))
        .contextMenu {
            Button(L("编辑…"), action: onEdit)
            Button(L("查看日志"), action: onLogs)
            Button(L("刷新状态"), action: onRefresh)
            Divider()
            Button(L("启动")) { onStart() }
                .disabled(!canStart)
            Button(L("停止")) { onStop() }
                .disabled(!canStop)
            Button(L("重启")) { onRestart() }
                .disabled(!canRestart)
            Divider()
            Button(L("复制唯一标识")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(service.id, forType: .string)
            }
            Divider()
            Button(L("删除服务"), role: .destructive, action: onDelete)
        }
    }

    static func formatBytes(_ bytes: UInt64) -> String {
        let megabytes = Double(bytes) / 1_048_576
        if megabytes >= 1024 {
            return String(format: "%.1f GB", megabytes / 1024)
        }
        if megabytes >= 100 {
            return String(format: "%.0f MB", megabytes)
        }
        return String(format: "%.1f MB", megabytes)
    }

    static func formatUptime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%dh %02dm", hours, minutes) }
        if minutes > 0 { return String(format: "%dm %02ds", minutes, secs) }
        return "\(secs)s"
    }
}

// MARK: - 指标小标签

private struct MetricChip: View {
    let title: String
    let value: String
    let systemImage: String
    var alerting: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(alerting ? Color.red : Color.secondary)
            Text(title)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
            Text(value)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(alerting ? Color.red : Color.primary)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(alerting
                      ? Color.red.opacity(0.12)
                      : Color(nsColor: .quaternaryLabelColor).opacity(0.22))
        )
        .help(L("%@：%@", title, value))
    }
}
