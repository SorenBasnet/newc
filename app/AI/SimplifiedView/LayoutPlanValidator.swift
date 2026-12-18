import Foundation

/// Pure, deterministic check of a model answer against the page outline that was sent.
/// Rule list: docs/architecture.md, "AI Simplified View: instruction layer".
enum LayoutPlanValidator {
    enum Result: Equatable {
        case valid(LayoutPlan)
        case invalid([Violation])
    }

    static func validate(answer: String, outline: PageOutline) -> Result {
        switch LayoutPlanParser.parse(answer) {
        case .failure(let v): return .invalid(v)
        case .success(let plan):
            let v = check(plan, against: outline)
            return v.isEmpty ? .valid(plan) : .invalid(v)
        }
    }

    /// Semantic rules (7...15). Violations are in a stable order.
    static func check(_ plan: LayoutPlan, against outline: PageOutline) -> [Violation] {
        var v: [Violation] = []
        let byID = Dictionary(outline.elements.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let s = LayoutPlanParser.safeID

        // Placement: title, then sections in order, then more.
        var placed: [(id: String, where_: Int)] = []   // where_: -2 title, -1 more, >= 0 section index
        if let t = plan.titleID { placed.append((t, -2)) }
        for (i, sec) in plan.sections.enumerated() { for id in sec.ids { placed.append((id, i)) } }
        for id in plan.more { placed.append((id, -1)) }

        var seen = Set<String>()
        var reportedDup = Set<String>(), reportedUnknown = Set<String>()
        for p in placed {
            guard let el = byID[p.id] else {
                if reportedUnknown.insert(p.id).inserted { v.append(Violation(rule: .unknownID, detail: "id \(s(p.id)) is not in the outline")) }
                continue
            }
            if !seen.insert(p.id).inserted {
                if reportedDup.insert(p.id).inserted { v.append(Violation(rule: .duplicateID, detail: "id \(s(p.id)) is placed more than once")) }
                continue
            }
            switch p.where_ {
            case -2:
                if el.kind != .heading { v.append(Violation(rule: .titleNotHeading, detail: "title_id \(s(p.id)) is not a heading")) }
            case -1:
                if el.kind == .ad { v.append(Violation(rule: .adNotSponsored, detail: "ad \(s(p.id)) is in more; ads must be in a sponsored section")) }
                if el.kind == .formMarker { v.append(Violation(rule: .formMarkerMisplaced, detail: "form marker \(s(p.id)) is in more; it must be in a form_marker section")) }
            default:
                let role = plan.sections[p.where_].role
                if el.kind == .ad && role != .sponsored { v.append(Violation(rule: .adNotSponsored, detail: "ad \(s(p.id)) is not in a sponsored section")) }
                if el.kind == .formMarker && role != .formMarker { v.append(Violation(rule: .formMarkerMisplaced, detail: "form marker \(s(p.id)) is not in a form_marker section")) }
                if role == .sponsored && el.kind != .ad { v.append(Violation(rule: .sponsoredNotAd, detail: "\(s(p.id)) is not an ad but is in a sponsored section")) }
                if role == .formMarker && el.kind != .formMarker { v.append(Violation(rule: .formMarkerNotMarker, detail: "\(s(p.id)) is not a form marker but is in a form_marker section")) }
            }
        }
        let missing = outline.elements.map(\.id).filter { !seen.contains($0) }
        if !missing.isEmpty {
            let shown = missing.prefix(10).map(s).joined(separator: ", ")
            v.append(Violation(rule: .missingID, detail: "ids not placed anywhere: \(shown)\(missing.count > 10 ? " and \(missing.count - 10) more" : "")"))
        }

        let sponsored = plan.sections.filter { $0.role == .sponsored }
        if sponsored.count > 1 { v.append(Violation(rule: .duplicateRole, detail: "more than one sponsored section")) }
        if sponsored.contains(where: { $0.label != nil }) { v.append(Violation(rule: .sponsoredLabel, detail: "a sponsored section must have a null label")) }
        if plan.sections.contains(where: { $0.role == .formMarker && $0.label != nil }) { v.append(Violation(rule: .formMarkerLabel, detail: "a form_marker section must have a null label")) }
        return v
    }
}
