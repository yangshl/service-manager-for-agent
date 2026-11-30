import Darwin
import Foundation
import ServiceManagerCore

// MARK: - 基础输出

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data(("错误：" + message + "\n").utf8))
    exit(code)
}

func usage() -> Never {
    print("""
    smctl —— Service Manager for Agent 本地服务 CLI

    用法：
      smctl [全局参数] <命令> [参数]

    命令：
      list                                    列出全部服务及状态
      status <id>                             查看单个服务
      start <id> | stop <id> | restart <id>   启动 / 停止 / 重启
      logs <id> [--lines 200]                 查看服务日志
      add --id ID --name NAME --command CMD   注册服务
          --dir /绝对路径 [--url https://localhost:3000]
          [--stop-cmd CMD] [--group GROUP]
          [--autostart] [--restart] [--env KEY=VALUE]...
          [--json '{"id":...}']
      remove <id>                             移除服务（运行中会先停止）
      groups                                  列出分组
      alerts                                  查看资源指标、预警设置与触发状态
      mcp                                     以 MCP stdio 服务运行（供 AI Agent 接入）
      actions --action start|stop|restart [--group GROUP | --ids a,b]
      health                                  检查 API
      api                                     显示 API 地址与 Token

    注册规则：
      id                  必填，2-64 位，以字母或数字开头，仅允许字母、数字、. _ -，全局唯一
      name                可选，默认与 id 相同
      command             必填，通过 /bin/zsh -lc 在工作目录中执行
      --dir               必填，必须是已存在的绝对路径，不接受 ~ 或相对路径
      --url               可选，服务访问地址（http/https），运行时可点击打开
      group               可选，分组 ID 或名称，不存在时自动创建
      stopCommand         可选，留空则停止时发送 SIGTERM，3 秒后 SIGKILL

    全局参数：
      --port <端口>     覆盖 API 端口（默认读取应用配置）
      --token <Token>   覆盖 API Token（默认读取本地 token 文件）

    示例：
      smctl list
      smctl add --id my-api --name "My API" --command "npm run dev" --dir /Users/you/code/api --url https://localhost:3000 --group Web --restart
                      --env PORT=3000
      smctl start my-api
      smctl remove my-api
    """)
    exit(0)
}

// MARK: - 解析参数

var values: [String: String] = [:]
var flags: Set<String> = []
var positionals: [String] = []
var envPairs: [String] = []

let valueOptions: Set<String> = [
    "port", "token", "json", "lines", "id", "name", "command",
    "stop-cmd", "dir", "group", "action", "ids", "env", "url"
]

let rawArguments = Array(CommandLine.arguments.dropFirst())
var index = 0
while index < rawArguments.count {
    let argument = rawArguments[index]
    if argument.hasPrefix("--") {
        let key = String(argument.dropFirst(2))
        if key == "help" {
            usage()
        } else if key == "autostart" || key == "restart" {
            flags.insert(key)
            index += 1
            continue
        } else if valueOptions.contains(key) {
            guard index + 1 < rawArguments.count else {
                fail("参数 \(argument) 缺少取值")
            }
            let value = rawArguments[index + 1]
            if key == "env" {
                envPairs.append(value)
            } else {
                values[key] = value
            }
            index += 2
            continue
        } else {
            fail("未知参数：\(argument)")
        }
    } else {
        positionals.append(argument)
        index += 1
    }
}

guard let command = positionals.first else {
    usage()
}
let commandArgs = Array(positionals.dropFirst())

// MARK: - 配置来源

func loadConfiguredPort() -> Int {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let data = try? Data(contentsOf: AppPaths.stateFile),
       let state = try? decoder.decode(AppState.self, from: data) {
        return state.settings.apiPort
    }
    return 47821
}

let port: Int = {
    if let raw = values["port"], let value = Int(raw) { return value }
    if let raw = ProcessInfo.processInfo.environment["SM_API_PORT"], let value = Int(raw) { return value }
    return loadConfiguredPort()
}()

let token: String = {
    if let value = values["token"] { return value }
    if let value = ProcessInfo.processInfo.environment["SM_API_TOKEN"], !value.isEmpty { return value }
    if let value = APIToken.current() { return value }
    if command == "mcp" { return "" }
    fail("未找到 API Token。请先启动 Service Manager for Agent，或通过 --token 指定。")
}()

let baseURL = "http://127.0.0.1:\(port)"

// MARK: - HTTP

