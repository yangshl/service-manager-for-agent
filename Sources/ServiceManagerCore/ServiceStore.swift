import Combine
import Foundation

/// 本地 JSON 存储：服务、分组、设置全部保存在
/// ~/Library/Application Support/ServiceManager/state.json
@MainActor
public final class ServiceStore: ObservableObject {
    @Published public private(set) var state: AppState
    @Published public private(set) var lastError: String?

    public let root: URL
    public let logsDirectory: URL
    public var stateFile: URL { root.appendingPathComponent("state.json") }

    /// 外部（AI Agent / 手工编辑文件）删除服务时回调
    public var onServicesRemoved: (([String]) -> Void)?

    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let watchEnabled: Bool
    private var lastWrittenData: Data?
    private var watcher: DispatchSourceFileSystemObject?
    private var watchFD: Int32 = -1
    private var pendingReload: DispatchWorkItem?

    public init(root: URL = AppPaths.supportDir, watch: Bool = true) {
        self.root = root
        self.logsDirectory = root.appendingPathComponent("Logs", isDirectory: true)
        self.watchEnabled = watch

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder

        self.state = AppState()

        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        loadFromDisk(createIfMissing: true)
        if watch { startWatching() }
    }

    // MARK: - 读取

    public var groups: [ServiceGroup] {
        state.groups.sorted { $0.createdAt < $1.createdAt }
    }

    /// 分组展示顺序：置顶分组排在最前
    public var orderedGroups: [ServiceGroup] {
        let sorted = groups
        guard let pinned = state.pinnedGroupID,
              sorted.contains(where: { $0.id == pinned }) else {
            return sorted
        }
        return sorted.filter { $0.id == pinned } + sorted.filter { $0.id != pinned }
    }

    public var pinnedGroupID: String? { state.pinnedGroupID }

    public var services: [ServiceConfig] {
        state.services.sorted { $0.createdAt < $1.createdAt }
    }

    /// 全部服务：置顶分组内的服务排在前面
    public var servicesPinnedFirst: [ServiceConfig] {
        let sorted = services
        guard let pinned = state.pinnedGroupID,
              groups.contains(where: { $0.id == pinned }) else {
            return sorted
        }
        return sorted.filter { $0.groupID == pinned } + sorted.filter { $0.groupID != pinned }
    }

    public func pinGroup(id: String) {
        guard group(id: id) != nil, state.pinnedGroupID != id else { return }
        state.pinnedGroupID = id
        save()
    }

    public func unpinGroup() {
        guard state.pinnedGroupID != nil else { return }
        state.pinnedGroupID = nil
        save()
    }

    public var settings: AppSettings { state.settings }

    public func service(id: String) -> ServiceConfig? {
        state.services.first { $0.id == id }
    }

    public func group(id: String) -> ServiceGroup? {
        state.groups.first { $0.id == id }
    }

    public func groupName(id: String?) -> String? {
        guard let id else { return nil }
        return group(id: id)?.name
    }

    public func services(inGroup groupID: String?) -> [ServiceConfig] {
        services.filter { $0.groupID == groupID }
    }

    // MARK: - 服务增删改

    @discardableResult
    public func addService(_ config: ServiceConfig) throws -> ServiceConfig {
        var cfg = config
        cfg.id = cfg.id.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.name = cfg.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.workingDirectory = cfg.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(cfg, excludingID: nil)

        if let groupID = cfg.groupID, group(id: groupID) == nil {
            cfg.groupID = nil
        }
        cfg.updatedAt = Date()
        if cfg.createdAt > Date() { cfg.createdAt = Date() }
        state.services.append(cfg)
        save()
        return cfg
    }

    public func updateService(_ config: ServiceConfig) throws {
        guard let index = state.services.firstIndex(where: { $0.id == config.id }) else {
            throw ServiceValidationError.duplicateID(config.id)
        }
        var cfg = config
        cfg.name = cfg.name.trimmingCharacters(in: .whitespacesAndNewlines)
        cfg.workingDirectory = cfg.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        try validate(cfg, excludingID: cfg.id)
        if let groupID = cfg.groupID, group(id: groupID) == nil {
            cfg.groupID = nil
        }
        cfg.createdAt = state.services[index].createdAt
        cfg.updatedAt = Date()
        state.services[index] = cfg
        save()
    }

    public func removeService(id: String) {
        state.services.removeAll { $0.id == id }
        save()
    }

    public func moveService(id: String, toGroup groupID: String?) {
        guard let index = state.services.firstIndex(where: { $0.id == id }) else { return }
        let target = groupID.flatMap { group(id: $0)?.id }
        guard state.services[index].groupID != target else { return }
        state.services[index].groupID = target
        state.services[index].updatedAt = Date()
        save()
    }

