import AppKit

// Views for AI mode: Markdown rendering (native attributed text, never HTML), message rows, input box.

/// A read-only, selectable text view that sizes itself to its text (height depends on width).
final class FittingTextView: NSTextView, NSTextViewDelegate {
    var onLink: ((URL) -> Void)?
    private var lastHeight: CGFloat = -1

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        isRichText = true
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isVerticallyResizable = false
        isHorizontallyResizable = false
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .vertical)
        setContentCompressionResistancePriority(.required, for: .vertical)
        linkTextAttributes = [.foregroundColor: Theme.text, .underlineStyle: NSUnderlineStyle.single.rawValue]
        delegate = self
    }
    override init(frame: NSRect, textContainer: NSTextContainer?) { super.init(frame: frame, textContainer: textContainer) }
    required init?(coder: NSCoder) { fatalError("not used") }

    func setAttributed(_ s: NSAttributedString) {
        textStorage?.setAttributedString(s)
        invalidateIntrinsicContentSize()
    }

    override var intrinsicContentSize: NSSize {
        guard let lm = layoutManager, let tc = textContainer else { return super.intrinsicContentSize }
        lm.ensureLayout(for: tc)
        return NSSize(width: NSView.noIntrinsicMetric, height: ceil(lm.usedRect(for: tc).height))
    }

    override func layout() {
        super.layout()
        let h = intrinsicContentSize.height
        if abs(h - lastHeight) > 0.5 { lastHeight = h; invalidateIntrinsicContentSize() }
    }

    // Never a window drag, never a text cursor on clicks outside text.
    override var mouseDownCanMoveWindow: Bool { false }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)),
           let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            onLink?(url)
        }
        return true   // handled (or refused): never hand a model-provided link to the system
    }
}

/// Markdown to native attributed text. Only presentation: no HTML, no scripts, links limited to http(s).
enum AIMarkdownRenderer {
    static let bodyFont = NSFont.systemFont(ofSize: 14)
    static let codeFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    private static func paragraphStyle(headIndent: CGFloat = 0, firstLine: CGFloat = 0, spacing: CGFloat = 0) -> NSMutableParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 3
        p.firstLineHeadIndent = firstLine
        p.headIndent = headIndent
        p.paragraphSpacing = spacing
        return p
    }

    /// Inline Markdown (bold, italic, code, links) in `font`/`color`.
    static func inline(_ source: String, font: NSFont = bodyFont, color: NSColor = Theme.text,
                       style: NSParagraphStyle? = nil) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        let base: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color,
                                                   .paragraphStyle: style ?? paragraphStyle()]
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: source, options: options) else {
            return NSMutableAttributedString(string: source, attributes: base)
        }
        for run in parsed.runs {
            var attrs = base
            var f = font
            if let intent = run.inlinePresentationIntent {
                if intent.contains(.code) {
                    f = codeFont
                    attrs[.backgroundColor] = Theme.raised
                } else {
                    if intent.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
                    if intent.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
                }
                if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            }
            attrs[.font] = f
            if let link = run.link, let scheme = link.scheme?.lowercased(), scheme == "http" || scheme == "https" {
                attrs[.link] = link
            }
            out.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attrs))
        }
        return out
    }

    static func attributed(for block: AIMarkdownBlock) -> NSAttributedString {
        switch block {
        case .paragraph(let t):
            return inline(t)
        case .heading(let level, let t):
            let size: CGFloat = level == 1 ? 20 : level == 2 ? 17 : level == 3 ? 15 : 14
            return inline(t, font: .systemFont(ofSize: size, weight: .semibold))
        case .quote(let t):
            return inline(t, color: Theme.muted, style: paragraphStyle(headIndent: 14, firstLine: 14))
        case .list(let ordered, let start, let items):
            let out = NSMutableAttributedString()
            var counters: [Int: Int] = [:]
            for (n, item) in items.enumerated() {
                let level = min(item.indent, 4)
                let indent = CGFloat(level) * 18
                let style = paragraphStyle(headIndent: indent + 20, firstLine: indent, spacing: 2)
                style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 20)]
                var marker = level == 0 ? "\u{2022}" : "\u{25E6}"
                if ordered {
                    let c = (counters[level] ?? (level == 0 ? start : 1))
                    counters[level] = c + 1
                    marker = "\(c)."
                }
                counters.keys.filter { $0 > level }.forEach { counters[$0] = nil }
                let line = NSMutableAttributedString(string: marker + "\t", attributes: [
                    .font: bodyFont, .foregroundColor: Theme.muted, .paragraphStyle: style])
                line.append(inline(item.text, style: style))
                if n < items.count - 1 { line.append(NSAttributedString(string: "\n")) }
                out.append(line)
            }
            return out
        case .code, .rule:
            return NSAttributedString()
        }
    }
}

/// Code block: raised, monospaced, selectable.
final class CodeBlockView: ThemedView {
    private let text = FittingTextView()