struct CLIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

func request(_ method: String, _ path: String, body: Any? = nil) throws -> Data {
    guard let url = URL(string: baseURL + path) else {
        throw CLIError(message: "无效的 URL：\(baseURL + path)")
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.timeoutInterval = 20
    request.setValue(token, forHTTPHeaderField: "X-API-Token")
    if let body {
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    final class Box {
        var data: Data?
        var status: Int?
        var error: Error?
    }
    let box = Box()
    let semaphore = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
        box.data = data
        box.status = (response as? HTTPURLResponse)?.statusCode
        box.error = error
        semaphore.signal()
    }.resume()
    semaphore.wait()

    if let error = box.error {
        throw CLIError(message: "请求失败：\(error.localizedDescription)（Service Manager for Agent 是否已启动？）")
    }
    guard let data = box.data, let status = box.status else {
        throw CLIError(message: "无响应")
    }
    if status >= 400 {
        let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        throw CLIError(message: message?["error"] as? String ?? "HTTP \(status)")
    }
    return data
}

func printJSON(_ data: Data) {
    guard let object = try? JSONSerialization.jsonObject(with: data),
          let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else {
        print(String(decoding: data, as: UTF8.self))
        return
    }
    print(String(decoding: pretty, as: UTF8.self))
}

func escapePath(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
}

func parseEnvironmentPairs(_ pairs: [String]) -> [String: String] {
    var result: [String: String] = [:]
    for pair in pairs {
        guard let separator = pair.firstIndex(of: "=") else {
            fail("--env 格式应为 KEY=VALUE：\(pair)")
        }
        let key = String(pair[..<separator])
        let value = String(pair[pair.index(after: separator)...])
        result[key] = value
    }
    return result
}

// MARK: - MCP stdio 服务

struct MCPTool {
    let name: String
    let description: String
    let schema: [String: Any]
}

func mcpObject(properties: [String: Any], required: [String]) -> [String: Any] {
    ["type": "object", "properties": properties, "required": required]
}

let mcpTools: [MCPTool] = [
    MCPTool(
        name: "list_services",
        description: "列出全部服务及其运行状态、资源指标与预警状态",
        schema: mcpObject(properties: [:], required: [])
    ),
    MCPTool(
        name: "start_service",
        description: "启动指定服务",
        schema: mcpObject(
            properties: ["id": ["type": "string", "description": "服务唯一标识"]],
            required: ["id"]
        )
    ),
    MCPTool(
        name: "stop_service",
        description: "停止指定服务",
        schema: mcpObject(
            properties: ["id": ["type": "string", "description": "服务唯一标识"]],
            required: ["id"]
        )
    ),
    MCPTool(
        name: "restart_service",
        description: "重启指定服务",
        schema: mcpObject(
            properties: ["id": ["type": "string", "description": "服务唯一标识"]],
            required: ["id"]
        )
    ),
    MCPTool(
        name: "remove_service",
        description: "移除指定服务（运行中会先停止）",
        schema: mcpObject(
            properties: ["id": ["type": "string", "description": "服务唯一标识"]],
            required: ["id"]
        )
    ),
    MCPTool(
        name: "add_service",
        description: "注册新服务；workingDirectory 必须是已存在的绝对路径",
        schema: mcpObject(
            properties: [
                "id": ["type": "string", "description": "唯一标识，2-64 位字母/数字/.-_"],
                "name": ["type": "string", "description": "显示名称，默认与 id 相同"],
                "command": ["type": "string", "description": "启动命令，通过 /bin/zsh -lc 执行"],
                "workingDirectory": ["type": "string", "description": "已存在的绝对路径，例如 /Users/you/code/api"],
                "url": ["type": "string", "description": "服务访问地址（http/https），启动后可点击打开"],
                "group": ["type": "string", "description": "分组 ID 或名称，不存在时自动创建"],
                "stopCommand": ["type": "string", "description": "停止命令，可选"],
                "autoStart": ["type": "boolean", "description": "应用启动时自动启动"],
                "restartOnCrash": ["type": "boolean", "description": "异常退出后自动重启"],
                "environment": ["type": "object", "additionalProperties": ["type": "string"]]
            ],
            required: ["id", "command", "workingDirectory"]
        )
    ),
    MCPTool(
        name: "get_logs",
        description: "查看服务日志尾部",
        schema: mcpObject(
            properties: [
                "id": ["type": "string", "description": "服务唯一标识"],
                "lines": ["type": "integer", "description": "返回行数，默认 200", "minimum": 1, "maximum": 5000]
            ],
            required: ["id"]
        )
    ),
    MCPTool(
        name: "get_metrics",
        description: "查看所有服务的 CPU / GPU / 内存 / 运行时长指标与预警设置",
        schema: mcpObject(properties: [:], required: [])
    )
]

func writeRPC(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0A]))
}

