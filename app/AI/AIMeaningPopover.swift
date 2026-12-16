import AppKit

/// Transient popover that shows the AI meaning of a selected word or the AI explanation of a
/// selected passage. Plain text only. Closing it (for any reason) cancels the request.
final class AIMeaningPopover: NSObject, NSPopoverDelegate {
    private static var current: AIMeaningPopover?
    private static let padding: CGFloat = 18

    enum Mode {
        case meaning, explanation
        var title: String { self == .meaning ? "Meaning" : "Explanation" }
        var busy: String { self == .meaning ? "Looking up…" : "Explaining…" }
        var width: CGFloat { self == .meaning ? 380 : 460 }
        /// Tallest the answer area gets before it scrolls (the answer is capped at 700 characters).
        var maxBodyHeight: CGFloat { 260 }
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

    private init(word: String, mode: Mode) {
        self.word = word
        self.mode = mode
        super.init()
    }

    private func present(at point: NSPoint, in view: NSView) {
        let width = mode.width
        let textWidth = width - 2 * Self.padding
        let heading: NSTextField
        if mode == .meaning {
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

        let stack = NSStackView(views: [heading, status, scroll, footerLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding,
                                        bottom: Self.padding, right: Self.padding)
        // Fixed, readable size: the popover no longer shrinks to the word's width and doesn't
        // jump in width when the answer arrives (only its height grows to fit the text).
        stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        for v in [heading, status, scroll, footerLabel] {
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
        let text = word, mode = self.mode
        task = Task { @MainActor [weak self] in
            do {
                let m = mode == .meaning
                    ? try await AIService.shared.meaning(of: text, using: provider)
                    : try await AIService.shared.explanation(of: text, using: provider)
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

    private func finishLoading() {
        spinner.stopAnimation(nil)
        spinner.superview?.isHidden = true
    }

    private func showResult(_ text: String, model: String) {
        finishLoading()
        showBody(text)
        footerLabel.stringValue = "✨ \(model) · AI can be wrong."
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
