import Darwin
import Foundation

// MARK: - 采样目标

/// 一条服务指标采样目标：根进程 + 当前进程树
public struct MetricsTarget: Sendable {
    public var id: String
    public var pids: [Int32]
    public var startedAt: Date?

    public init(id: String, pids: [Int32], startedAt: Date?) {
        self.id = id
        self.pids = pids
        self.startedAt = startedAt
    }
}

// MARK: - 单进程采样

public struct ProcessUsage {
    public var cpuSeconds: Double
    public var memoryBytes: UInt64

    public init(cpuSeconds: Double, memoryBytes: UInt64) {
        self.cpuSeconds = cpuSeconds
        self.memoryBytes = memoryBytes
    }
}

/// 通过 proc_pid_rusage 读取进程累计 CPU 时间与物理内存占用
public enum ProcessMetricsSampler {
    /// rusage 中的 CPU 时间以 mach 绝对时间单位计数，需按 timebase 换算为秒
    /// （Apple Silicon 上 numer/denom = 125/3，即 24MHz）
    private static let timebase: mach_timebase_info_data_t = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return info
    }()

    public static func cpuSeconds(fromTicks ticks: UInt64) -> Double {
        let numer = Double(timebase.numer)
        let denom = Double(timebase.denom == 0 ? 1 : timebase.denom)
        return Double(ticks) * numer / denom / 1_000_000_000
    }

    public static func sample(pid: Int32) -> ProcessUsage? {
        guard pid > 0 else { return nil }
        var info = rusage_info_current()
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { rebound in
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, rebound)
            }
        }
        guard status == 0 else { return nil }
        let cpuSeconds = cpuSeconds(fromTicks: info.ri_user_time &+ info.ri_system_time)
        return ProcessUsage(cpuSeconds: cpuSeconds, memoryBytes: info.ri_phys_footprint)
    }
}

// MARK: - GPU 采样

/// macOS 不提供按进程的 GPU 统计，这里读取系统整体 GPU 利用率。
/// 取不到时返回 nil（界面显示「—」），失败后 30 秒内不再重试，避免频繁启动子进程。
public enum SystemGPUSampler {
    private static let lock = NSLock()
    private static var cachedValue: Double?
    private static var lastAttempt: Date?
    private static var lastFailure: Date?

    public static func percent(now: Date = Date(), cacheSeconds: TimeInterval = 5) -> Double? {
        lock.lock()
        let attempt = lastAttempt
        let cached = cachedValue
        let failure = lastFailure
        lock.unlock()

        if let attempt, now.timeIntervalSince(attempt) < max(0.5, cacheSeconds) { return cached }
        if let failure, now.timeIntervalSince(failure) < 30 { return nil }

        let value = readPercent()
        lock.lock()
        lastAttempt = now
        cachedValue = value
        lastFailure = value == nil ? now : nil
        lock.unlock()
        return value
    }

    private static func readPercent() -> Double? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/ioreg")
        process.arguments = ["-r", "-d", "1", "-c", "IOAccelerator", "-a"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }

        // ioreg 偶发卡住，超时后直接终止，避免阻塞指标采样
        let deadline = Date().addingTimeInterval(2.5)
        while process.isRunning && Date() < deadline {
            usleep(50_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard !data.isEmpty,
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
            return nil
        }

        let entries: [Any]
        if let array = plist as? [Any] {
            entries = array
        } else {
            entries = [plist]
        }

        var best: Double?
        for case let entry as [String: Any] in entries {
            guard let statistics = entry["PerformanceStatistics"] as? [String: Any] else { continue }
            for key in ["Device Utilization %", "GPU Activity(%)", "GPU Activity %"] {
                let value: Double?
                if let number = statistics[key] as? NSNumber {
                    value = number.doubleValue
                } else if let raw = statistics[key] as? String {
                    value = Double(raw)
                } else {
                    value = nil
                }
                if let value {
                    best = max(best ?? 0, min(100, max(0, value)))
                }
            }
        }
        return best
    }
}

