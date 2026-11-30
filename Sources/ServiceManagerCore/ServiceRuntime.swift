import Combine
import Darwin
import Foundation

/// 服务进程运行时：直接调用系统 shell 执行命令，无第三方依赖
@MainActor
public final class ServiceRuntime: ObservableObject {
    public static let maxRestartAttempts = 5

    @Published public private(set) var statuses: [String: ServiceStatus] = [:]

    /// 由上层提供最新配置（用于自动重启时读取最新命令）
    public var configProvider: ((String) -> ServiceConfig?)?
    /// 由上层提供全部服务配置（用于发现外部启动的进程）
    public var servicesProvider: (() -> [ServiceConfig])?

    public let logsDirectory: URL

    private final class Managed {
        let id: String
        let process: Process
        let config: ServiceConfig
        let startedAt: Date
        var intentionalStop = false
        var handled = false
        var restartAttempt: Int
        var restartTask: Task<Void, Never>?
        var outputHandle: FileHandle?

        init(
            id: String,
            process: Process,
            config: ServiceConfig,
            restartAttempt: Int,
            outputHandle: FileHandle?,
            startedAt: Date = Date()
        ) {
            self.id = id
            self.process = process
            self.config = config
            self.restartAttempt = restartAttempt
            self.outputHandle = outputHandle
            self.startedAt = startedAt
        }
    }

    private var managed: [String: Managed] = [:]
    /// 非本应用启动、但命令与工作目录匹配的进程（例如在终端里手动启动）
    private var externalPIDs: [String: Int32] = [:]
    private var externalStartedAt: [String: Date] = [:]
    private var lastExternalScan = Date.distantPast
    private var pollTimer: Timer?