    public func validate(_ cfg: ServiceConfig, excludingID: String?) throws {
        guard Slug.isValidServiceID(cfg.id) else {
            throw ServiceValidationError.invalidID(cfg.id)
        }
        if state.services.contains(where: { $0.id.caseInsensitiveCompare(cfg.id) == .orderedSame && $0.id != excludingID }) {
            throw ServiceValidationError.duplicateID(cfg.id)
        }
        guard !cfg.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServiceValidationError.emptyName
        }
        guard !cfg.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ServiceValidationError.emptyCommand
        }
        let dir = cfg.workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        guard dir.hasPrefix("/") else {
            throw ServiceValidationError.workingDirectoryNotAbsolute(dir)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ServiceValidationError.directoryNotFound(dir)
        }
        let webURL = cfg.webURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if !webURL.isEmpty, cfg.openableURL == nil {
            throw ServiceValidationError.invalidWebURL(webURL)
        }
    }

    // MARK: - 分组增删改

    @discardableResult
    public func addGroup(name: String) throws -> ServiceGroup {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ServiceValidationError.emptyGroupName }
        guard !state.groups.contains(where: { $0.name.caseInsensitiveCompare(trimmed) == .orderedSame }) else {
            throw ServiceValidationError.duplicateGroupName(trimmed)
        }
        var base = Slug.make(trimmed)
        var identifier = base
        var suffix = 2
        while state.groups.contains(where: { $0.id == identifier }) {
            identifier = "\(base)-\(suffix)"
            suffix += 1
        }
        base = identifier
        let group = ServiceGroup(id: base, name: trimmed)
        state.groups.append(group)
        save()
        return group
    }

    public func renameGroup(id: String, to newName: String) throws {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ServiceValidationError.emptyGroupName }
        guard !state.groups.contains(where: {
            $0.id != id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }) else {
            throw ServiceValidationError.duplicateGroupName(trimmed)
        }
        guard let index = state.groups.firstIndex(where: { $0.id == id }) else { return }
        state.groups[index].name = trimmed
        save()
    }

    /// 删除分组：组内服务自动移入「未分组」
    public func deleteGroup(id: String) {
        state.groups.removeAll { $0.id == id }
        if state.pinnedGroupID == id {
            state.pinnedGroupID = nil
        }
        for index in state.services.indices where state.services[index].groupID == id {
            state.services[index].groupID = nil
            state.services[index].updatedAt = Date()
        }
        save()
    }

    // MARK: - 设置

    public func updateSettings(_ settings: AppSettings) {
        state.settings = settings
        save()
    }

    // MARK: - 持久化

    public func save() {
        do {
            let data = try encoder.encode(state)
            try data.write(to: stateFile, options: .atomic)
            lastWrittenData = data
            lastError = nil
        } catch {
            lastError = L("保存配置失败：%@", error.localizedDescription)
        }
    }

    private func loadFromDisk(createIfMissing: Bool) {
        guard FileManager.default.fileExists(atPath: stateFile.path) else {
            if createIfMissing { save() }
            return
        }
        do {
            let data = try Data(contentsOf: stateFile)
            let decoded = try decoder.decode(AppState.self, from: data)
            state = decoded
            lastWrittenData = data
            lastError = nil
        } catch {
            lastError = L("读取配置失败：%@", error.localizedDescription)
        }
    }

    // MARK: - 外部变更监听（支持 AI Agent 直接写入 JSON）

    private func startWatching() {
        watchFD = open(root.path, O_EVTONLY)
        guard watchFD >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: watchFD,
            eventMask: [.write, .delete, .rename, .revoke],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.scheduleReload()
        }
        source.setCancelHandler { [weak self] in
            guard let self, self.watchFD >= 0 else { return }
            close(self.watchFD)
            self.watchFD = -1
        }
        source.resume()
        watcher = source
    }

    private func scheduleReload() {
        pendingReload?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.reloadIfChangedExternally()
        }
        pendingReload = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    private func reloadIfChangedExternally() {
        guard let data = try? Data(contentsOf: stateFile) else { return }
        if let lastWrittenData, data == lastWrittenData { return }
        do {
            let decoded = try decoder.decode(AppState.self, from: data)
            let oldIDs = Set(state.services.map(\.id))
            let newIDs = Set(decoded.services.map(\.id))
            state = decoded
            lastWrittenData = data
            lastError = nil
            let removed = oldIDs.subtracting(newIDs)
            if !removed.isEmpty { onServicesRemoved?(Array(removed)) }
        } catch {
            lastError = L("外部配置文件格式错误：%@", error.localizedDescription)
        }
    }

    deinit {
        watcher?.cancel()
    }
}
