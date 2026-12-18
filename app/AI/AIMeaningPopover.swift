import AppKit

/// Transient popover that shows the AI meaning of a selected word or the AI explanation of a
/// selected passage. Plain text only. Closing it (for any reason) cancels the request.
final class AIMeaningPopover: NSObject, NSPopoverDelegate {
    private static var current: AIMeaningPopover?
    private static let padding: CGFloat = 18

    enum Mode {
        case meaning, explanation, summary, translation
        var title: String {
            switch self { case .meaning: return "Meaning"; case .explanation: return "Explanation"; case .summary: return "Summary"; case .translation: return "Translation" }
        }
        var busy: String {
            switch self { case .meaning: return "Looking up…"; case .explanation: return "Explaining…"; case .summary: return "Reading page…"; case .translation: return "Translating…" }
        }
        var width: CGFloat {
            switch self { case .meaning: return 380; case .explanation: return 460; case .summary: return 480; case .translation: return 460 }
        }
        /// Tallest the answer area gets before it scrolls (answers are capped at 700 / 1200 / 2500 characters: explain / summary / translation).
        var maxBodyHeight: CGFloat { self == .summary || self == .translation ? 320 : 260 }
    }

    private let mode: Mode
    private let word: String
    private let popover = NSPopover()
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let footerLabel = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var docWidth: NSLayoutConstraint?
    private var scrollHeight: NSLayoutConstraint?
    private var task: Task<Void, Never>?
    private weak var summaryTab: BRTab?

    static func closeCurrent() {
        guard let c = current else { return }
        current = nil
        c.task?.cancel()
        c.task = nil
        c.popover.close()
    }

    static func show(word: String, mode: Mode = .meaning, at point: NSPoint, in view: NSView) {
        closeCurrent()
        let p = AIMeaningPopover(word: word, mode: mode)
        current = p
        p.present(at: point, in: view)
    }

    /// AI Summarize Page: reads `tab`'s text through the bridge, then summarizes it. The heading is the page title.
    static func showSummary(of tab: BRTab, at point: NSPoint) {
        closeCurrent()
        let p = AIMeaningPopover(word: tab.title.trimmingCharacters(in: .whitespacesAndNewlines), mode: .summary)
        p.summaryTab = tab
        current = p
        p.present(at: point, in: tab.view)
    }

    private init(word: String, mode: Mode) {
        self.word = word
        self.mode = mode
        super.init()
    }

    private func present(at point: NSPoint, in view: NSView) {
        let width = mode.width
        let textWidth = width - 2 * Self.padding
        let heading: NSTextField
        if mode == .summary {
            let name = word.isEmpty ? "This page" : word
            heading = NSTextField(labelWithString: name)
            heading.font = .boldSystemFont(ofSize: 15)
            heading.lineBreakMode = .byTruncatingTail
            heading.setAccessibilityLabel("Page: \(name)")
        } else if mode == .meaning {
            heading = NSTextField(labelWithString: word)
            heading.font = .boldSystemFont(ofSize: 18)
            heading.lineBreakMode = .byTruncatingTail
            heading.setAccessibilityLabel("Word: \(word)")
        } else {
            // A short quote of the selection (single line collapsed, cut), so it is clear what is explained.
            let flat = word.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            let quote = flat.count > 90 ? String(flat.prefix(89)) + "…" : flat
            heading = NSTextField(labelWithString: "“\(quote)”")
            heading.font = .systemFont(ofSize: 13, weight: .medium)
            heading.textColor = .secondaryLabelColor
            heading.lineBreakMode = .byWordWrapping
            heading.maximumNumberOfLines = 2
            heading.cell?.wraps = true
            heading.cell?.truncatesLastVisibleLine = true
            heading.preferredMaxLayoutWidth = textWidth
            heading.setAccessibilityLabel("Selected text: \(flat)")
        }

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        spinner.setAccessibilityLabel(mode.busy)
        statusLabel.stringValue = mode.busy
        statusLabel.textColor = .secondaryLabelColor
        let status = NSStackView(views: [spinner, statusLabel])
        status.orientation = .horizontal
        status.spacing = 6

        bodyLabel.isSelectable = true
        bodyLabel.allowsEditingTextAttributes = false
        bodyLabel.font = .systemFont(ofSize: 14)
        bodyLabel.preferredMaxLayoutWidth = textWidth
        bodyLabel.isHidden = true
        bodyLabel.setAccessibilityLabel(mode.title)

        // The answer sits in a scroll view that grows with the text up to maxBodyHeight, then scrolls.
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.isHidden = true
        bodyLabel.translatesAutoresizingMaskIntoConstraints = false
        let doc = FlippedView()
        doc.addSubview(bodyLabel)
        scroll.documentView = doc
        NSLayoutConstraint.activate([
            bodyLabel.topAnchor.constraint(equalTo: doc.topAnchor),
            bodyLabel.leadingAnchor.constraint(equalTo: doc.leadingAnchor),
            bodyLabel.trailingAnchor.constraint(equalTo: doc.trailingAnchor),
            bodyLabel.bottomAnchor.constraint(equalTo: doc.bottomAnchor),
        ])
        docWidth = doc.widthAnchor.constraint(equalToConstant: textWidth)
        docWidth?.isActive = true
        scrollHeight = scroll.heightAnchor.constraint(equalToConstant: 20)
        scrollHeight?.isActive = true

        footerLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.isHidden = true

        var views: [NSView] = [heading, status, scroll, footerLabel]
        if mode == .translation {
            let title = NSTextField(labelWithString: "Translation → \(AIService.preferredLanguageName())")
            title.font = .boldSystemFont(ofSize: 15)
            title.lineBreakMode = .byTruncatingTail
            views.insert(title, at: 0)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding,
                                        bottom: Self.padding, right: Self.padding)
        // Fixed, readable size: the popover no longer shrinks to the word's width and doesn't
        // jump in width when the answer arrives (only its height grows to fit the text).
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        for v in views {
            v.widthAnchor.constraint(lessThanOrEqualToConstant: textWidth).isActive = true
        }

        let vc = NSViewController()
        vc.view = stack
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.delegate = self
        popover.setAccessibilityLabel("AI \(mode.title.lowercased()) of \(word)")

        let rect = NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)