    public init(root: URL = AppPaths.supportDir) {
        self.logsDirectory = root.appendingPathComponent("Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        startPolling()
    }

    deinit {
        pollTimer?.invalidate()
    }

    // MARK: - 状态

    public func status(for id: String) -> ServiceStatus {
        statuses[id] ?? ServiceStatus(state: .stopped)
    }

    public func isRunning(_ id: String) -> Bool {
        if let info = managed[id], info.process.isRunning { return true }
        if let pid = externalPIDs[id], kill(pid, 0) == 0 { return true }
        return false
    }

    public var runningServiceIDs: [String] {
        managed.filter { $0.value.process.isRunning }.map(\.key)
            + externalPIDs.filter { kill($0.value, 0) == 0 }.map(\.key)
    }

    /// 服务本次启动时间（用于计算运行时长）
    public func startDate(for id: String) -> Date? {
        if let info = managed[id], info.process.isRunning {
            return info.startedAt
        }
        if let pid = externalPIDs[id], kill(pid, 0) == 0 {
            return externalStartedAt[id]
        }
        return nil
    }

    /// 服务进程树（根进程 + 所有后代），用于汇总资源占用
    public func processTreePIDs(for id: String) -> [Int32] {
        let root: Int32?
        if let info = managed[id], info.process.isRunning {
            root = info.process.processIdentifier
        } else if let pid = externalPIDs[id], kill(pid, 0) == 0 {
            root = pid
        } else {
            root = nil
        }
        guard let root, root > 0 else { return [] }
        return [root] + ProcessTree.descendants(of: root)
    }

    private func setStatus(
        _ id: String,
        _ state: ServiceState,
        pid: Int32? = nil,
        message: String? = nil
    ) {
        statuses[id] = ServiceStatus(state: state, pid: pid, message: message, updatedAt: Date())
    }

    // MARK: - 启动

    @discardableResult
    public func start(_ config: ServiceConfig, attempt: Int = 0) -> Bool {
        if let existing = managed[config.id], existing.process.isRunning {
            setStatus(config.id, .running, pid: existing.process.processIdentifier)
            return true
        }
        // 已在外部（终端等）运行时不重复启动
        if let pid = externalPIDs[config.id], kill(pid, 0) == 0 {
            setStatus(config.id, .running, pid: pid, message: L("进程已在外部运行（PID %d）", pid))
            return true
        }
        if adoptExternalProcessIfRunning(config), let pid = externalPIDs[config.id] {
            setStatus(config.id, .running, pid: pid, message: L("进程已在外部运行（PID %d）", pid))
            return true
        }

        let directory = config.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard directory.hasPrefix("/") else {
            setStatus(config.id, .error, message: L("工作目录必须是绝对路径（以 / 开头）：%@", directory))
            return false
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            setStatus(config.id, .error, message: L("工作目录不存在：%@", directory))
            return false
        }

        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        let logURL = logFileURL(config.id)
        appendLogLine(config.id, "\n" + L("===== %@ 启动：%@ =====", Self.timeFormatter.string(from: Date()), config.command))

        guard let outputHandle = Self.openAppend(logURL) else {
            setStatus(config.id, .error, message: L("无法写入日志文件：%@", logURL.path))
            return false
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", config.command]
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = outputHandle
        process.standardError = outputHandle

        var environment = ProcessInfo.processInfo.environment
        if environment["PATH"] == nil || environment["PATH"]!.isEmpty {
            environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        }
        for (key, value) in config.environment {
            environment[key] = value
        }
        environment["SERVICE_MANAGER_ID"] = config.id
        environment["SERVICE_MANAGER_NAME"] = config.name
        process.environment = environment

        let info = Managed(
            id: config.id,
            process: process,
            config: config,
            restartAttempt: attempt,
            outputHandle: outputHandle
        )

        process.terminationHandler = { [weak self] finished in
            Task { @MainActor [weak self] in
                self?.handleTermination(id: config.id, process: finished)
            }
        }

        do {
            try process.run()
        } catch {
            try? outputHandle.close()
            appendLogLine(config.id, L("启动失败：%@", error.localizedDescription))
            setStatus(config.id, .error, message: L("启动失败：%@", error.localizedDescription))
            return false
        }

        managed[config.id] = info
        let message = attempt > 0 ? L("已自动重启（第 %d 次）", attempt) : nil
        setStatus(config.id, .running, pid: process.processIdentifier, message: message)
        return true
    }

    // MARK: - 停止

    public func stop(_ config: ServiceConfig) async {
        await stopService(id: config.id)
    }

    public func stopService(id: String) async {
        guard let info = managed[id] else {
            await stopExternalService(id: id)
            return
        }

        info.intentionalStop = true
        info.restartTask?.cancel()
        setStatus(id, .stopping, pid: info.process.processIdentifier)

        let config = configProvider?(id) ?? info.config
        if !config.stopCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let directory = config.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
            await runShell(config.stopCommand, serviceID: id, directory: directory, timeout: 10)
        }

        let pid = info.process.processIdentifier
        if info.process.isRunning {
            appendLogLine(id, L("===== %@ 停止 =====", Self.timeFormatter.string(from: Date())))
            terminateTree(pid: pid, signal: SIGTERM)
            for _ in 0..<30 {
                if !info.process.isRunning { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            if info.process.isRunning {
                terminateTree(pid: pid, signal: SIGKILL)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            if info.process.isRunning {
                info.process.terminate()
            }
        }

        info.handled = true
        try? info.outputHandle?.close()
        info.outputHandle = nil
        if managed[id] === info { managed[id] = nil }
        setStatus(id, .stopped)
    }

    /// 启动前同步确认是否已在外部运行（避免重复拉起导致端口冲突）
    private func adoptExternalProcessIfRunning(_ config: ServiceConfig) -> Bool {
        let directory = URL(fileURLWithPath: config.workingDirectory).resolvingSymlinksInPath().path
        let tokens = Self.matchTokens(for: config)
        guard directory.hasPrefix("/"), !tokens.isEmpty else { return false }

        var excluded = Set<Int32>()
        for (_, info) in managed where info.process.isRunning {
            let pid = info.process.processIdentifier
            excluded.insert(pid)
            excluded.formUnion(ProcessTree.descendants(of: pid))
        }

        let matcher = ServiceMatcher(id: config.id, directory: directory, tokens: tokens)
        guard let item = Self.detectExternalProcesses([matcher], excluding: excluded)[config.id] else {
            return false
        }
        externalPIDs[config.id] = item.pid
        externalStartedAt[config.id] = item.startedAt
        return true
    }

    /// 停止外部启动的进程（连同其子进程）
    private func stopExternalService(id: String) async {
        guard let pid = externalPIDs[id], kill(pid, 0) == 0 else {
            externalPIDs[id] = nil
            externalStartedAt[id] = nil
            setStatus(id, .stopped)
            return
        }

        setStatus(id, .stopping, pid: pid)
        appendLogLine(id, L("===== %@ 停止外部进程（PID %d） =====", Self.timeFormatter.string(from: Date()), pid))
        terminateTree(pid: pid, signal: SIGTERM)
        for _ in 0..<30 {
            if kill(pid, 0) != 0 { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if kill(pid, 0) == 0 {
            terminateTree(pid: pid, signal: SIGKILL)
            try? await Task.sleep(nanoseconds: 200_000_000)
        }
        externalPIDs[id] = nil
        externalStartedAt[id] = nil
        setStatus(id, .stopped, message: L("已停止外部进程"))
    }

    public func restart(_ config: ServiceConfig) async {
        await stopService(id: config.id)
        let latest = configProvider?(config.id) ?? config
        _ = start(latest)
    }

    // MARK: - 刷新

    public func refresh(_ config: ServiceConfig) {
        refresh(id: config.id)
    }

    public func refresh(id: String) {
        if let info = managed[id] {
            if info.process.isRunning {
                setStatus(id, .running, pid: info.process.processIdentifier)
            } else {
                handleTermination(id: id, process: info.process)
            }
            return
        }
        if let pid = externalPIDs[id], kill(pid, 0) == 0 {
            setStatus(id, .running, pid: pid)
            return
        }
        externalPIDs[id] = nil
        externalStartedAt[id] = nil
        if let current = statuses[id], [.running, .starting, .stopping].contains(current.state) {
            setStatus(id, .stopped)
        } else if statuses[id] == nil {
            setStatus(id, .stopped)
        }
        // 可能是刚在外部启动，立即重新扫描一次
        requestExternalScan(force: true)
    }

    public func forget(id: String) {
        managed[id]?.restartTask?.cancel()
        try? managed[id]?.outputHandle?.close()
        managed.removeValue(forKey: id)
        externalPIDs.removeValue(forKey: id)
        externalStartedAt.removeValue(forKey: id)
        statuses.removeValue(forKey: id)
    }

    // MARK: - 退出清理

    /// 应用退出时同步终止所有由本应用启动的进程
    public func shutdown() {
        for (_, info) in managed {
            info.intentionalStop = true
            info.restartTask?.cancel()
            guard info.process.isRunning else { continue }
            let pid = info.process.processIdentifier
            terminateTree(pid: pid, signal: SIGTERM)
        }
        // 给进程一个短暂退出窗口
        usleep(300_000)
        for (_, info) in managed where info.process.isRunning {
            terminateTree(pid: info.process.processIdentifier, signal: SIGKILL)
        }
        managed.removeAll()
    }

    // MARK: - 自动重启 / 退出处理

    private func handleTermination(id: String, process: Process) {
        guard let info = managed[id], info.process === process, !info.handled else { return }
        info.handled = true
        try? info.outputHandle?.close()
        info.outputHandle = nil

        let config = configProvider?(id) ?? info.config
        let code = process.terminationStatus

        if info.intentionalStop {
            if managed[id] === info { managed[id] = nil }
            setStatus(id, .stopped)
            return
        }

        appendLogLine(id, L("===== %@ 进程退出，code=%d =====", Self.timeFormatter.string(from: Date()), code))

        if process.terminationReason == .exit && code == 0 {
            if managed[id] === info { managed[id] = nil }
            setStatus(id, .stopped, message: L("进程已退出"))
            return
        }

        if config.restartOnCrash, info.restartAttempt < Self.maxRestartAttempts {
            info.restartAttempt += 1
            let attempt = info.restartAttempt
            let delay = min(10.0, Double(attempt) * 2.0)
            setStatus(
                id,
                .starting,
                message: L("异常退出（code %d），%d 秒后自动重启（第 %d/%d 次）", code, Int(delay), attempt, Self.maxRestartAttempts)
            )
            info.restartTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let self, self.managed[id] === info else { return }
                    self.managed[id] = nil
                    let latest = self.configProvider?(id) ?? config
                    _ = self.start(latest, attempt: attempt)
                }
            }
            return
        }

        if managed[id] === info { managed[id] = nil }
        setStatus(id, .error, message: L("进程异常退出（code %d）", code))
    }

    private func startPolling() {
        let timer = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.poll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func poll() {
        for (id, info) in managed where !info.handled {
            if info.process.isRunning {
                if statuses[id]?.state != .running {
                    setStatus(id, .running, pid: info.process.processIdentifier)
                }
            } else {
                handleTermination(id: id, process: info.process)
            }
        }
        requestExternalScan()
    }

    // MARK: - 外部进程检测

    private struct ProcessEntry {
        let pid: Int32
        let argv: [String]
    }

    private struct ServiceMatcher {
        let id: String
        let directory: String
        let tokens: [String]
    }

    private var externalScanInFlight = false

    /// 检测在应用之外（终端、IDE 等）启动的服务进程，并同步为运行中状态
    public func requestExternalScan(force: Bool = false) {
        let now = Date()
        if !force, now.timeIntervalSince(lastExternalScan) < 4 { return }
        guard !externalScanInFlight else { return }
        lastExternalScan = now
        guard let services = servicesProvider?() else { return }

        var managedPIDs = Set<Int32>()
        for (_, info) in managed where info.process.isRunning {
            let pid = info.process.processIdentifier
            managedPIDs.insert(pid)
            managedPIDs.formUnion(ProcessTree.descendants(of: pid))
        }

        let matchers: [ServiceMatcher] = services.compactMap { service in
            guard managed[service.id] == nil else { return nil }
            let directory = URL(fileURLWithPath: service.workingDirectory).resolvingSymlinksInPath().path
            let tokens = Self.matchTokens(for: service)
            guard directory.hasPrefix("/"), !tokens.isEmpty else { return nil }
            return ServiceMatcher(id: service.id, directory: directory, tokens: tokens)
        }

        guard !matchers.isEmpty else {
            if !externalPIDs.isEmpty { applyExternalScan([:]) }
            return
        }

        externalScanInFlight = true
        Task.detached(priority: .utility) { [matchers, managedPIDs] in
            let found = Self.detectExternalProcesses(matchers, excluding: managedPIDs)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.externalScanInFlight = false
                self.applyExternalScan(found)
            }
        }
    }

    private func applyExternalScan(_ found: [String: (pid: Int32, startedAt: Date)]) {
        let previous = externalPIDs
        var started: [String: Date] = [:]
        for (id, item) in found {
            started[id] = previous[id] == item.pid ? (externalStartedAt[id] ?? item.startedAt) : item.startedAt
        }
        externalPIDs = found.mapValues(\.pid)
        externalStartedAt = started

        for (id, item) in found {
            let current = statuses[id]
            if current?.state == .running, current?.pid == item.pid { continue }
            let note = current?.state == .running
                ? current?.message
                : L("检测到外部启动的进程（PID %d）", item.pid)
            setStatus(id, .running, pid: item.pid, message: note)
        }
        for (id, pid) in previous where found[id] == nil {
            guard managed[id] == nil else { continue }
            if statuses[id]?.pid == pid, statuses[id]?.state == .running {
                setStatus(id, .stopped)
            }
        }
    }

    private nonisolated static func detectExternalProcesses(
        _ matchers: [ServiceMatcher],
        excluding excluded: Set<Int32>
    ) -> [String: (pid: Int32, startedAt: Date)] {
        let shells: Set<String> = ["zsh", "sh", "bash", "dash", "login", "sudo", "env", "launchd"]
        let selfPID = Int32(getpid())
        var result: [String: (pid: Int32, startedAt: Date)] = [:]

        for entry in snapshotProcesses() {
            guard entry.pid > 0, entry.pid != selfPID, !excluded.contains(entry.pid) else { continue }
            let executable = (entry.argv[0] as NSString).lastPathComponent
            guard !shells.contains(executable) else { continue }

            for matcher in matchers where result[matcher.id] == nil {
                guard tokensMatch(entry.argv, tokens: matcher.tokens) else { continue }
                guard let cwd = workingDirectory(of: entry.pid) else { continue }
                let base = matcher.directory.hasSuffix("/") ? matcher.directory : matcher.directory + "/"
                guard cwd == matcher.directory || cwd.hasPrefix(base) else { continue }
                result[matcher.id] = (entry.pid, startTime(of: entry.pid) ?? Date())
                break
            }
        }
        return result
    }

    private nonisolated static func snapshotProcesses() -> [ProcessEntry] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-ww", "-axo", "pid=,command="]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        var entries: [ProcessEntry] = []
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            guard fields.count == 2, let pid = Int32(fields[0]) else { continue }
            let argv = fields[1].split(separator: " ").map(String.init)
            guard !argv.isEmpty else { continue }
            entries.append(ProcessEntry(pid: pid, argv: argv))
        }
        return entries
    }

    private nonisolated static func startTime(of pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) > 0 else { return nil }
        return Date(
            timeIntervalSince1970:
                TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000
        )
    }

    private nonisolated static func workingDirectory(of pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) > 0 else { return nil }
        return withUnsafePointer(to: &info.pvi_cdir.vip_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { cString in
                String(cString: cString)
            }
        }
    }