// MARK: - 系统整体指标（菜单栏显示）

/// 系统整体 CPU / 内存 / 磁盘采样，供菜单栏状态项使用。
/// 采样均为轻量系统调用；GPU 复用 SystemGPUSampler（会启动子进程，需在后台线程调用）。
public final class SystemMetricsSampler {
    private let lock = NSLock()
    private var lastCPUTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?

    public init() {}

    /// 系统 CPU 使用率（%）。首次调用没有基线，返回 nil
    public func cpuPercent() -> Double? {
        guard let ticks = readCPUTicks() else { return nil }

        lock.lock()
        let previous = lastCPUTicks
        lastCPUTicks = ticks
        lock.unlock()

        guard let previous else { return nil }
        let user = ticks.user > previous.user ? ticks.user - previous.user : 0
        let system = ticks.system > previous.system ? ticks.system - previous.system : 0
        let idle = ticks.idle > previous.idle ? ticks.idle - previous.idle : 0
        let nice = ticks.nice > previous.nice ? ticks.nice - previous.nice : 0
        let total = user &+ system &+ idle &+ nice
        guard total > 0 else { return nil }
        let busy = total > idle ? total - idle : 0
        return min(100, max(0, Double(busy) / Double(total) * 100))
    }

    private func readCPUTicks() -> (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)? {
        var info: processor_info_array_t?
        var cpuCount: mach_msg_type_number_t = 0
        var infoCount: mach_msg_type_number_t = 0
        let status = host_processor_info(
            mach_host_self(),
            PROCESSOR_CPU_LOAD_INFO,
            &cpuCount,
            &info,
            &infoCount
        )
        guard status == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.size)
            )
        }

        let stride = Int(CPU_STATE_MAX)
        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0
        for index in 0..<Int(cpuCount) {
            let base = index * stride
            user &+= UInt64(info[base + Int(CPU_STATE_USER)])
            system &+= UInt64(info[base + Int(CPU_STATE_SYSTEM)])
            idle &+= UInt64(info[base + Int(CPU_STATE_IDLE)])
            nice &+= UInt64(info[base + Int(CPU_STATE_NICE)])
        }
        return (user, system, idle, nice)
    }

    /// 物理内存占用（active + wired + 压缩内存）与总量
    public func memoryUsage() -> (used: UInt64, total: UInt64)? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let status = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                host_statistics64(mach_host_self(), HOST_VM_INFO64, rebound, &count)
            }
        }
        guard status == KERN_SUCCESS else { return nil }

        let pageSize = UInt64(vm_kernel_page_size)
        let usedPages = UInt64(stats.active_count)
            &+ UInt64(stats.wire_count)
            &+ UInt64(stats.compressor_page_count)
        return (usedPages &* pageSize, ProcessInfo.processInfo.physicalMemory)
    }

    /// 根磁盘占用与总量
    public func diskUsage() -> (used: UInt64, total: UInt64)? {
        var stats = statfs()
        guard statfs("/", &stats) == 0 else { return nil }
        let blockSize = UInt64(stats.f_bsize)
        let total = stats.f_blocks &* blockSize
        let free = stats.f_bfree &* blockSize
        let used = total > free ? total - free : 0
        return (used, total)
    }
}

// MARK: - 指标监控

/// 周期性采样运行中服务的 CPU / GPU / 内存 / 运行时长
@MainActor
public final class MetricsMonitor: ObservableObject {
    @Published public private(set) var metrics: [String: ServiceMetrics] = [:]
    @Published public private(set) var gpuAvailable = true

    /// 返回当前需要采样的服务（由应用层根据运行状态提供）
    public var provider: (@MainActor () -> [MetricsTarget])?
    /// 每次采样完成后回调（主线程）
    public var onSample: (@MainActor ([String: ServiceMetrics]) -> Void)?

    public private(set) var interval: TimeInterval = 3

