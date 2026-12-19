import AppKit

/// Find-in-page bar: search field, "n of m" label, previous/next, Done.
final class FindBar: NSView, NSTextFieldDelegate {
    var onSearch: ((String) -> Void)?
    var onStep: ((Bool) -> Void)?     // true = forward
    var onDone: (() -> Void)?

    static let height: CGFloat = 34
    private let field = NSTextField()
    private let resultLabel = NSTextField(labelWithString: "")

    var text: String { field.stringValue }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        field.placeholderString = "Find in page"
        field.bezelStyle = .roundedBezel
        field.delegate = self
        field.setAccessibilityLabel("Find in page")
        field.translatesAutoresizingMaskIntoConstraints = false
        field.widthAnchor.constraint(equalToConstant: 240).isActive = true

        resultLabel.textColor = Theme.muted
        resultLabel.font = .systemFont(ofSize: 12)
        resultLabel.setAccessibilityLabel("Find results")
        resultLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let prev = button("chevron.up", "Previous Match", #selector(prevClicked))
        let next = button("chevron.down", "Next Match", #selector(nextClicked))
        let done = NSButton(title: "Done", target: self, action: #selector(doneClicked))
        done.bezelStyle = .rounded
        done.controlSize = .small
        done.setAccessibilityLabel("Close find bar")

        let stack = NSStackView(views: [field, prev, next, resultLabel, done])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Find bar")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                         target: self, action: action)
        b.isBordered = false
        b.toolTip = label
        b.setAccessibilityLabel(label)
        return b
    }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.backgroundColor = Theme.cgColor(Theme.chrome, in: effectiveAppearance)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func focusField() {
        window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)
    }

    func setResult(current: Int, total: Int) {
        if field.stringValue.isEmpty { resultLabel.stringValue = "" }
        else if total <= 0 { resultLabel.stringValue = "Not found" }
        else { resultLabel.stringValue = "\(current) of \(total)" }
    }

    func clearResult() { resultLabel.stringValue = "" }

    @objc private func prevClicked() { onStep?(false) }
    @objc private func nextClicked() { onStep?(true) }
    @objc private func doneClicked() { onDone?() }

    func controlTextDidChange(_ obj: Notification) { onSearch?(field.stringValue) }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false
            onStep?(!shift)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onDone?()
            return true
        default:
            return false
        }
    }
}
