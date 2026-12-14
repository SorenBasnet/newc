import AppKit

/// Toolbar button (right end of the address bar) showing the AI model newc uses, with a menu to
/// switch between connected models, turn AI off, connect a new one, or open Settings → AI.
/// Reads only the provider list (no secrets) and never contacts a model.
final class AIModelMenuButton: NSButton {
    private let store = AIProviderStore.shared
    private static let maxTitle = 22

    override init(frame: NSRect) {
        super.init(frame: frame)
        bezelStyle = .texturedRounded
        isBordered = false
        imagePosition = .imageLeading
        imageHugsTitle = true
        font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize + 1)
        (cell as? NSButtonCell)?.lineBreakMode = .byTruncatingTail
        target = self
        action = #selector(showMenu)
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 28).isActive = true
        widthAnchor.constraint(lessThanOrEqualToConstant: 200).isActive = true
        // Below the address field (750): in a narrow window the model name truncates first.
        setContentCompressionResistancePriority(NSLayoutConstraint.Priority(700), for: .horizontal)
        NotificationCenter.default.addObserver(self, selector: #selector(update),
                                               name: .aiProvidersDidChange, object: nil)
        update()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Shows the active model's name, or only the icon when AI is off (no nagging).
    @objc private func update() {
        image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)
        if let p = store.activeProvider {
            title = Self.short(p.model.isEmpty ? p.name : p.model)
            contentTintColor = nil
            let what = p.model.isEmpty ? "\(p.name), no model chosen" : "\(p.model) (\(p.name))"
            toolTip = "AI model: " + what
            setAccessibilityLabel("AI model: \(what). Click to change")
        } else {
            title = ""
            contentTintColor = .secondaryLabelColor
            toolTip = store.providers.isEmpty ? "No AI model connected" : "AI is off"
            setAccessibilityLabel((toolTip ?? "AI") + ". Click to choose a model")
        }
        imagePosition = title.isEmpty ? .imageOnly : .imageLeading
        invalidateIntrinsicContentSize()
    }

    private static func short(_ s: String) -> String {
        s.count <= maxTitle ? s : String(s.prefix(maxTitle - 1)) + "…"
    }

    // MARK: Menu (rebuilt on every click so it is always current)

    @objc private func showMenu() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let header = NSMenuItem(title: "AI model", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        if store.providers.isEmpty {
            let none = NSMenuItem(title: "No model connected", action: nil, keyEquivalent: "")
            none.isEnabled = false
            menu.addItem(none)
        } else {
            for p in store.providers {
                let ready = !p.model.isEmpty
                let title = ready ? "\(p.model)  —  \(p.name)" : "\(p.name)  —  choose a model…"
                let item = NSMenuItem(title: title, action: #selector(choose(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = p.id
                item.state = store.activeID == p.id ? .on : .off
                item.toolTip = ready ? "Use \(p.model) for newc" : "Open Settings → AI to pick a model"
                menu.addItem(item)
            }
            let off = NSMenuItem(title: "Off (no AI)", action: #selector(turnOff), keyEquivalent: "")
            off.target = self
            off.state = store.activeID == nil ? .on : .off
            menu.addItem(off)
        }

        menu.addItem(.separator())
        let connect = NSMenuItem(title: "Connect a model", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (i, preset) in AIProviderPreset.allCases.enumerated() {
            let item = NSMenuItem(title: preset.displayName + "…", action: #selector(connect(_:)), keyEquivalent: "")
            item.target = self
            item.tag = i
            sub.addItem(item)
        }
        connect.submenu = sub
        menu.addItem(connect)
        let settings = NSMenuItem(title: "AI Settings…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)

        let y = isFlipped ? bounds.height + 4 : -4
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: y), in: self)
    }

    @objc private func choose(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID else { return }
        // Save any half-typed edits in an open Settings → AI first, or the switch would wipe them.
        guard SettingsWindowController.commitPendingAIEdits() else {
            SettingsWindowController.shared.showAI(selecting: nil)
            return
        }
        // Re-read after the commit: the user may have just cleared the model there.
        guard let p = store.provider(id: id) else { return }
        guard !p.model.isEmpty else {
            SettingsWindowController.shared.showAI(selecting: id)
            return
        }
        store.setActive(id)
    }

    @objc private func turnOff() {
        guard SettingsWindowController.commitPendingAIEdits() else {
            SettingsWindowController.shared.showAI(selecting: nil)
            return
        }
        store.setActive(nil)
    }

    @objc private func connect(_ sender: NSMenuItem) {
        let all = AIProviderPreset.allCases
        guard sender.tag >= 0, sender.tag < all.count else { return }
        SettingsWindowController.shared.showAI(adding: all[sender.tag])
    }

    @objc private func openSettings() {
        SettingsWindowController.shared.showAI(selecting: store.activeID, keepPlaceIfOpen: true)
    }
}
