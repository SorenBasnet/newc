import AppKit

/// Shown over one tab's page after its renderer process died. Uses system colors only.
final class CrashView: NSView {
    let reloadButton = NSButton(title: "Reload", target: nil, action: nil)
    private let icon = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "Reload to try again.")

    static func message(for status: BRTerminationStatus) -> String {
        switch status {
        case .outOfMemory: return "This page ran out of memory"
        case .killed: return "This page was stopped"
        default: return "This page crashed"
        }
    }

    init(status: BRTerminationStatus, onReload: @escaping () -> Void) {
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
        let message = CrashView.message(for: status)

        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil)
        icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 44, weight: .regular)
        icon.contentTintColor = Theme.muted
        icon.setAccessibilityElement(false)

        heading.stringValue = message
        heading.font = .systemFont(ofSize: 20, weight: .semibold)
        heading.textColor = Theme.text
        heading.alignment = .center
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = Theme.muted
        detail.alignment = .center

        reloadButton.bezelStyle = .rounded
        reloadButton.setAccessibilityLabel("Reload page")
        let callback = onReload
        reloadButton.target = self
        reloadButton.action = #selector(reloadClicked)
        self.onReload = callback

        let stack = NSStackView(views: [icon, heading, detail, reloadButton])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 10
        stack.setCustomSpacing(18, after: detail)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -24),
        ])
        setAccessibilityRole(.group)
        setAccessibilityLabel("Page crashed: \(message)")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private var onReload: (() -> Void)?
    @objc private func reloadClicked() { onReload?() }

    override func updateLayer() {
        layer?.backgroundColor = Theme.cgColor(Theme.chrome, in: effectiveAppearance)
    }
    override var wantsUpdateLayer: Bool { true }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
    // Swallow clicks so they never reach the dead page underneath.
    override func mouseDown(with event: NSEvent) {}
}
