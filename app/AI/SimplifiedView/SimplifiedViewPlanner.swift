import Foundation

enum OriginalReason: Equatable {
    case originalOnlyPage(String)
    case invalidOutline(String)
    case modelError(String)
    case invalidPlan([Violation])
}

enum PlanOutcome: Equatable {
    /// A plan that passed the validator, and how many requests it took (1 or 2).
    case plan(LayoutPlan, attempts: Int)
    /// Show the original page.
    case original(OriginalReason)
}

/// "Retry once, then show the original." One fresh, stateless request per attempt.
struct SimplifiedViewPlanner {
    let client: AIClient
    let contract: SimplifiedContract
    var effort: String? = nil
    var reasoningEffort: String? = nil

    func plan(outline: PageOutline, level: SimplifyLevel) async -> PlanOutcome {
        if let why = outline.originalOnlyReason { return .original(.originalOnlyPage(why)) }
        if let p = outline.problem() { return .original(.invalidOutline(p)) }

        var note: String? = nil
        var last: [Violation] = []
        for attempt in 1...2 {
            let req = contract.buildRequest(outline: outline, level: level, retryNote: note, effort: effort, reasoningEffort: reasoningEffort)
            do {
                let answer = try await client.complete(req)
                switch LayoutPlanValidator.validate(answer: answer.text, outline: outline) {
                case .valid(let p): return .plan(p, attempts: attempt)
                case .invalid(let v): last = v
                }
            } catch AIError.truncated {
                last = [Violation(rule: .notJSON, detail: "the answer was cut off; make it shorter")]
            } catch let e as AIError {
                return .original(.modelError(e.userMessage))
            } catch {
                return .original(.modelError("\(error)"))
            }
            note = SimplifiedContract.retryNote(for: last)
        }
        return .original(.invalidPlan(last))
    }
}