    init() {
        super.init(frame: .zero)
        fill = Theme.raised
        cornerRadius = 8
        translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        NSLayoutConstraint.activate([
            text.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            text.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            text.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
        ])
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func set(code: String) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        text.setAttributed(NSAttributedString(string: code, attributes: [
            .font: AIMarkdownRenderer.codeFont, .foregroundColor: Theme.text, .paragraphStyle: style]))
    }
}

/// An assistant answer: the Markdown blocks as a vertical stack, updated in place while streaming.
final class AssistantTextView: NSStackView {
    var onLink: ((URL) -> Void)?
    private var blocks: [AIMarkdownBlock] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .width
        spacing = 10
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private enum Kind { case text, code, rule }
    private func kind(_ b: AIMarkdownBlock) -> Kind {
        switch b {
        case .code: return .code
        case .rule: return .rule
        default: return .text
        }
    }

    private func makeView(_ b: AIMarkdownBlock) -> NSView {
        let v: NSView
        switch kind(b) {
        case .code: v = CodeBlockView()
        case .rule:
            let r = ThemedView(frame: .zero)
            r.fill = Theme.raised
            r.translatesAutoresizingMaskIntoConstraints = false
            r.heightAnchor.constraint(equalToConstant: 1).isActive = true
            v = r
        case .text:
            let t = FittingTextView()
            t.onLink = { [weak self] in self?.onLink?($0) }
            v = t
        }
        fill(v, with: b)
        return v
    }

    private func fill(_ v: NSView, with b: AIMarkdownBlock) {
        switch b {
        case .code(_, let code): (v as? CodeBlockView)?.set(code: code)
        case .rule: break
        default: (v as? FittingTextView)?.setAttributed(AIMarkdownRenderer.attributed(for: b))
        }
    }

    func render(_ markdown: String) {
        let new = AIMarkdown.blocks(markdown)
        guard new != blocks else { return }
        for (i, b) in new.enumerated() {
            if i < blocks.count {
                if blocks[i] == b { continue }
                if kind(blocks[i]) == kind(b) { fill(arrangedSubviews[i], with: b); continue }
                let old = arrangedSubviews[i]
                removeArrangedSubview(old); old.removeFromSuperview()
                insertArrangedSubview(makeView(b), at: i)
            } else {
                addArrangedSubview(makeView(b))
            }
        }
        while arrangedSubviews.count > new.count {
            let v = arrangedSubviews.last!
            removeArrangedSubview(v); v.removeFromSuperview()
        }
        blocks = new
    }
}

/// Small text-and-icon button used under answers.
func chatActionButton(_ symbol: String, _ label: String, target: AnyObject, action: Selector) -> NSButton {
    let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                     target: target, action: action)
    b.isBordered = false
    b.imagePosition = .imageOnly
    b.contentTintColor = Theme.muted
    b.toolTip = label
    b.setAccessibilityLabel(label)
    b.translatesAutoresizingMaskIntoConstraints = false
    b.widthAnchor.constraint(equalToConstant: 24).isActive = true
    b.heightAnchor.constraint(equalToConstant: 24).isActive = true
    return b
}