func respondRPC(id: Any?, result: [String: Any]) {
    writeRPC(["jsonrpc": "2.0", "id": id ?? NSNull(), "result": result])
}

func respondRPCError(id: Any?, code: Int, message: String) {
    writeRPC([
        "jsonrpc": "2.0",
        "id": id ?? NSNull(),
        "error": ["code": code, "message": message]
    ])
}

func mcpString(_ value: Any?) -> String? {
    guard let text = value as? String else { return nil }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

func performTool(name: String, arguments: [String: Any]) throws -> String {
    func serviceID() throws -> String {
        guard let id = mcpString(arguments["id"]) else {
            throw CLIError(message: "缺少参数 id")
        }
        return id
    }

    switch name {
    case "list_services":
        return String(decoding: try request("GET", "/services"), as: UTF8.self)

    case "start_service", "stop_service", "restart_service":
        let id = try serviceID()
        let action = String(name.dropLast("_service".count))
        return String(decoding: try request("POST", "/services/\(escapePath(id))/\(action)"), as: UTF8.self)

    case "remove_service":
        let id = try serviceID()
        return String(decoding: try request("DELETE", "/services/\(escapePath(id))"), as: UTF8.self)

    case "get_logs":
        let id = try serviceID()
        let lines = (arguments["lines"] as? Int) ?? 200
        return String(decoding: try request("GET", "/services/\(escapePath(id))/logs?lines=\(max(1, min(lines, 5000)))"), as: UTF8.self)

    case "get_metrics":
        return String(decoding: try request("GET", "/alerts"), as: UTF8.self)

    case "add_service":
        guard let id = mcpString(arguments["id"]) else {
            throw CLIError(message: "缺少参数 id")
        }
        guard let command = mcpString(arguments["command"]) else {
            throw CLIError(message: "缺少参数 command")
        }
        guard let directory = mcpString(arguments["workingDirectory"]), directory.hasPrefix("/") else {
            throw CLIError(message: "workingDirectory 必须是绝对路径（以 / 开头），例如 /Users/you/code/api")
        }
        var body: [String: Any] = [
            "id": id,
            "command": command,
            "workingDirectory": directory
        ]
        if let name = mcpString(arguments["name"]) { body["name"] = name }
        if let url = mcpString(arguments["url"]) ?? mcpString(arguments["webURL"]) {
            body["webURL"] = url
        }
        if let group = mcpString(arguments["group"]) { body["group"] = group }
        if let stopCommand = mcpString(arguments["stopCommand"]) { body["stopCommand"] = stopCommand }
        if let autoStart = arguments["autoStart"] as? Bool { body["autoStart"] = autoStart }
        if let restart = arguments["restartOnCrash"] as? Bool { body["restartOnCrash"] = restart }
        if let rawEnvironment = arguments["environment"] as? [String: Any] {
            var environment: [String: String] = [:]
            for (key, value) in rawEnvironment {
                if let text = value as? String { environment[key] = text }
            }
            body["environment"] = environment
        }
        return String(decoding: try request("POST", "/services", body: body), as: UTF8.self)

    default:
        throw CLIError(message: "未知工具：\(name)")
    }
}

func handleRPCMessage(_ message: [String: Any]) {
    let id = message["id"]
    let method = message["method"] as? String ?? ""

    switch method {
    case "initialize":
        respondRPC(id: id, result: [
            "protocolVersion": "2024-11-05",
            "capabilities": ["tools": [:]],
            "serverInfo": ["name": "service-manager", "version": APIRouter.version]
        ])

    case "notifications/initialized", "notifications/cancelled":
        break

    case "ping":
        respondRPC(id: id, result: [:])

    case "tools/list":
        respondRPC(id: id, result: [
            "tools": mcpTools.map { tool in
                [
                    "name": tool.name,
                    "description": tool.description,
                    "inputSchema": tool.schema
                ] as [String: Any]
            }
        ])

    case "tools/call":
        guard let params = message["params"] as? [String: Any],
              let name = params["name"] as? String else {
            respondRPCError(id: id, code: -32602, message: "缺少 params.name")
            return
        }
        let arguments = params["arguments"] as? [String: Any] ?? [:]
        do {
            guard !token.isEmpty else {
                throw CLIError(message: "未找到 API Token，请先启动 Service Manager for Agent")
            }
            let text = try performTool(name: name, arguments: arguments)
            respondRPC(id: id, result: [
                "content": [["type": "text", "text": text]],
                "isError": false
            ])
        } catch {
            respondRPC(id: id, result: [
                "content": [["type": "text", "text": error.localizedDescription]],
                "isError": true
            ])
        }

    default:
        if id != nil {
            respondRPCError(id: id, code: -32601, message: "未知方法：\(method)")
        }
    }
}

func runMCPServer() -> Never {
    while let line = readLine(strippingNewline: true) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { continue }
        guard let data = trimmed.data(using: .utf8),
              let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            respondRPCError(id: nil, code: -32700, message: "Parse error")
            continue
        }
        handleRPCMessage(message)
    }
    exit(0)
}

