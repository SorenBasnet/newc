import Foundation

// The input of the AI Simplified View instruction layer. Contract: docs/architecture.md,
// "AI Simplified View: instruction layer". Phase A1 (page reading) will produce this type.

enum OutlineKind: String, Codable, CaseIterable {
    case heading, paragraph, list, link, image, table, navigation
    case formMarker = "form_marker"
    case ad
    case other
}

struct OutlineElement: Codable, Equatable {
    var id: String
    var kind: OutlineKind
    /// Headings only, 1...6.
    var level: Int?
    /// Short visible preview. For a `link` this is the link text only (the URL never goes to the model).
    var text: String

    init(id: String, kind: OutlineKind, level: Int? = nil, text: String) {
        self.id = id; self.kind = kind; self.level = level; self.text = text
    }
}

enum OutlineLimits {
    static let maxElements = 400
    static let maxPreview = 240
}

struct PageOutline: Codable, Equatable {
    var pageTitle: String?
    var elements: [OutlineElement]
    /// Not sent to the model. Non-nil when the safety gate found a login/password/payment field:
    /// no request is made and the original page is shown.
    var originalOnlyReason: String? = nil

    enum CodingKeys: String, CodingKey { case pageTitle = "page_title", elements }

    init(pageTitle: String? = nil, elements: [OutlineElement], originalOnlyReason: String? = nil) {
        self.pageTitle = pageTitle; self.elements = elements; self.originalOnlyReason = originalOnlyReason
    }

    static func isWellFormedID(_ s: String) -> Bool {
        guard s.hasPrefix("e"), s.count > 1, s.count <= 9 else { return false }
        return s.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Why this outline cannot be sent (nil when fine).
    func problem() -> String? {
        if elements.isEmpty { return "The outline is empty." }
        if elements.count > OutlineLimits.maxElements { return "The outline has more than \(OutlineLimits.maxElements) elements." }
        var seen = Set<String>()
        for e in elements {
            if !Self.isWellFormedID(e.id) { return "An element id is not of the form e<digits>." }
            if !seen.insert(e.id).inserted { return "Two elements share an id." }
            if let l = e.level, e.kind != .heading || !(1...6).contains(l) { return "An element has an invalid level." }
        }
        return nil
    }

    func element(_ id: String) -> OutlineElement? { elements.first { $0.id == id } }

    /// Removes page text that could imitate the request delimiters, and cuts previews.
    static func sanitizedText(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "<<<", with: "‹‹‹").replacingOccurrences(of: ">>>", with: "›››")
        t = t.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > OutlineLimits.maxPreview ? String(t.prefix(OutlineLimits.maxPreview)) + "…" : t
    }

    /// Deterministic JSON sent to the model (keys sorted; previews sanitized; no safety field).
    func modelJSON() -> String {
        var obj: [String: Any] = [
            "elements": elements.map { e -> [String: Any] in
                var d: [String: Any] = ["id": e.id, "kind": e.kind.rawValue, "text": Self.sanitizedText(e.text)]
                if let l = e.level { d["level"] = l }
                return d
            },
        ]
        if let t = pageTitle { obj["page_title"] = Self.sanitizedText(t) }
        let data = (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}
