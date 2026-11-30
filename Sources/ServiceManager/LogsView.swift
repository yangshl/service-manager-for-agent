import AppKit
import ServiceManagerCore
import SwiftUI

struct LogsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var runtime: ServiceRuntime

    let service: ServiceConfig

    @State private var text = ""
    @State private var follow = true

    private let timer = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(service.name)
                            .font(.headline)
                        StatusPill(status: runtime.status(for: service.id))
                    }
                    Text(runtime.logFileURL(service.id).path)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                Toggle(L("自动刷新"), isOn: $follow)
                    .toggleStyle(.switch)
                    .controlSize(.small)

                Button(L("清空")) {
                    runtime.clearLog(id: service.id)
                    reload()
                }

                Button(L("打开日志文件")) {
                    NSWorkspace.shared.activateFileViewerSelecting([runtime.logFileURL(service.id)])
                }

                Button(L("关闭")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    Text(text.isEmpty ? L("暂无日志输出") : text)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(text.isEmpty ? .secondary : .primary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .id("log-bottom")
                }
                .background(Color(nsColor: .textBackgroundColor))
                .onChange(of: text) { _, _ in
                    guard follow else { return }
                    withAnimation(.easeOut(duration: 0.15)) {
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
                .onAppear {
                    reload()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        proxy.scrollTo("log-bottom", anchor: .bottom)
                    }
                }
            }
        }
        .frame(width: 840, height: 560)
        .onReceive(timer) { _ in
            if follow { reload() }
        }
    }

    private func reload() {
        text = runtime.logTail(id: service.id, lines: 600)
    }
}

struct StatusPill: View {
    let status: ServiceStatus

    private var color: Color {
        switch status.state {
        case .running: return .green
        case .starting, .stopping: return .orange
        case .error: return .red
        case .stopped: return .secondary
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(status.state.displayName)
                .font(.caption2)
                .foregroundStyle(color)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.12)))
    }
}