// MARK: - 执行

do {
    switch command {
    case "list":
        printJSON(try request("GET", "/services"))

    case "status":
        guard let id = commandArgs.first else { fail("用法：smctl status <id>") }
        printJSON(try request("GET", "/services/\(escapePath(id))"))

    case "start", "stop", "restart":
        guard let id = commandArgs.first else { fail("用法：smctl \(command) <id>") }
        printJSON(try request("POST", "/services/\(escapePath(id))/\(command)"))

    case "logs":
        guard let id = commandArgs.first else { fail("用法：smctl logs <id> [--lines 200]") }
        let lines = values["lines"] ?? "300"
        let data = try request("GET", "/services/\(escapePath(id))/logs?lines=\(lines)")
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let log = object["log"] as? String {
            print(log.isEmpty ? "(暂无日志)" : log)
        } else {
            printJSON(data)
        }

    case "add":
        var body: [String: Any] = [:]
        if let rawJSON = values["json"] {
            guard let data = rawJSON.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                fail("--json 必须是合法的 JSON 对象")
            }
            body = object
        } else {
            guard let id = values["id"], let name = values["name"], let cmd = values["command"] else {
                fail("用法：smctl add --id ID --name NAME --command CMD [--dir PATH] [--group GROUP] ...")
            }
            guard let directory = values["dir"], !directory.isEmpty else {
                fail("必须使用 --dir 指定已存在的绝对路径工作目录，例如 --dir /Users/you/code/api")
            }
            guard directory.hasPrefix("/") else {
                fail("--dir 必须是绝对路径（以 / 开头），不接受 ~ 或相对路径：\(directory)")
            }
            body["id"] = id
            body["name"] = name
            body["command"] = cmd
            body["workingDirectory"] = directory
            if let stopCommand = values["stop-cmd"] { body["stopCommand"] = stopCommand }
            if let url = values["url"] { body["webURL"] = url }
            if let group = values["group"] { body["group"] = group }
            if flags.contains("autostart") { body["autoStart"] = true }
            if flags.contains("restart") { body["restartOnCrash"] = true }
            if !envPairs.isEmpty { body["environment"] = parseEnvironmentPairs(envPairs) }
        }
        printJSON(try request("POST", "/services", body: body))

    case "remove":
        guard let id = commandArgs.first else { fail("用法：smctl remove <id>") }
        printJSON(try request("DELETE", "/services/\(escapePath(id))"))

    case "groups":
        printJSON(try request("GET", "/groups"))

    case "alerts":
        printJSON(try request("GET", "/alerts"))

    case "mcp":
        runMCPServer()

    case "actions":
        guard let action = values["action"] else {
            fail("用法：smctl actions --action start|stop|restart [--group GROUP | --ids a,b]")
        }
        var body: [String: Any] = ["action": action]
        if let group = values["group"] { body["group"] = group }
        if let ids = values["ids"] {
            body["ids"] = ids.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
        }
        printJSON(try request("POST", "/actions", body: body))

    case "health":
        printJSON(try request("GET", "/health"))

    case "api":
        print("地址：\(baseURL)")
        print("Token：\(token)")
        print("配置文件：\(AppPaths.stateFile.path)")

    case "help":
        usage()

    default:
        fail("未知命令：\(command)（使用 smctl --help 查看用法）")
    }
} catch {
    fail(error.localizedDescription)
}
