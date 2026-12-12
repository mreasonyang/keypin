import Foundation

enum L10n {
    /// 从 `~/.local/bin` 的符号链接启动时，Bundle.main 不是 .app，字符串会退回键名。
    static let appBundle: Bundle = {
        if Bundle.main.bundleURL.pathExtension == "app" {
            return Bundle.main
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        let app = executable
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        if app.pathExtension == "app", let bundle = Bundle(url: app) {
            return bundle
        }
        return Bundle.main
    }()

    private static let resources = LanguageResources(bundle: appBundle)

    static var languageCode: String? {
        get { resources.language }
        set { resources.language = normalized(newValue) }
    }

    static func systemLanguageDidChange() { resources.resetSystemLanguage() }

    static func normalized(_ code: String?) -> String? {
        switch code {
        case "en", "zh-Hans", "zh-Hant", "ja", "ko":
            return code
        default:
            return nil
        }
    }

    static func text(_ key: String) -> String {
        resources.text(key)
    }

    static func format(_ key: String, _ args: CVarArg...) -> String {
        String(format: text(key), locale: Locale.current, arguments: args)
    }
}

/// The panel and the login worker can both need a localized label. Keep
/// one bundle for the current language, never a copy of the global defaults.
final class LanguageResources {
    private let lock = NSLock()
    private let bundle: Bundle
    private let preferences: () -> [String]
    private var code: String?
    private var resolved: Bundle?
    private var labels: [String: String] = [:]

    init(bundle: Bundle, preferences: @escaping () -> [String] = {
        // A legacy per-app AppleLanguages override must not change "System".
        let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)
        return global?["AppleLanguages"] as? [String] ?? Locale.preferredLanguages
    }) {
        self.bundle = bundle
        self.preferences = preferences
    }

    var language: String? {
        get { lock.withLock { code } }
        set {
            lock.withLock {
                guard code != newValue else { return }
                code = newValue
                resolved = nil
                labels.removeAll()
            }
        }
    }

    func resetSystemLanguage() {
        lock.withLock {
            guard code == nil else { return }
            resolved = nil
            labels.removeAll()
        }
    }

    func text(_ key: String) -> String {
        lock.withLock {
            if let label = labels[key] { return label }
            if resolved == nil {
                let language = code ?? Bundle.preferredLocalizations(
                    from: ["en", "zh-Hans", "zh-Hant", "ja", "ko"], forPreferences: preferences()
                ).first ?? "en"
                resolved = bundle.url(forResource: language, withExtension: "lproj").flatMap(Bundle.init(url:)) ?? bundle
            }
            let result = (resolved ?? bundle).localizedString(forKey: key, value: nil, table: "Localizable")
            // Only static strings from the shipped table enter this cache.
            // Formatted labels, input source identifiers and queries never do.
            if result != key { labels[key] = result }
            return result
        }
    }
}
