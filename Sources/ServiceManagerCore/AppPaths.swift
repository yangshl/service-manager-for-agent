import Foundation

/// 本地数据目录与文件路径
public enum AppPaths {
    public static var supportDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("ServiceManager", isDirectory: true)
    }

    public static var logsDir: URL { supportDir.appendingPathComponent("Logs", isDirectory: true) }
    public static var stateFile: URL { supportDir.appendingPathComponent("state.json") }
    public static var tokenFile: URL { supportDir.appendingPathComponent("api_token.txt") }

    /// 供 AI Agent / MCP 客户端启动的 CLI 副本；路径不含空格，且不随应用移动或重建失效
    public static var cliFile: URL { supportDir.appendingPathComponent("bin/smctl") }

    public static func ensureDirectories() {
        let fm = FileManager.default
        try? fm.createDirectory(at: supportDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: logsDir, withIntermediateDirectories: true)
    }
}

/// API 访问令牌：首次启动生成并写入 0600 权限文件
public enum APIToken {
    public static func loadOrCreate(root: URL = AppPaths.supportDir) -> String {
        let file = root.appendingPathComponent("api_token.txt")
        if let content = try? String(contentsOf: file, encoding: .utf8) {
            let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return regenerate(root: root)
    }

    @discardableResult
    public static func regenerate(root: URL = AppPaths.supportDir) -> String {
        let file = root.appendingPathComponent("api_token.txt")
        let token = randomHex(24)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try? token.write(to: file, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return token
    }

    public static func current(root: URL = AppPaths.supportDir) -> String? {
        guard let content = try? String(contentsOf: root.appendingPathComponent("api_token.txt"), encoding: .utf8) else {
            return nil
        }
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func randomHex(_ bytes: Int) -> String {
        var data = Data(count: bytes)
        let status = data.withUnsafeMutableBytes { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return -1 }
            return SecRandomCopyBytes(kSecRandomDefault, bytes, base)
        }
        if status != 0 {
            return UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        }
        return data.map { String(format: "%02x", $0) }.joined()
    }
}