        guard let provider = AIService.shared.activeProvider, !provider.model.isEmpty else {
            showError("No AI model is selected. Choose one from the ✨ menu.")
            return
        }
        let text = word, mode = self.mode, language = AIService.preferredLanguageName()
        if mode == .summary {
            runSummary(title: word, provider: provider)
            return
        }
        task = Task { @MainActor [weak self] in
            do {
                let m: AIMeaning
                switch mode {
                case .meaning: m = try await AIService.shared.meaning(of: text, using: provider)
                case .translation: m = try await AIService.shared.translation(of: text, to: language, using: provider)
                default: m = try await AIService.shared.explanation(of: text, using: provider)
                }
                guard !Task.isCancelled else { return }
                self?.showResult(m.text, model: provider.model)
            } catch {
                if Task.isCancelled { return }
                if let e = error as? AIError {
                    if e == .cancelled { return }
                    self?.showError(e.userMessage)
                } else {
                    self?.showError(error.localizedDescription)
                }
            }
        }
    }

    private func runSummary(title: String, provider firstProvider: AIProviderConfig) {
        guard let tab = summaryTab else { showError("Couldn't read this page."); return }
        task = Task { @MainActor [weak self] in
            // The bridge always answers once (nil if the tab closed or navigated). A late answer after
            // this popover was closed is dropped by the cancellation check.
            let page: BRPageText? = await withCheckedContinuation { c in
                tab.readablePageText { c.resume(returning: $0) }
            }
            guard !Task.isCancelled, let self = self else { return }
            guard let page = page else { self.showError("Couldn't read this page."); return }
            if page.checkFailed {
                self.showError("Couldn't check this page safely, so it wasn't summarized.")
                return
            }
            if page.hasSensitiveForm {
                self.showError("Summaries are off on pages with login or payment forms.")
                return
            }
            guard let provider = AIService.shared.activeProvider, !provider.model.isEmpty else {
                self.showError("No AI model is selected. Choose one from the ✨ menu.")
                return
            }
            self.statusLabel.stringValue = "Summarizing…"
            do {
                let m = try await AIService.shared.summary(of: page.text, title: page.title.isEmpty ? title : page.title,
                                                           using: provider)
                guard !Task.isCancelled else { return }
                self.showResult(m.text, model: provider.model, note: page.truncated ? "Summary of the first part of the page" : nil)
            } catch {
                if Task.isCancelled { return }
                if let e = error as? AIError {
                    if e == .cancelled { return }
                    self.showError(e.userMessage)
                } else {
                    self.showError(error.localizedDescription)
                }
            }
        }
    }

    private func finishLoading() {
        spinner.stopAnimation(nil)
        spinner.superview?.isHidden = true
    }

    private func showResult(_ text: String, model: String, note: String? = nil) {
        finishLoading()
        showBody(text)
        footerLabel.stringValue = (note.map { $0 + "\n" } ?? "") + "✨ \(model) · AI can be wrong."
        footerLabel.isHidden = false
        NSAccessibility.post(element: bodyLabel, notification: .layoutChanged)
    }

    private func showError(_ message: String) {
        finishLoading()
        bodyLabel.textColor = .secondaryLabelColor
        showBody(message)
    }

    private func showBody(_ text: String) {
        bodyLabel.stringValue = text
        scroll.isHidden = false
        bodyLabel.isHidden = false
        // Size to the wrapped text, up to maxBodyHeight (then it scrolls).
        let full = mode.width - 2 * Self.padding
        func height(_ w: CGFloat) -> CGFloat {
            ceil(bodyLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w, height: 10_000)).height ?? 40)
        }
        var width = full
        var fit = height(width)
        // Always-visible (legacy) scrollers take room from the text: narrow it so no line is clipped.
        if fit > mode.maxBodyHeight && scroll.scrollerStyle == .legacy {
            width = full - NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy)
            fit = height(width)
        }
        docWidth?.constant = width
        bodyLabel.preferredMaxLayoutWidth = width
        scrollHeight?.constant = min(fit, mode.maxBodyHeight)
    }

    func popoverDidClose(_ notification: Notification) {
        task?.cancel()
        task = nil
        if AIMeaningPopover.current === self { AIMeaningPopover.current = nil }
    }
}

/// Top-left origin document view so the answer starts at the top of the scroll area.
private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