    /// 从启动命令中提取可用于识别进程的脚本/路径标识
    private nonisolated static func matchTokens(for command: String) -> [String] {
        let extensions: Set<String> = [
            "js", "mjs", "cjs", "ts", "py", "sh", "rb", "php", "pl", "jar", "war", "go", "swift", "rs"
        ]
        var result: [String] = []
        for raw in command.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }) {
            let token = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            guard !token.isEmpty, !token.hasPrefix("-") else { continue }
            guard !token.contains("=") || token.contains("/") else { continue }
            let ext = (token as NSString).pathExtension.lowercased()
            // 路径/脚本名，或 uvicorn 等「模块:应用」写法
            let isModuleSpec = token.contains(":") && !token.contains("//")
            guard token.contains("/") || extensions.contains(ext) || isModuleSpec else { continue }
            if !result.contains(token) { result.append(token) }
        }
        return result
    }

    /// 服务的进程识别标识：直接命令 + package.json 脚本展开（如 npm start → node server.js）
    private nonisolated static func matchTokens(for config: ServiceConfig) -> [String] {
        var tokens = matchTokens(for: config.command)
        if let script = expandedScriptCommand(
            config.command,
            workingDirectory: config.workingDirectory
        ) {
            for token in matchTokens(for: script) where !tokens.contains(token) {
                tokens.append(token)
            }
        }
        return tokens
    }

    /// 把 npm / yarn / pnpm / bun 的脚本命令展开为 package.json 中的实际命令
    private nonisolated static func expandedScriptCommand(
        _ command: String,
        workingDirectory: String
    ) -> String? {
        let parts = command
            .split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" })
            .map(String.init)
        guard let first = parts.first else { return nil }
        let manager = (first as NSString).lastPathComponent
        guard ["npm", "yarn", "pnpm", "bun", "cnpm"].contains(manager) else { return nil }

        var index = 1
        while index < parts.count, parts[index].hasPrefix("-") { index += 1 }
        if index < parts.count, ["run", "run-script"].contains(parts[index]) { index += 1 }
        guard index < parts.count else { return nil }
        let scriptName = parts[index]

        let packageURL = URL(fileURLWithPath: workingDirectory)
            .appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: packageURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let scripts = object["scripts"] as? [String: Any],
              let script = scripts[scriptName] as? String else { return nil }
        return script
    }

    private nonisolated static func tokensMatch(_ argv: [String], tokens: [String]) -> Bool {
        for token in tokens {
            for argument in argv {
                if argument == token || argument.hasSuffix("/" + token) { return true }
            }
        }
        return false
    }

    // MARK: - 访问地址探测

    /// 探测服务进程正在监听的端口，生成访问地址（用于未配置访问地址时）
    public func suggestedURL(for id: String) async -> URL? {
        let pids = processTreePIDs(for: id)
        guard !pids.isEmpty else { return nil }
        let ports = await Task.detached(priority: .userInitiated) { Self.listeningPorts(pids: pids) }.value
        guard let port = ports.min() else { return nil }
        return URL(string: "http://localhost:\(port)")
    }

    private nonisolated static func listeningPorts(pids: [Int32]) -> [Int] {
        guard !pids.isEmpty else { return [] }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = [
            "-nP", "-a", "-p", pids.map(String.init).joined(separator: ","),
            "-iTCP", "-sTCP:LISTEN", "-Fn"
        ]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return []
        }
        let watchdog = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 2, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        var ports: [Int] = []
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) where line.hasPrefix("n") {
            guard let colon = line.lastIndex(of: ":") else { continue }
            guard let port = Int(line[line.index(after: colon)...]), port > 0 else { continue }
            if !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    // MARK: - Shell 辅助

    private func runShell(_ command: String, serviceID: String, directory: String, timeout: TimeInterval) async {
        appendLogLine(serviceID, L("----- 执行停止命令：%@ -----", command))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: directory)
        process.environment = ProcessInfo.processInfo.environment
        process.standardInput = FileHandle.nullDevice

        let logURL = logFileURL(serviceID)
        let handle = Self.openAppend(logURL)
        process.standardOutput = handle ?? FileHandle.nullDevice
        process.standardError = handle ?? FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            try? handle?.close()
            return
        }

        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        if process.isRunning {
            terminateTree(pid: process.processIdentifier, signal: SIGKILL)
        }
        process.waitUntilExit()
        try? handle?.close()
    }

    private func terminateTree(pid: Int32, signal: Int32) {
        guard pid > 0 else { return }
        kill(-pid, signal)
        let tree = descendants(of: pid)
        for child in tree.reversed() {
            kill(child, signal)
        }
        kill(pid, signal)
    }

    private func descendants(of pid: Int32) -> [Int32] {
        var result: [Int32] = []
        var queue: [Int32] = [pid]
        var visited = Set<Int32>()
        while let current = queue.popLast() {
            guard visited.insert(current).inserted else { continue }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
            process.arguments = ["-P", String(current)]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                continue
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let text = String(decoding: data, as: UTF8.self)
            let children = text
                .split(whereSeparator: \.isNewline)
                .compactMap { Int32($0.trimmingCharacters(in: .whitespaces)) }
            result.append(contentsOf: children)
            queue.append(contentsOf: children)
        }
        return result
    }

    // MARK: - 日志

    public func logFileURL(_ id: String) -> URL {
        logsDirectory.appendingPathComponent("\(id).log")
    }

    public func logTail(id: String, lines: Int = 300) -> String {
        let url = logFileURL(id)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        let maxBytes: UInt64 = 256 * 1024
        let size = (try? handle.seekToEnd()) ?? 0
        let start = size > maxBytes ? size - maxBytes : 0
        do {
            try handle.seek(toOffset: start)
        } catch {
            return ""
        }
        let data = (try? handle.readToEnd()) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: newline)...])
        }
        let allLines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return allLines.suffix(max(1, lines)).joined(separator: "\n")
    }

    public func clearLog(id: String) {
        let url = logFileURL(id)
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        do {
            try handle.truncate(atOffset: 0)
        } catch {
            // 忽略
        }
        try? handle.close()
    }

    private func appendLogLine(_ id: String, _ line: String) {
        let url = logFileURL(id)
        guard let handle = Self.openAppend(url) else { return }
        if let data = (line + "\n").data(using: .utf8) {
            handle.write(data)
        }
        try? handle.close()
    }

    private static func openAppend(_ url: URL) -> FileHandle? {
        let fd = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()
}
