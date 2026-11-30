import Foundation

/// 本地 API 路由：供 AI Agent 注册 / 移除 / 启停服务
@MainActor
public final class APIRouter {
    nonisolated public static var version: String { "1.0.0" }

    private let store: ServiceStore
    private let runtime: ServiceRuntime
    private let token: String
    private let isoFormatter = ISO8601DateFormatter()

    /// 当前服务资源指标（由应用层注入）
    public var metricsProvider: ((String) -> ServiceMetrics?)?
    /// 当前服务的预警指标集合（由应用层注入）
    public var alertingProvider: ((String) -> Set<MetricKind>)?

    public init(store: ServiceStore, runtime: ServiceRuntime, token: String) {
        self.store = store
        self.runtime = runtime
        self.token = token
        isoFormatter.formatOptions = [.withInternetDateTime]
    }

    // MARK: - 入口

    public func handle(_ request: HTTPRequest) async -> HTTPResponse {
        if request.method == "OPTIONS" {
            return HTTPResponse(status: 204)
        }

        let path = normalizedPath(request.path)

        if path == "/health" {
            return .json([
                "ok": true,
                "app": "Service Manager for Agent",
                "version": Self.version
            ])
        }

        guard isAuthorized(request) else {
            return .error(L("未授权：请在请求头携带 X-API-Token 或 Authorization: Bearer <token>"), status: 401)
        }

        if path == "/" {
            return .json([
                "app": "Service Manager for Agent",
                "version": Self.version,
                "endpoints": [
                    "GET /health",
                    "GET /services",
                    "POST /services",
                    "GET /services/{id}",
                    "PATCH /services/{id}",
                    "DELETE /services/{id}",
                    "POST /services/{id}/start",
                    "POST /services/{id}/stop",
                    "POST /services/{id}/restart",
                    "POST /services/{id}/refresh",
                    "GET /services/{id}/logs?lines=200",
                    "POST /actions",
                    "GET /alerts",
                    "GET /groups",
                    "POST /groups",
                    "PATCH /groups/{id}",
                    "DELETE /groups/{id}"
                ],
                "rules": [
                    "id：必填，2-64 位，以字母或数字开头，仅允许字母、数字、点、下划线、短横线，且全局唯一",
                    "name：可选，默认与 id 相同",
                    "command：必填，通过 /bin/zsh -lc 在工作目录中执行",
                    "workingDirectory：必填，必须是已存在的绝对路径（以 / 开头），不接受 ~ 或相对路径",
                    "webURL：可选，服务访问地址（http/https），服务运行时可在主界面或面板点击打开",
                    "group / groupID：可选，可填分组 ID 或名称，分组不存在时自动创建",
                    "stopCommand：可选，停止时先执行；留空则发送 SIGTERM，3 秒后 SIGKILL",
                    "autoStart：可选，true 表示应用启动时自动启动",
                    "restartOnCrash：可选，true 表示异常退出后自动重启，最多 5 次",
                    "资源指标：GET /alerts 或任意服务返回中的 metrics 字段，包含 cpuPercent / gpuPercent / memoryBytes / uptimeSeconds；GPU 为系统整体占用，无法获取时为 null",
                    "资源预警：可在应用设置中启停，按 CPU / GPU / 内存比例与持续时间触发，渠道支持任务栏图标角标、系统通知、Webhook"
                ]
            ])
        }

        if path == "/alerts" {
            return alertsResponse()
        }

        let parts = path.split(separator: "/").map(String.init)
        guard let head = parts.first else {
            return .error("Not Found", status: 404)
        }

        switch head {
        case "services":
            return await handleServices(request, parts: parts)
        case "groups":
            return handleGroups(request, parts: parts)
        case "actions":
            return await handleActions(request)
        default:
            return .error(L("未知接口：%@", path), status: 404)
        }
    }

    // MARK: - 服务

