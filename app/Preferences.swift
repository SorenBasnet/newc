import Foundation

extension Notification.Name {
    static let preferencesDidChange = Notification.Name("PreferencesDidChange")
}

enum SearchEngine: String, CaseIterable {
    case google, duckDuckGo, bing, ecosia

    var displayName: String {
        switch self {
        case .google: return "Google"
        case .duckDuckGo: return "DuckDuckGo"
        case .bing: return "Bing"
        case .ecosia: return "Ecosia"
        }
    }

    private var base: String {
        switch self {
        case .google: return "https://www.google.com/search?q="
        case .duckDuckGo: return "https://duckduckgo.com/?q="
        case .bing: return "https://www.bing.com/search?q="
        case .ecosia: return "https://www.ecosia.org/search?q="
        }
    }

    /// Query characters left unescaped; everything else (including & + = # ?) is percent-encoded.
    private static let queryAllowed = CharacterSet(charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    func searchURL(for query: String) -> URL {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.queryAllowed) ?? ""
        return URL(string: base + encoded) ?? URL(string: base)!
    }
}

/// User settings backed by UserDefaults. Posts `.preferencesDidChange` on every change.
final class Preferences {
    static let shared = Preferences()
    static let defaultHomepage = URL(string: "https://www.google.com")!

    private let defaults = UserDefaults.standard
    private enum Key {
        static let homepage = "newc.homepage"
        static let searchEngine = "newc.searchEngine"
        static let downloadDirectory = "newc.downloadDirectory"
        static let askWhereToSave = "newc.askWhereToSave"
        static let appearance = "newc.appearance"
        static let alwaysShowToolbar = "newc.alwaysShowToolbar"
    }

    private init() {}

    private func changed() {
        NotificationCenter.default.post(name: .preferencesDidChange, object: nil)
    }

    var homepage: URL {
        get {
            if let s = defaults.string(forKey: Key.homepage), let u = URL(string: s),
               u.scheme != nil { return u }
            return Self.defaultHomepage
        }
        set { defaults.set(newValue.absoluteString, forKey: Key.homepage); changed() }
    }

    var searchEngine: SearchEngine {
        get { defaults.string(forKey: Key.searchEngine).flatMap(SearchEngine.init(rawValue:)) ?? .google }
        set { defaults.set(newValue.rawValue, forKey: Key.searchEngine); changed() }
    }

    var downloadDirectory: URL {
        get {
            if let p = defaults.string(forKey: Key.downloadDirectory) {
                var isDir: ObjCBool = false
                if FileManager.default.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue {
                    return URL(fileURLWithPath: p, isDirectory: true)
                }
            }
            return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory() + "/Downloads", isDirectory: true)
        }
        set { defaults.set(newValue.path, forKey: Key.downloadDirectory); changed() }
    }

    var askWhereToSave: Bool {
        get { defaults.bool(forKey: Key.askWhereToSave) }
        set { defaults.set(newValue, forKey: Key.askWhereToSave); changed() }
    }

    var appearance: AppearanceMode {
        get { defaults.string(forKey: Key.appearance).flatMap(AppearanceMode.init(rawValue:)) ?? .system }
        set { defaults.set(newValue.rawValue, forKey: Key.appearance); changed() }
    }

    /// Keeps the tab strip and toolbar visible instead of revealing them on hover (Focus look).
    var alwaysShowToolbar: Bool {
        get { defaults.bool(forKey: Key.alwaysShowToolbar) }
        set { defaults.set(newValue, forKey: Key.alwaysShowToolbar); changed() }
    }
}
