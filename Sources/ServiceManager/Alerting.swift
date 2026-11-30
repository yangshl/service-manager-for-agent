import Foundation
import ServiceManagerCore
import UserNotifications

// MARK: - 预警事件

struct AlertEvent: Identifiable {
    let id = UUID()
    let serviceID: String
    let serviceName: String
    let metric: MetricKind
    let value: Double
    let thresholdPercent: Double
    let durationSeconds: Int
    let firedAt: Date

    var summary: String {
        let valueText = String(format: "%.0f%%", value)
        return L("%@ %@ 占用 %@ 超过阈值 %d%%，已持续 %d 秒",
                 serviceName, metric.displayName, valueText, Int(thresholdPercent), durationSeconds)
    }
}

struct AlertEvaluation {
    var events: [AlertEvent] = []
    /// 已触发预警的服务及其指标
    var activeMetrics: [String: Set<MetricKind>] = [:]
}

// MARK: - 预警判定

/// 按「指标超过阈值且持续达到设定时长」触发一次预警，恢复后自动解除
@MainActor
final class AlertCenter {
    private struct Key: Hashable {
        let serviceID: String
        let metric: MetricKind
    }

    private struct Breach {
        var startedAt: Date
        var fired: Bool
    }

    private var breaches: [Key: Breach] = [:]

    func reset(serviceID: String) {
        breaches = breaches.filter { $0.key.serviceID != serviceID }
    }

    func resetAll() {
        breaches.removeAll()
    }

    func evaluate(
        samples: [String: ServiceMetrics],
        names: [String: String],
        settings: AlertSettings,
        totalMemory: UInt64,
        now: Date = Date()
    ) -> AlertEvaluation {
        guard settings.enabled else {
            breaches.removeAll()
            return AlertEvaluation()
        }

        var evaluation = AlertEvaluation()
        let rules: [(MetricKind, MetricAlertRule)] = [
            (.cpu, settings.cpu),
            (.gpu, settings.gpu),
            (.memory, settings.memory)
        ]

        for (serviceID, metrics) in samples {
            var values: [MetricKind: Double] = [.cpu: metrics.cpuPercent]
            if let gpu = metrics.gpuPercent { values[.gpu] = gpu }
            if totalMemory > 0 {
                values[.memory] = Double(metrics.memoryBytes) / Double(totalMemory) * 100
            }

            for (metric, rule) in rules where rule.enabled {
                let key = Key(serviceID: serviceID, metric: metric)
                guard let value = values[metric] else {
                    breaches.removeValue(forKey: key)
                    continue
                }

                guard value >= rule.thresholdPercent else {
                    breaches.removeValue(forKey: key)
                    continue
                }

                var breach = breaches[key] ?? Breach(startedAt: now, fired: false)
                if !breach.fired,
                   now.timeIntervalSince(breach.startedAt) >= Double(max(0, settings.durationSeconds)) {
                    breach.fired = true
                    evaluation.events.append(AlertEvent(
                        serviceID: serviceID,
                        serviceName: names[serviceID] ?? serviceID,
                        metric: metric,
                        value: value,
                        thresholdPercent: rule.thresholdPercent,
                        durationSeconds: settings.durationSeconds,
                        firedAt: now
                    ))
                }
                breaches[key] = breach

                if breach.fired {
                    evaluation.activeMetrics[serviceID, default: []].insert(metric)
                }
            }
        }

        // 清理已停止服务的残留计时
        let liveIDs = Set(samples.keys)
        breaches = breaches.filter { liveIDs.contains($0.key.serviceID) }
        return evaluation
    }
}

// MARK: - 系统通知

@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    private var didSetup = false

    /// 启动时注册代理，但不主动弹授权框
    func setup() {
        guard !didSetup else { return }
        didSetup = true
        UNUserNotificationCenter.current().delegate = self
    }

    /// 用户开启「系统通知」渠道时再申请授权
    func ensureAuthorization() {
        setup()
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            guard settings.authorizationStatus == .notDetermined else { return }
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        }
    }

    func notify(_ event: AlertEvent) {
        setup()
        let content = UNMutableNotificationContent()
        content.title = L("资源占用预警")
        content.body = event.summary
        content.sound = .default
        let identifier = "alert-\(event.serviceID)-\(event.metric.rawValue)-\(Int(event.firedAt.timeIntervalSince1970))"
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }
}

// MARK: - Webhook 推送

enum WebhookSender {
    static func send(urlString: String, kind: WebhookKind, event: AlertEvent) {
        let target = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, let url = resolveURL(kind: kind, raw: target) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10

        switch kind {
        case .generic:
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: genericPayload(event))

        case .wecom:
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "msgtype": "text",
                "text": ["content": message(event)]
            ])

        case .bark:
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: [
                "title": L("资源占用预警"),
                "body": message(event),
                "group": "ServiceManager"
            ])

        case .serverChan:
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            let title = percentEncode(L("资源占用预警"))
            let desp = percentEncode(message(event))
            request.httpBody = "title=\(title)&desp=\(desp)".data(using: .utf8)
        }

        URLSession.shared.dataTask(with: request).resume()
    }

    private static func message(_ event: AlertEvent) -> String {
        event.summary + L("（ServiceManager）")
    }

    private static func genericPayload(_ event: AlertEvent) -> [String: Any] {
        let formatter = ISO8601DateFormatter()
        return [
            "type": "service_resource_alert",
            "serviceID": event.serviceID,
            "serviceName": event.serviceName,
            "metric": event.metric.rawValue,
            "metricLabel": event.metric.displayName,
            "value": (event.value * 10).rounded() / 10,
            "thresholdPercent": event.thresholdPercent,
            "durationSeconds": event.durationSeconds,
            "timestamp": formatter.string(from: event.firedAt)
        ]
    }

    private static func resolveURL(kind: WebhookKind, raw: String) -> URL? {
        switch kind {
        case .generic:
            guard let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return nil }
            return url

        case .wecom:
            if raw.lowercased().hasPrefix("http") {
                return URL(string: raw)
            }
            let key = percentEncode(raw)
            return URL(string: "https://qyapi.weixin.qq.com/cgi-bin/webhook/send?key=\(key)")

        case .bark:
            if raw.lowercased().hasPrefix("http") {
                return URL(string: raw)
            }
            let key = percentEncode(raw)
            return URL(string: "https://api.day.app/\(key)")

        case .serverChan:
            if raw.lowercased().hasPrefix("http") {
                return URL(string: raw)
            }
            var key = raw
            if key.lowercased().hasPrefix("sctp") {
                key = String(key.dropFirst(4))
            }
            return URL(string: "https://sctapi.ftqq.com/\(percentEncode(key)).send")
        }
    }

    private static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}