    private func handleServices(_ request: HTTPRequest, parts: [String]) async -> HTTPResponse {
        if parts.count == 1 {
            switch request.method {
            case "GET":
                return .json(["ok": true, "services": store.services.map(serviceJSON)])
            case "POST":
                return createService(request)
            default:
                return .error(L("不支持的方法"), status: 405)
            }
        }

        let id = parts[1]
        guard let existing = store.service(id: id) else {
            return .error(L("服务不存在：%@", id), status: 404)
        }

        if parts.count == 2 {
            switch request.method {
            case "GET":
                return .json(["ok": true, "service": serviceJSON(existing)])
            case "PATCH":
                return updateService(request, existing: existing)
            case "DELETE":
                await runtime.stopService(id: id)
                store.removeService(id: id)
                runtime.forget(id: id)
                return .json(["ok": true, "removed": id])
            default:
                return .error(L("不支持的方法"), status: 405)
            }
        }

        guard parts.count == 3 else {
            return .error(L("未知接口"), status: 404)
        }

        let action = parts[2]
        if action == "logs", request.method == "GET" {
            let requested = Int(request.query["lines"] ?? "") ?? 300
            let lines = min(max(requested, 1), 5000)
            return .json([
                "ok": true,
                "id": id,
                "log": runtime.logTail(id: id, lines: lines)
            ])
        }

        guard request.method == "POST" else {
            return .error(L("不支持的方法"), status: 405)
        }

        switch action {
        case "start":
            let latest = store.service(id: id) ?? existing
            let ok = runtime.start(latest)
            return actionResponse(id: id, ok: ok)
        case "stop":
            await runtime.stopService(id: id)
            return actionResponse(id: id, ok: true)
        case "restart":
            let latest = store.service(id: id) ?? existing
            await runtime.restart(latest)
            return actionResponse(id: id, ok: true)
        case "refresh":
            runtime.refresh(id: id)
            return actionResponse(id: id, ok: true)
        default:
            return .error(L("未知操作：%@", action), status: 404)
        }
    }

