import AppKit

/// Turns what the user typed into a URL to load.
enum AddressNormalizer {
    static let knownSchemes: Set<String> = [
        "http", "https", "file", "about", "data", "chrome", "view-source",
        "mailto", "ftp", "blob", "javascript", "devtools", "chrome-extension",
    ]

    static func url(from input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let hasSpace = text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil

        // 1. Known scheme: use as-is, percent-encoding spaces.
        // With spaces, only "scheme://..." counts, so "https: is it safe" is a search.
        if let colon = text.firstIndex(of: ":"),
           knownSchemes.contains(text[..<colon].lowercased()),
           !hasSpace || text[colon...].hasPrefix("://") {
            let encoded = text.replacingOccurrences(of: " ", with: "%20")
            if let url = URL(string: encoded) { return url }
        }

        // 2. Host-like (no spaces): dotted name, localhost, IP, or host:port.
        if !hasSpace, let scheme = hostScheme(text), let url = URL(string: scheme + "://" + text) {
            return url
        }

        // 3. Search.
        var comps = URLComponents(string: "https://www.google.com/search")!
        comps.queryItems = [URLQueryItem(name: "q", value: text)]
        return comps.url
    }

    /// "http" for local/loopback/IP hosts, "https" for other hosts, nil if not host-like.
    private static func hostScheme(_ text: String) -> String? {
        let authority = String(text.prefix(while: { !"/?#".contains($0) }))
        var host = authority
        var hasPort = false
        if authority.hasPrefix("[") {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = String(authority[...close])
            let rest = authority[authority.index(after: close)...]
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), rest.dropFirst().allSatisfy(\.isNumber) else { return nil }
            }
            return "http"   // IPv6 literal
        }
        if let colon = authority.lastIndex(of: ":") {
            let port = authority[authority.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
            host = String(authority[..<colon])
            hasPort = true
        }
        guard !host.isEmpty else { return nil }
        let lower = host.lowercased()
        let isIPv4 = lower.split(separator: ".", omittingEmptySubsequences: false).count == 4
            && lower.split(separator: ".").allSatisfy { Int($0).map { $0 <= 255 } ?? false }
        let isLocal = lower == "localhost" || lower.hasSuffix(".localhost")
        if isIPv4 || isLocal { return "http" }
        if lower.contains(".") || hasPort { return "https" }
        return nil
    }

#if DEBUG
    /// Quick self-check; call from a debugger/REPL if needed.
    static func selfCheck() {
        let cases: [(String, String)] = [
            ("localhost:3000", "http://localhost:3000"),
            ("127.0.0.1:8080", "http://127.0.0.1:8080"),
            ("[::1]:8080", "http://[::1]:8080"),
            ("example.com/a?b=1", "https://example.com/a?b=1"),
            ("https://a.com/a b", "https://a.com/a%20b"),
            ("about:blank", "about:blank"),
        ]
        for (i, want) in cases { assert(url(from: i)?.absoluteString == want, i) }
        for i in ["site:example.com", "define:word", "hello world", "cats"] {
            assert(url(from: i)?.host == "www.google.com", i)
        }
    }
#endif
}

/// Address field: Enter navigates, Escape reverts to the current URL.
final class AddressField: NSTextField {
    /// Returns false if the input could not be turned into a URL.
    var onSubmit: ((String) -> Bool)?
    /// Text to show when editing ends without submitting.
    var currentText: String = ""
    private(set) var isEditing = false
    private var submitted = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        delegate = self
        placeholderString = "Search or enter address"
        bezelStyle = .roundedBezel
        lineBreakMode = .byTruncatingTail
        usesSingleLineMode = true
        cell?.isScrollable = true
        setAccessibilityLabel("Address and search")
        toolTip = "Address and search"
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func focusAndSelectAll() {
        window?.makeFirstResponder(self)
        currentEditor()?.selectAll(nil)
    }

    func setCurrent(_ text: String) {
        currentText = text
        // Focused (field editor present) counts as editing, even before the first keystroke.
        if !isEditing && currentEditor() == nil { stringValue = text }
    }

    /// Replace the displayed text unconditionally (tab switch).
    func forceText(_ text: String) {
        currentText = text
        stringValue = text
        if let editor = currentEditor() { editor.string = text }
    }

    func revert() {
        stringValue = currentText
        currentEditor()?.selectAll(nil)
    }
}

extension AddressField: NSTextFieldDelegate {
    func controlTextDidBeginEditing(_ obj: Notification) {
        isEditing = true
        submitted = false
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        isEditing = false
        if !submitted { stringValue = currentText }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            submitted = true
            if onSubmit?(stringValue) != true { submitted = false }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            revert()
            return true
        default:
            return false
        }
    }
}
