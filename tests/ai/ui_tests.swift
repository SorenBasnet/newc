import AppKit

// Smoke tests for the AI chat views (AppKit, no window needed).
var failures = 0
func check(_ c: Bool, _ n: String) { print(c ? "  ok   \(n)" : "  FAIL \(n)"); if !c { failures += 1 } }

@main
struct UITests {
    @MainActor static func main() {
        _ = NSApplication.shared
        let t = FittingTextView()
        t.setAttributed(NSAttributedString(string: "hello world"))
        check(t.string == "hello world", "FittingTextView holds text after setAttributed")
        check(t.intrinsicContentSize.height > 0, "FittingTextView has a text height")

        let a = AssistantTextView()
        a.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        a.render("# Title\n\nSome **bold** text\n\n```\ncode here\n```\n\n- one\n- two")
        check(a.arrangedSubviews.count == 4, "assistant view builds one view per block (got \(a.arrangedSubviews.count))")
        let texts = a.arrangedSubviews.compactMap { ($0 as? FittingTextView)?.string }
        check(texts.contains("Title") && texts.contains("Some bold text"), "headings and paragraphs render their text")
        check(texts.contains(where: { $0.contains("one") && $0.contains("two") }), "lists render their items")
        let code = a.arrangedSubviews.compactMap { $0 as? CodeBlockView }.first
        check(code != nil, "code block view present")
        a.render("# Title\n\nSome **bold** text")
        check(a.arrangedSubviews.count == 2, "re-render drops removed blocks")
        print(failures == 0 ? "UI checks passed" : "\(failures) UI checks FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