    private func createService(_ request: HTTPRequest) -> HTTPResponse {
        guard let payload = decodePayload(request) else {
            return .error(L("请求体必须是 JSON 对象"), status: 400)
        }
        guard let id = payload.id?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty else {
            return .error(L("缺少字段 id（唯一标识）"), status: 400)
        }
        guard let command = payload.command?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty else {
            return .error(L("缺少字段 command（启动命令）"), status: 400)
        }

        guard let rawDirectory = payload.workingDirectory?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawDirectory.isEmpty else {
            return .error(L("缺少 workingDirectory：注册服务必须提供绝对路径的工作目录，例如 /Users/you/code/api"), status: 400)
        }
        guard rawDirectory.hasPrefix("/") else {
            return .error(L("workingDirectory 必须是绝对路径（以 / 开头），不接受 ~ 或相对路径：%@", rawDirectory), status: 400)
        }
        let workingDirectory = (rawDirectory as NSString).standardizingPath

        let groupRaw = payload.groupID ?? payload.group
        let groupID = resolveGroupID(groupRaw)

        let config = ServiceConfig(
            id: id,
            name: (payload.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 } ?? id,
            command: command,
            stopCommand: payload.stopCommand ?? "",
            workingDirectory: workingDirectory,
            webURL: (payload.webURL ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            groupID: groupID,
            autoStart: payload.autoStart ?? false,
            restartOnCrash: payload.restartOnCrash ?? false,
            environment: payload.environment ?? [:],
            notes: payload.notes ?? ""
        )

        do {
            let saved = try store.addService(config)
            return .json(["ok": true, "service": serviceJSON(saved)], status: 201)
        } catch {
            return errorResponse(error)
        }
    }

    private func updateService(_ request: HTTPRequest, existing: ServiceConfig) -> HTTPResponse {
        guard let payload = decodePayload(request) else {
            return .error(L("请求体必须是 JSON 对象"), status: 400)
        }

        var config = existing
        if let name = payload.name { config.name = name }
        if let command = payload.command { config.command = command }
        if let stopCommand = payload.stopCommand { config.stopCommand = stopCommand }
        if let directory = payload.workingDirectory {
            let trimmed = directory.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.hasPrefix("/") else {
                return .error(L("workingDirectory 必须是绝对路径（以 / 开头），不接受 ~ 或相对路径：%@", trimmed), status: 400)
            }
            config.workingDirectory = (trimmed as NSString).standardizingPath
        }
        if let rawGroup = payload.groupID ?? payload.group {
            config.groupID = resolveGroupID(rawGroup)
        }
        if let autoStart = payload.autoStart { config.autoStart = autoStart }
        if let restartOnCrash = payload.restartOnCrash { config.restartOnCrash = restartOnCrash }
        if let environment = payload.environment { config.environment = environment }
        if let notes = payload.notes { config.notes = notes }
        if let webURL = payload.webURL {
            config.webURL = webURL.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        do {
            try store.updateService(config)
            return .json(["ok": true, "service": serviceJSON(store.service(id: existing.id) ?? config)])
        } catch {
            return errorResponse(error)
        }
    }

    // MARK: - 批量操作

    private func handleActions(_ request: HTTPRequest) async -> HTTPResponse {
        guard request.method == "POST" else {
            return .error(L("不支持的方法"), status: 405)
        }
        guard let payload = request.jsonObject else {
            return .error(L("请求体必须是 JSON 对象"), status: 400)
        }
        guard let action = payload["action"] as? String,
              ["start", "stop", "restart", "refresh"].contains(action) else {
            return .error(L("action 必须是 start / stop / restart / refresh"), status: 400)
        }

        var targets: [ServiceConfig] = []
        if let ids = payload["ids"] as? [String], !ids.isEmpty {
            targets = ids.compactMap { store.service(id: $0) }
            if targets.count != ids.count {
                let found = Set(targets.map(\.id))
                let missing = ids.filter { !found.contains($0) }
                return .error(L("服务不存在：%@", missing.joined(separator: ", ")), status: 404)
            }
        } else if let rawGroup = payload["group"] as? String, !rawGroup.isEmpty {
            let groupID = store.group(id: rawGroup)?.id
                ?? store.groups.first(where: { $0.name.caseInsensitiveCompare(rawGroup) == .orderedSame })?.id
            guard let groupID else {
                return .error(L("分组不存在：%@", rawGroup), status: 404)
            }
            targets = store.services(inGroup: groupID)
        } else {
            targets = store.services
        }

        var results: [[String: Any]] = []
        for config in targets {
            switch action {
            case "start":
                runtime.start(config)
            case "stop":
                await runtime.stopService(id: config.id)
            case "restart":
                await runtime.restart(config)
            case "refresh":
                runtime.refresh(config)
            default:
                break
            }
            let status = runtime.status(for: config.id)
            results.append([
                "id": config.id,
                "state": status.state.rawValue,
                "message": status.message ?? ""
            ])
        }

        return .json(["ok": true, "action": action, "results": results])
    }

    // MARK: - 分组

    private func handleGroups(_ request: HTTPRequest, parts: [String]) -> HTTPResponse {
        if parts.count == 1 {
            switch request.method {
            case "GET":
                let groups = store.groups.map { group -> [String: Any] in
                    [
                        "id": group.id,
                        "name": group.name,
                        "serviceCount": store.services(inGroup: group.id).count
                    ]
                }
                return .json(["ok": true, "groups": groups])
            case "POST":
                guard let payload = request.jsonObject,
                      let name = payload["name"] as? String else {
                    return .error(L("缺少字段 name"), status: 400)
                }
                do {
                    let group = try store.addGroup(name: name)
                    return .json([
                        "ok": true,
                        "group": ["id": group.id, "name": group.name, "serviceCount": 0]
                    ], status: 201)
                } catch {
                    return errorResponse(error)
                }
            default:
                return .error(L("不支持的方法"), status: 405)
            }
        }

        let id = parts[1]
        guard let group = store.group(id: id) else {
            return .error(L("分组不存在：%@", id), status: 404)
        }

        switch request.method {
        case "PATCH":
            guard let payload = request.jsonObject, let name = payload["name"] as? String else {
                return .error(L("缺少字段 name"), status: 400)
            }
            do {
                try store.renameGroup(id: group.id, to: name)
                return .json(["ok": true, "group": ["id": group.id, "name": name]])
            } catch {
                return errorResponse(error)
            }
        case "DELETE":
            store.deleteGroup(id: group.id)
            return .json(["ok": true, "removed": group.id])
        default:
            return .error(L("不支持的方法"), status: 405)
        }
    }

    // MARK: - 辅助

    private struct ServicePayload: Decodable {
        var id: String?
        var name: String?
        var command: String?
        var stopCommand: String?
        var workingDirectory: String?
        var webURL: String?
        var group: String?
        var groupID: String?
        var autoStart: Bool?
        var restartOnCrash: Bool?
        var environment: [String: String]?
        var notes: String?
    }

    private func decodePayload(_ request: HTTPRequest) -> ServicePayload? {
        guard !request.body.isEmpty else { return nil }
        return try? JSONDecoder().decode(ServicePayload.self, from: request.body)
    }

    private func resolveGroupID(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let group = store.group(id: raw) { return group.id }
        if let group = store.groups.first(where: { $0.name.caseInsensitiveCompare(raw) == .orderedSame }) {
            return group.id
        }
        return (try? store.addGroup(name: raw))?.id
    }

    private func actionResponse(id: String, ok: Bool) -> HTTPResponse {
        guard let config = store.service(id: id) else {
            return .error(L("服务不存在：%@", id), status: 404)
        }
        let status = runtime.status(for: id)
        return .json([
            "ok": ok,
            "service": serviceJSON(config),
            "status": statusJSON(status)
        ], status: ok ? 200 : 500)
    }

    private func errorResponse(_ error: Error) -> HTTPResponse {
        if case ServiceValidationError.duplicateID = error {
            return .error(error.localizedDescription, status: 409)
        }
        return .error(error.localizedDescription, status: 400)
    }

    private func serviceJSON(_ config: ServiceConfig) -> [String: Any] {
        let status = runtime.status(for: config.id)
        let alerting = alertingProvider?(config.id) ?? []
        return [
            "id": config.id,
            "name": config.name,
            "command": config.command,
            "stopCommand": config.stopCommand,
            "workingDirectory": config.workingDirectory,
            "webURL": config.webURL,
            "groupID": config.groupID ?? "",
            "groupName": store.groupName(id: config.groupID) ?? "",
            "autoStart": config.autoStart,
            "restartOnCrash": config.restartOnCrash,
            "environment": config.environment,
            "notes": config.notes,
            "createdAt": isoFormatter.string(from: config.createdAt),
            "updatedAt": isoFormatter.string(from: config.updatedAt),
            "status": statusJSON(status),
            "metrics": metricsJSON(metricsProvider?(config.id)),
            "alerting": !alerting.isEmpty,
            "alertingMetrics": alerting.map(\.rawValue).sorted()
        ]
    }

    private func metricsJSON(_ metrics: ServiceMetrics?) -> Any {
        guard let metrics else { return NSNull() }
        return [
            "cpuPercent": (metrics.cpuPercent * 10).rounded() / 10,
            "gpuPercent": metrics.gpuPercent.map { (($0 * 10).rounded() / 10) as Any } ?? NSNull(),
            "memoryBytes": metrics.memoryBytes,
            "uptimeSeconds": Int(metrics.uptime),
            "sampledAt": isoFormatter.string(from: metrics.sampledAt)
        ] as [String: Any]
    }

    private func alertsResponse() -> HTTPResponse {
        let alert = store.settings.alert
        let settingsJSON: [String: Any] = [
            "enabled": alert.enabled,
            "refreshInterval": store.settings.refreshInterval,
            "durationSeconds": alert.durationSeconds,
            "cpu": ["enabled": alert.cpu.enabled, "thresholdPercent": alert.cpu.thresholdPercent],
            "gpu": ["enabled": alert.gpu.enabled, "thresholdPercent": alert.gpu.thresholdPercent],
            "memory": ["enabled": alert.memory.enabled, "thresholdPercent": alert.memory.thresholdPercent],
            "channels": [
                "dockBadge": alert.channelDockBadge,
                "notification": alert.channelNotification,
                "webhook": alert.channelWebhook,
                "webhookKind": alert.webhookKind.rawValue,
                "webhookURL": alert.webhookURL
            ]
        ]
        let services: [[String: Any]] = store.services.map { config in
            let status = runtime.status(for: config.id)
            let alerting = alertingProvider?(config.id) ?? []
            return [
                "id": config.id,
                "name": config.name,
                "state": status.state.rawValue,
                "metrics": metricsJSON(metricsProvider?(config.id)),
                "alerting": !alerting.isEmpty,
                "alertingMetrics": alerting.map(\.rawValue).sorted()
            ]
        }
        return .json(["ok": true, "settings": settingsJSON, "services": services])
    }

    private func statusJSON(_ status: ServiceStatus) -> [String: Any] {
        [
            "state": status.state.rawValue,
            "pid": status.pid.map { Int($0) } ?? 0,
            "message": status.message ?? "",
            "updatedAt": isoFormatter.string(from: status.updatedAt)
        ]
    }

    private func normalizedPath(_ raw: String) -> String {
        var path = raw
        if let query = path.firstIndex(of: "?") {
            path = String(path[path.startIndex..<query])
        }
        if path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path.isEmpty ? "/" : path
    }

    private func isAuthorized(_ request: HTTPRequest) -> Bool {
        if let value = request.headers["x-api-token"], constantTimeEquals(value, token) {
            return true
        }
        if let auth = request.headers["authorization"] {
            let prefix = "bearer "
            if auth.lowercased().hasPrefix(prefix),
               constantTimeEquals(String(auth.dropFirst(prefix.count)), token) {
                return true
            }
        }
        if let queryToken = request.query["token"], constantTimeEquals(queryToken, token) {
            return true
        }
        return false
    }

    private func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let left = Array(lhs.utf8)
        let right = Array(rhs.utf8)
        guard left.count == right.count else { return false }
        var difference: UInt8 = 0
        for index in left.indices {
            difference |= left[index] ^ right[index]
        }
        return difference == 0
    }
}