    private var timer: Timer?
    private var isSampling = false
    private var samplingStartedAt: Date?
    private var lastCPUTime: [String: Double] = [:]
    private var lastTimestamp: Date?

    public init() {}

    deinit {
        timer?.invalidate()
    }

    public func start(interval seconds: TimeInterval? = nil) {
        let value = max(1, seconds ?? interval)
        interval = value
        timer?.invalidate()
        let timer = Timer(timeInterval: value, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshNow()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refreshNow()
    }

    public func setInterval(_ seconds: TimeInterval) {
        start(interval: seconds)
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// 服务停止或删除后清理其指标与 CPU 基线
    public func reset(serviceID: String) {
        lastCPUTime.removeValue(forKey: serviceID)
        metrics.removeValue(forKey: serviceID)
    }

    public func refreshNow() {
        if isSampling {
            // 采样卡住超过 15 秒时强制恢复，避免指标停止刷新
            if let started = samplingStartedAt, Date().timeIntervalSince(started) > 15 {
                isSampling = false
            } else {
                return
            }
        }
        guard let provider else { return }
        let targets = provider()
        guard !targets.isEmpty else {
            lastCPUTime.removeAll()
            lastTimestamp = nil
            if !metrics.isEmpty { metrics = [:] }
            onSample?([:])
            return
        }

        isSampling = true
        samplingStartedAt = Date()
        let now = Date()
        let elapsed = max(0.2, lastTimestamp.map { now.timeIntervalSince($0) } ?? interval)
        lastTimestamp = now
        let previous = lastCPUTime

        DispatchQueue.global(qos: .utility).async {
            let gpu = SystemGPUSampler.percent(now: now)
            var cpuTotals: [String: Double] = [:]
            var result: [String: ServiceMetrics] = [:]

            for target in targets {
                var cpuSeconds: Double = 0
                var memoryBytes: UInt64 = 0
                for pid in target.pids {
                    guard let usage = ProcessMetricsSampler.sample(pid: pid) else { continue }
                    cpuSeconds += usage.cpuSeconds
                    memoryBytes &+= usage.memoryBytes
                }
                cpuTotals[target.id] = cpuSeconds
                let baseline = previous[target.id] ?? cpuSeconds
                let delta = max(0, cpuSeconds - baseline)
                let uptime = target.startedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
                result[target.id] = ServiceMetrics(
                    cpuPercent: (delta / elapsed) * 100,
                    gpuPercent: gpu,
                    memoryBytes: memoryBytes,
                    uptime: uptime,
                    sampledAt: now
                )
            }

            let sampled = result
            let totals = cpuTotals
            let gpuOK = gpu != nil
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isSampling = false
                self.samplingStartedAt = nil
                self.lastCPUTime = totals
                self.gpuAvailable = gpuOK
                self.metrics = sampled
                self.onSample?(sampled)
            }
        }
    }
}

// MARK: - 子进程查询

public enum ProcessTree {
    /// 返回指定进程的全部后代 PID（使用 libproc，比 pgrep 更快）
    public static func descendants(of pid: Int32) -> [Int32] {
        guard pid > 0 else { return [] }
        var result: [Int32] = []
        var queue: [Int32] = [pid]
        var visited: Set<Int32> = [pid]

        while let current = queue.popLast() {
            for child in childPIDs(of: current) where visited.insert(child).inserted {
                result.append(child)
                queue.append(child)
            }
        }
        return result
    }

    private static func childPIDs(of pid: Int32) -> [Int32] {
        var capacity = 32
        while capacity <= 4096 {
            var buffer = [Int32](repeating: 0, count: capacity)
            let status = buffer.withUnsafeMutableBufferPointer { pointer -> Int32 in
                proc_listchildpids(pid, pointer.baseAddress, Int32(capacity * MemoryLayout<Int32>.size))
            }
            guard status > 0 else { return [] }
            let values = buffer.prefix { $0 > 0 }
            if values.count < capacity {
                return Array(values)
            }
            capacity *= 2
        }
        return []
    }
}
