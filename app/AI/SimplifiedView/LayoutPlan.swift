import Foundation

// The model's layout plan and its strict parser. Rules: docs/architecture.md.

enum SectionRole: String, CaseIterable {
    case mainTask = "main_task", info, steps, links, navigation, contact, sponsored
    case formMarker = "form_marker"
}

struct PlanSection: Equatable {
    var role: SectionRole
    var label: String?
    var ids: [String]
}

struct LayoutPlan: Equatable {
    var titleID: String?
    var sections: [PlanSection]
    var more: [String]
}

enum PlanRule: String, Equatable {
    case notJSON, shape, contractVersion, unknownRole, badLabel, tooManySections, emptySection
    case unknownID, duplicateID, missingID, titleNotHeading
    case adNotSponsored, sponsoredNotAd, sponsoredLabel, formMarkerLabel, duplicateRole
    case formMarkerMisplaced, formMarkerNotMarker
}

struct Violation: Equatable {
    var rule: PlanRule
    var detail: String
}

enum PlanLimits {
    static let maxAnswerCharacters = 100_000
    static let maxSections = 12
    static let maxLabel = 60
}

enum ParseResult: Equatable {
    case success(LayoutPlan)
    case failure([Violation])
}

enum LayoutPlanParser {
    private static let topKeys: Set<String> = ["contract", "title_id", "sections", "more"]
    private static let sectionKeys: Set<String> = ["role", "label", "ids"]

    /// Only for ids found in the model's answer: an id is printed only if it has the form e<digits>,
    /// so messages never contain model-written letters.
    static func safeID(_ s: String) -> String { PageOutline.isWellFormedID(s) ? s : "?" }

    private static func isBool(_ n: NSNumber) -> Bool { CFGetTypeID(n) == CFBooleanGetTypeID() }
    private static func isInteger(_ n: NSNumber) -> Bool { !isBool(n) && !CFNumberIsFloatType(n) }

    static func labelProblem(_ s: String) -> String? {
        if s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "empty label (use null)" }
        if s.count > PlanLimits.maxLabel { return "label longer than \(PlanLimits.maxLabel) characters" }
        for u in s.unicodeScalars where CharacterSet.controlCharacters.contains(u) || CharacterSet.newlines.contains(u) {
            return "label has a control character or line break"
        }
        if s.contains("<") || s.contains(">") || s.contains("`") { return "label has <, > or a backtick" }
        let lower = s.lowercased()
        if lower.contains("://") || lower.contains("www.") { return "label has a URL" }
        if s.contains("@") { return "label has an @" }
        // 5 or more digits in a row, ignoring spaces, dashes, dots and parentheses (phone numbers, codes).
        var run = 0
        for ch in s {
            if ch.isASCII && ch.isNumber { run += 1; if run >= 5 { return "label has a long number" } }
            else if !" -.()".contains(ch) { run = 0 }
        }
        // A letter, a dot, a letter: looks like a domain (evil.com, x.tld).
        let chars = Array(s)
        if chars.count >= 3 {
            for i in 1..<(chars.count - 1) where chars[i] == "." && chars[i - 1].isLetter && chars[i + 1].isLetter {
                return "label looks like a web address"
            }
        }
        return nil
    }

    static func parse(_ text: String) -> ParseResult {
        func fail(_ r: PlanRule, _ d: String) -> ParseResult { .failure([Violation(rule: r, detail: d)]) }
        if text.count > PlanLimits.maxAnswerCharacters { return fail(.notJSON, "answer is too long") }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("{"), let any = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)),
              let obj = any as? [String: Any] else { return fail(.notJSON, "answer is not a single JSON object") }

        var v: [Violation] = []
        let extra = Set(obj.keys).subtracting(topKeys).count
        let missing = topKeys.subtracting(obj.keys).sorted()
        if extra > 0 { v.append(Violation(rule: .shape, detail: "\(extra) unexpected key(s)")) }
        if !missing.isEmpty { v.append(Violation(rule: .shape, detail: "missing keys: \(missing.joined(separator: ", "))")) }

        if let c = obj["contract"] {
            if let n = c as? NSNumber, isInteger(n), n.intValue == SimplifiedContract.version {}
            else if let n = c as? NSNumber, !isBool(n) { v.append(Violation(rule: .contractVersion, detail: "contract must be the integer \(SimplifiedContract.version)")) }
            else { v.append(Violation(rule: .shape, detail: "contract must be a number")) }
        }

        var titleID: String?
        if let t = obj["title_id"] {
            if t is NSNull {} else if let s = t as? String { titleID = s } else { v.append(Violation(rule: .shape, detail: "title_id must be a string or null")) }
        }

        var more: [String] = []
        if let m = obj["more"] {
            if let a = m as? [Any], a.allSatisfy({ $0 is String }) { more = a as! [String] }
            else { v.append(Violation(rule: .shape, detail: "more must be a list of strings")) }
        }

        var sections: [PlanSection] = []
        if let s = obj["sections"] {
            if let arr = s as? [Any] {
                if arr.count > PlanLimits.maxSections { v.append(Violation(rule: .tooManySections, detail: "more than \(PlanLimits.maxSections) sections")) }
                for (i, item) in arr.enumerated() {
                    guard let d = item as? [String: Any] else { v.append(Violation(rule: .shape, detail: "section \(i + 1) is not an object")); continue }
                    let ex = Set(d.keys).subtracting(sectionKeys).count
                    let mi = sectionKeys.subtracting(d.keys).sorted()
                    if ex > 0 { v.append(Violation(rule: .shape, detail: "section \(i + 1) has \(ex) unexpected key(s)")) }
                    if !mi.isEmpty { v.append(Violation(rule: .shape, detail: "section \(i + 1) is missing: \(mi.joined(separator: ", "))")) }
                    guard let rs = d["role"] as? String, let ids = d["ids"] as? [Any], ids.allSatisfy({ $0 is String }) else {
                        if d["role"] != nil || d["ids"] != nil { v.append(Violation(rule: .shape, detail: "section \(i + 1) has a wrong type")) }
                        continue
                    }
                    guard let role = SectionRole(rawValue: rs) else {
                        v.append(Violation(rule: .unknownRole, detail: "section \(i + 1) has a role that is not allowed")); continue
                    }
                    var label: String?
                    if let l = d["label"] {
                        if l is NSNull {} else if let ls = l as? String {
                            if let p = labelProblem(ls) { v.append(Violation(rule: .badLabel, detail: "section \(i + 1): \(p)")) }
                            label = ls
                        } else { v.append(Violation(rule: .shape, detail: "section \(i + 1): label must be a string or null")) }
                    }
                    if ids.isEmpty { v.append(Violation(rule: .emptySection, detail: "section \(i + 1) has no ids")) }
                    sections.append(PlanSection(role: role, label: label, ids: ids as! [String]))
                }
            } else { v.append(Violation(rule: .shape, detail: "sections must be a list")) }
        }
        return v.isEmpty ? .success(LayoutPlan(titleID: titleID, sections: sections, more: more)) : .failure(v)
    }
}
