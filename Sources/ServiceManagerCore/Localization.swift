import Foundation

// MARK: - 运行时本地化

/// 轻量本地化：以中文原文作为 key，从 .app 包内的 zh-Hans / en 资源读取译文。
/// 应用切换语言时写入 `L10n.language`，随后刷新界面即可生效。
public enum L10n {
    /// 当前界面语言（应用启动及切换时写入）
    public nonisolated(unsafe) static var language: AppLanguage = .system

    private static let lock = NSLock()
    private nonisolated(unsafe) static var bundles: [String: Bundle] = [:]

    /// 当前解析后的本地化代码（zh-Hans / en）
    public static var currentCode: String { language.resolvedCode }

    /// 当前界面 Locale，供 SwiftUI 环境使用
    public static var currentLocale: Locale { language.locale }

    private static func bundle(for code: String) -> Bundle? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = bundles[code] { return cached }
        guard let path = Bundle.main.path(forResource: code, ofType: "lproj"),
              let bundle = Bundle(path: path) else {
            return nil
        }
        bundles[code] = bundle
        return bundle
    }

    /// 按当前语言翻译；未找到资源或 key 时回退到原文
    public static func string(_ key: String) -> String {
        guard let bundle = bundle(for: currentCode) else { return key }
        return bundle.localizedString(forKey: key, value: key, table: nil)
    }
}

/// 翻译单个字符串（key 为中文原文）
public func L(_ key: String) -> String {
    L10n.string(key)
}

/// 翻译带格式参数的字符串，例如 L("已启动：%@", name)
public func L(_ key: String, _ args: CVarArg...) -> String {
    String(format: L10n.string(key), arguments: args)
}