/// One user message: right-aligned bubble.
final class UserMessageView: NSView {
    init(text: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        let bubble = ThemedView(frame: .zero)
        bubble.fill = Theme.raised
        bubble.cornerRadius = 16
        bubble.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(wrappingLabelWithString: text)
        label.font = AIMarkdownRenderer.bodyFont
        label.textColor = Theme.text
        label.isSelectable = true
        label.translatesAutoresizingMaskIntoConstraints = false
        bubble.addSubview(label)
        addSubview(bubble)
        NSLayoutConstraint.activate([
            bubble.topAnchor.constraint(equalTo: topAnchor),
            bubble.bottomAnchor.constraint(equalTo: bottomAnchor),
            bubble.trailingAnchor.constraint(equalTo: trailingAnchor),
            bubble.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 60),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -14),
        ])
        setAccessibilityLabel("You: \(text)")
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// One assistant message: text, optional status/error line, Copy and Retry.
final class AssistantMessageView: NSStackView {
    let textView = AssistantTextView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let actions = NSStackView()
    private var copyButton: NSButton!
    private var retryButton: NSButton!
    var onCopy: (() -> Void)?
    var onRetry: (() -> Void)?

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .width
        spacing = 6
        translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.isSelectable = true
        copyButton = chatActionButton("doc.on.doc", "Copy answer", target: self, action: #selector(copyTapped))
        retryButton = chatActionButton("arrow.clockwise", "Try again", target: self, action: #selector(retryTapped))
        actions.orientation = .horizontal
        actions.spacing = 2
        actions.alignment = .centerY
        actions.setViews([copyButton, retryButton], in: .leading)
        addArrangedSubview(textView)
        addArrangedSubview(statusLabel)
        addArrangedSubview(actions)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Assistant answer")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `status`: shown muted (or red when `isError`). `showActions` only for finished answers.
    func update(text: String, status: String?, isError: Bool, showActions: Bool, canRetry: Bool, hasText: Bool) {
        textView.render(text)
        textView.isHidden = !hasText
        statusLabel.stringValue = status ?? ""
        statusLabel.textColor = isError ? NSColor.systemRed.withAlphaComponent(0.85) : Theme.muted
        statusLabel.isHidden = status == nil
        actions.isHidden = !showActions
        copyButton.isHidden = !hasText
        retryButton.isHidden = !canRetry
    }

    @objc private func copyTapped() { onCopy?() }
    @objc private func retryTapped() { onRetry?() }
}

// MARK: Input box

private final class ChatTextView: NSTextView {
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Rounded multi-line input: Enter sends, Shift-Enter newline; grows to ~8 lines; send/stop button.
final class ChatInputView: ThemedView, NSTextViewDelegate {
    var onSend: ((String) -> Void)?
    var onStop: (() -> Void)?
    private let scroll = NSScrollView()
    private let textView = ChatTextView()
    private let placeholder = NSTextField(labelWithString: "Ask anything")
    private let modelLabel = NSTextField(labelWithString: "")
    private let sendButton = NSButton()
    private var heightC: NSLayoutConstraint!
    private static let maxHeight: CGFloat = 8 * 19

    var isGenerating = false { didSet { updateButton() } }
    var isEnabled = true { didSet { textView.isEditable = isEnabled; updateButton(); updatePlaceholder() } }
    var placeholderText = "Ask anything" { didSet { updatePlaceholder() } }
    var modelName = "" { didSet { modelLabel.stringValue = modelName } }

    init() {
        super.init(frame: .zero)
        fill = Theme.raised
        cornerRadius = 22
        translatesAutoresizingMaskIntoConstraints = false

        textView.font = .systemFont(ofSize: 14)
        textView.textColor = Theme.text
        textView.insertionPointColor = Theme.text
        textView.drawsBackground = false
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.textContainerInset = NSSize(width: 0, height: 2)
        textView.textContainer?.lineFragmentPadding = 0
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.delegate = self
        textView.setAccessibilityLabel("Message")
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.translatesAutoresizingMaskIntoConstraints = false

        placeholder.font = .systemFont(ofSize: 14)
        placeholder.textColor = Theme.muted
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        placeholder.setAccessibilityElement(false)

        modelLabel.font = .systemFont(ofSize: 11)
        modelLabel.textColor = Theme.muted
        modelLabel.lineBreakMode = .byTruncatingTail
        modelLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)   // never sets a minimum window width
        modelLabel.translatesAutoresizingMaskIntoConstraints = false
        modelLabel.setAccessibilityLabel("Model")

        sendButton.isBordered = false
        sendButton.imagePosition = .imageOnly
        sendButton.target = self
        sendButton.action = #selector(sendOrStop)
        sendButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(scroll); addSubview(placeholder); addSubview(modelLabel); addSubview(sendButton)
        heightC = scroll.heightAnchor.constraint(equalToConstant: 22)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            scroll.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            heightC,
            placeholder.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            placeholder.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 2),
            sendButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            sendButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -8),
            sendButton.widthAnchor.constraint(equalToConstant: 30),
            sendButton.heightAnchor.constraint(equalToConstant: 30),
            sendButton.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 6),
            modelLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            modelLabel.trailingAnchor.constraint(lessThanOrEqualTo: sendButton.leadingAnchor, constant: -8),
            modelLabel.centerYAnchor.constraint(equalTo: sendButton.centerYAnchor),
        ])
        updateButton()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    // Clicking anywhere in the box focuses the text.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(textView) }

    func focus() { if isEnabled { window?.makeFirstResponder(textView) } }

    private var canSend: Bool {
        isEnabled && !textView.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func updatePlaceholder() {
        placeholder.stringValue = placeholderText
        placeholder.isHidden = !textView.string.isEmpty
    }

    private func updateButton() {
        let name = isGenerating ? "stop.circle.fill" : "arrow.up.circle.fill"
        let label = isGenerating ? "Stop" : "Send"
        sendButton.image = NSImage(systemSymbolName: name, accessibilityDescription: label)
        sendButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 26, weight: .regular)
        sendButton.contentTintColor = (isGenerating || canSend) ? Theme.text : Theme.muted
        sendButton.isEnabled = isGenerating || canSend
        sendButton.toolTip = label
        sendButton.setAccessibilityLabel(label)
    }

    private func resize() {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        lm.ensureLayout(for: tc)
        let h = ceil(lm.usedRect(for: tc).height) + 4
        heightC.constant = min(max(h, 22), Self.maxHeight)
        scroll.hasVerticalScroller = h > Self.maxHeight
    }

    func textDidChange(_ notification: Notification) {
        updatePlaceholder()
        updateButton()
        resize()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard selector == #selector(NSResponder.insertNewline(_:)) else { return false }
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true {
            textView.insertNewlineIgnoringFieldEditor(nil)
        } else if !isGenerating { send() }
        return true
    }

    private func send() {
        guard canSend else { return }
        let text = textView.string.trimmingCharacters(in: .whitespacesAndNewlines)
        textView.string = ""
        textDidChange(Notification(name: NSText.didChangeNotification))
        onSend?(text)
    }

    @objc private func sendOrStop() {
        if isGenerating { onStop?() } else { send() }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateButton()
    }
}
