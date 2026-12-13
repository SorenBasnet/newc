import AppKit

/// A permission request waiting for the user (queued per tab).
struct PendingPermission {
    let requestId: UInt64
    let kinds: BRPermissionKind
    let origin: String
    let decide: (BRPermissionDecision) -> Void
}

enum PermissionPrompt {
    static func message(origin: String, kinds: BRPermissionKind) -> String {
        let host = URL(string: origin)?.host ?? origin
        var parts: [String] = []
        if kinds.contains(.camera) { parts.append("use your camera") }
        if kinds.contains(.microphone) { parts.append("use your microphone") }
        if kinds.contains(.geolocation) { parts.append("know your location") }
        if kinds.contains(.clipboard) { parts.append("see text and images on your clipboard") }
        if kinds.contains(.multipleDownloads) { parts.append("download multiple files") }
        if kinds.contains(.other) || parts.isEmpty { parts.append("use an additional permission") }
        // "use your camera and use your microphone" reads badly: merge the common media pair.
        if kinds.contains(.camera) && kinds.contains(.microphone) {
            parts.removeAll { $0 == "use your camera" || $0 == "use your microphone" }
            parts.insert("use your camera and microphone", at: 0)
        }
        let text: String
        switch parts.count {
        case 1: text = parts[0]
        case 2: text = parts[0] + " and " + parts[1]
        default: text = parts.dropLast().joined(separator: ", ") + ", and " + parts.last!
        }
        return "\(host) wants to \(text)"
    }
}

/// Content of the permission popover: message, "Remember" checkbox, Block / Allow.
final class PermissionPromptViewController: NSViewController {
    private let message: String
    private let onAnswer: (BRPermissionDecision, Bool) -> Void
    private let canRemember: Bool
    private let remember = NSButton(checkboxWithTitle: "Remember this decision", target: nil, action: nil)

    init(message: String, canRemember: Bool, onAnswer: @escaping (BRPermissionDecision, Bool) -> Void) {
        self.message = message
        self.canRemember = canRemember
        self.onAnswer = onAnswer
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let label = NSTextField(wrappingLabelWithString: message)
        label.font = .systemFont(ofSize: 13, weight: .medium)
        label.preferredMaxLayoutWidth = 300
        remember.state = .off
        remember.isHidden = !canRemember
        let block = NSButton(title: "Block", target: self, action: #selector(blockClicked))
        let allow = NSButton(title: "Allow", target: self, action: #selector(allowClicked))
        allow.keyEquivalent = "\r"
        block.setAccessibilityLabel("Block")
        allow.setAccessibilityLabel("Allow")
        let buttons = NSStackView(views: [block, allow])
        buttons.spacing = 8
        let stack = NSStackView(views: [label, remember, buttons])
        stack.orientation = .vertical
        stack.alignment = .trailing
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.setAccessibilityLabel("Permission request")
        label.widthAnchor.constraint(equalToConstant: 300).isActive = true
        view = stack
    }

    @objc private func allowClicked() { onAnswer(.allow, remember.state == .on) }
    @objc private func blockClicked() { onAnswer(.deny, remember.state == .on) }

    override func cancelOperation(_ sender: Any?) { onAnswer(.dismiss, false) }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(self)   // so Esc reaches cancelOperation
    }

    override var acceptsFirstResponder: Bool { true }
}
