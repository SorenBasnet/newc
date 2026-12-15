import AppKit

/// Transient popover that shows the AI meaning of a selected word. Plain text only.
/// Closing it (for any reason) cancels the request.
final class AIMeaningPopover: NSObject, NSPopoverDelegate {
    private static var current: AIMeaningPopover?
    private static let width: CGFloat = 380
    private static let padding: CGFloat = 18

    private let word: String
    private let popover = NSPopover()
    private let spinner = NSProgressIndicator()
    private let statusLabel = NSTextField(wrappingLabelWithString: "Looking up…")
    private let bodyLabel = NSTextField(wrappingLabelWithString: "")
    private let footerLabel = NSTextField(labelWithString: "")
    private var task: Task<Void, Never>?

    static func closeCurrent() {
        guard let c = current else { return }
        current = nil
        c.task?.cancel()
        c.task = nil
        c.popover.close()
    }

    static func show(word: String, at point: NSPoint, in view: NSView) {
        closeCurrent()
        let p = AIMeaningPopover(word: word)
        current = p
        p.present(at: point, in: view)
    }

    private init(word: String) {
        self.word = word
        super.init()
    }

    private func present(at point: NSPoint, in view: NSView) {
        let heading = NSTextField(labelWithString: word)
        heading.font = .boldSystemFont(ofSize: 18)
        heading.lineBreakMode = .byTruncatingTail
        heading.setAccessibilityLabel("Word: \(word)")

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.startAnimation(nil)
        spinner.setAccessibilityLabel("Looking up")
        statusLabel.textColor = .secondaryLabelColor
        let status = NSStackView(views: [spinner, statusLabel])
        status.orientation = .horizontal
        status.spacing = 6

        bodyLabel.isSelectable = true
        bodyLabel.allowsEditingTextAttributes = false
        bodyLabel.font = .systemFont(ofSize: 14)
        bodyLabel.preferredMaxLayoutWidth = Self.width - 2 * Self.padding
        bodyLabel.isHidden = true
        bodyLabel.setAccessibilityLabel("Meaning")

        footerLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footerLabel.textColor = .secondaryLabelColor
        footerLabel.isHidden = true

        let stack = NSStackView(views: [heading, status, bodyLabel, footerLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: Self.padding, left: Self.padding,
                                        bottom: Self.padding, right: Self.padding)
        // Fixed, readable size: the popover no longer shrinks to the word's width and doesn't
        // jump in width when the answer arrives (only its height grows to fit the text).
        stack.widthAnchor.constraint(equalToConstant: Self.width).isActive = true
        stack.heightAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        for v in [heading, status, bodyLabel, footerLabel] {
            v.widthAnchor.constraint(lessThanOrEqualToConstant: Self.width - 2 * Self.padding).isActive = true
        }

        let vc = NSViewController()
        vc.view = stack
        popover.contentViewController = vc
        popover.behavior = .transient
        popover.delegate = self
        popover.setAccessibilityLabel("AI meaning of \(word)")

        let rect = NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        popover.show(relativeTo: rect, of: view, preferredEdge: .maxY)

        guard let provider = AIService.shared.activeProvider, !provider.model.isEmpty else {
            showError("No AI model is selected. Choose one from the ✨ menu.")
            return
        }
        let text = word
        task = Task { @MainActor [weak self] in
            do {
                let m = try await AIService.shared.meaning(of: text, using: provider)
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
        bodyLabel.stringValue = text
        bodyLabel.isHidden = false
        footerLabel.stringValue = "✨ \(model) · AI can be wrong."
        footerLabel.isHidden = false
        NSAccessibility.post(element: bodyLabel, notification: .layoutChanged)
    }

    private func showError(_ message: String) {
        finishLoading()
        bodyLabel.stringValue = message
        bodyLabel.textColor = .secondaryLabelColor
        bodyLabel.isHidden = false
    }

    func popoverDidClose(_ notification: Notification) {
        task?.cancel()
        task = nil
        if AIMeaningPopover.current === self { AIMeaningPopover.current = nil }
    }
}
