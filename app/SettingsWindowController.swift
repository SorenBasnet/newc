import AppKit

/// Table that reports Delete (remove selected).
private final class PermissionTable: NSTableView {
    var onDelete: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        if event.keyCode == 51 || event.keyCode == 117 { onDelete?() } else { super.keyDown(with: event) }
    }
}

/// Single-instance Settings window: General, Privacy, Site Permissions, AI.
final class SettingsWindowController: NSWindowController, NSTextFieldDelegate,
                                      NSTableViewDataSource, NSTableViewDelegate, NSWindowDelegate {
    static let shared: SettingsWindowController = {
        let c = SettingsWindowController()
        created = c
        return c
    }()
    /// Set once `shared` exists (it then lives for the app's lifetime), so callers can reach it
    /// without creating the window.
    private static var created: SettingsWindowController?

    private let prefs = Preferences.shared
    private let homepageField = NSTextField()
    private let homepageNote = NSTextField(labelWithString: "")
    private let enginePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let appearancePopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let toolbarCheckbox = NSButton(checkboxWithTitle: "Always show toolbar", target: nil, action: nil)
    private let pathControl = NSPathControl()
    private let askCheckbox = NSButton(checkboxWithTitle: "Ask where to save each file", target: nil, action: nil)
    private let privacyNote = NSTextField(wrappingLabelWithString: "")
    private let table = PermissionTable()
    private var records: [PermissionRecord] = []
    private var removeButton: NSButton!
    private let aiPane = AISettingsPane()
    private let tabs = NSTabView()

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()

    private init() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 580),
                              styleMask: [.titled, .closable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.setFrameAutosaveName("newc.settingsWindow")

        tabs.translatesAutoresizingMaskIntoConstraints = false
        for (title, view) in [("General", buildGeneral()), ("Privacy", buildPrivacy()),
                              ("Site Permissions", buildPermissions()), ("AI", aiPane)] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            item.view = view
            tabs.addTabViewItem(item)
        }
        let content = NSView()
        content.addSubview(tabs)
        NSLayoutConstraint.activate([
            tabs.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            tabs.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 12),
            tabs.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -12),
            tabs.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
        ])
        window.contentView = content
        window.contentMinSize = NSSize(width: 720, height: 540)

        NotificationCenter.default.addObserver(self, selector: #selector(permissionsChanged),
                                               name: Notification.Name("PermissionStoreDidChange"), object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(loadPrefs),
                                               name: .preferencesDidChange, object: nil)
        loadPrefs()
        reloadPermissions()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func windowWillClose(_ notification: Notification) { aiPane.windowWillClose() }

    /// Saves half-typed edits in Settings → AI (if that window was ever created) before something
    /// else changes the provider list. False while the pane is asking about a server change.
    static func commitPendingAIEdits() -> Bool { created?.aiPane.commitPendingEdits() ?? true }

    /// Opens Settings on the AI tab, selecting `id` (or keeping the current selection when nil).
    /// With `keepPlaceIfOpen`, an AI tab that is already showing keeps its selection.
    func showAI(selecting id: UUID?, keepPlaceIfOpen: Bool = false) {
        let showingAI = window?.isVisible == true && tabs.selectedTabViewItem?.identifier as? String == "AI"
        show()
        if keepPlaceIfOpen && showingAI { return }
        tabs.selectTabViewItem(withIdentifier: "AI")
        if let id { aiPane.select(id) }
    }

    /// Opens Settings on the AI tab with a new provider from `preset`, ready to set up.
    func showAI(adding preset: AIProviderPreset) {
        show()
        tabs.selectTabViewItem(withIdentifier: "AI")
        aiPane.add(preset)
    }

    func show() {
        if window?.isVisible == false { window?.center() }
        loadPrefs()
        reloadPermissions()
        NSApp.activate(ignoringOtherApps: true)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: General

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        return l
    }

    private func buildGeneral() -> NSView {
        homepageField.placeholderString = "https://www.google.com"
        homepageField.delegate = self
        homepageField.setAccessibilityLabel("Homepage")
        homepageNote.textColor = .systemRed
        homepageNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        homepageNote.setAccessibilityElement(false)

        for e in SearchEngine.allCases { enginePopup.addItem(withTitle: e.displayName) }
        enginePopup.target = self
        enginePopup.action = #selector(engineChanged)
        enginePopup.setAccessibilityLabel("Search engine")

        for m in AppearanceMode.allCases { appearancePopup.addItem(withTitle: m.displayName) }
        appearancePopup.target = self
        appearancePopup.action = #selector(appearanceChanged)
        appearancePopup.setAccessibilityLabel("Appearance")
        toolbarCheckbox.target = self
        toolbarCheckbox.action = #selector(toolbarChanged)

        pathControl.pathStyle = .standard
        pathControl.isEditable = false
        pathControl.setContentHuggingPriority(.defaultLow, for: .horizontal)
        pathControl.setAccessibilityLabel("Downloads folder")
        let choose = NSButton(title: "Choose…", target: self, action: #selector(chooseFolder))
        choose.setAccessibilityLabel("Choose downloads folder")
        let pathRow = NSStackView(views: [pathControl, choose])
        pathRow.spacing = 8

        askCheckbox.target = self
        askCheckbox.action = #selector(askChanged)

        let grid = NSGridView(views: [
            [label("Homepage:"), homepageField],
            [NSGridCell.emptyContentView, homepageNote],
            [label("Search engine:"), enginePopup],
            [label("Appearance:"), appearancePopup],
            [NSGridCell.emptyContentView, toolbarCheckbox],
            [label("Downloads folder:"), pathRow],
            [NSGridCell.emptyContentView, askCheckbox],
        ])
        grid.translatesAutoresizingMaskIntoConstraints = false
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.row(at: 1).topPadding = -6
        enginePopup.setContentHuggingPriority(.required, for: .horizontal)
        grid.cell(for: enginePopup)?.xPlacement = .leading
        grid.cell(for: askCheckbox)?.xPlacement = .leading
        appearancePopup.setContentHuggingPriority(.required, for: .horizontal)
        grid.cell(for: appearancePopup)?.xPlacement = .leading
        grid.cell(for: toolbarCheckbox)?.xPlacement = .leading

        let v = NSView()
        v.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            grid.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            grid.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -20),
        ])
        return v
    }

    @objc private func loadPrefs() {
        if homepageField.currentEditor() == nil {   // keep a half-typed homepage
            homepageField.stringValue = prefs.homepage.absoluteString
            homepageNote.stringValue = ""
        }
        if let i = SearchEngine.allCases.firstIndex(of: prefs.searchEngine) { enginePopup.selectItem(at: i) }
        if let i = AppearanceMode.allCases.firstIndex(of: prefs.appearance) { appearancePopup.selectItem(at: i) }
        toolbarCheckbox.state = prefs.alwaysShowToolbar ? .on : .off
        pathControl.url = prefs.downloadDirectory
        askCheckbox.state = prefs.askWhereToSave ? .on : .off
    }

    /// Accepts "example.com" (assumes https) and any URL with a scheme and host; nil otherwise.
    private func validatedHomepage(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let withScheme = text.contains("://") ? text : "https://" + text
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased(),
              ["http", "https", "file"].contains(scheme),
              scheme == "file" || (url.host?.isEmpty == false) else { return nil }
        return url
    }

    func controlTextDidChange(_ obj: Notification) { commitHomepage(final: false) }
    func controlTextDidEndEditing(_ obj: Notification) {
        if commitHomepage(final: true) { homepageField.stringValue = prefs.homepage.absoluteString }
    }

    @discardableResult
    private func commitHomepage(final: Bool) -> Bool {
        let raw = homepageField.stringValue
        if raw.trimmingCharacters(in: .whitespaces).isEmpty {
            homepageNote.stringValue = ""
            if final { prefs.homepage = Preferences.defaultHomepage }
            return final
        }
        guard let url = validatedHomepage(raw) else {
            homepageNote.stringValue = "Enter a valid web address."
            if final { homepageField.stringValue = prefs.homepage.absoluteString; homepageNote.stringValue = "" }
            return false
        }
        homepageNote.stringValue = ""
        if url != prefs.homepage { prefs.homepage = url }
        return final
    }

    @objc private func engineChanged() {
        let i = enginePopup.indexOfSelectedItem
        if i >= 0 { prefs.searchEngine = SearchEngine.allCases[i] }
    }

    @objc private func appearanceChanged() {
        let i = appearancePopup.indexOfSelectedItem
        if i >= 0 { prefs.appearance = AppearanceMode.allCases[i] }
    }

    @objc private func toolbarChanged() { prefs.alwaysShowToolbar = toolbarCheckbox.state == .on }

    @objc private func askChanged() { prefs.askWhereToSave = askCheckbox.state == .on }

    @objc private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.directoryURL = prefs.downloadDirectory
        guard let window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.prefs.downloadDirectory = url
        }
    }

    // MARK: Privacy

    private func buildPrivacy() -> NSView {
        func button(_ title: String, _ action: Selector, _ blurb: String) -> NSView {
            let b = NSButton(title: title, target: self, action: action)
            b.widthAnchor.constraint(equalToConstant: 210).isActive = true
            let d = NSTextField(wrappingLabelWithString: blurb)
            d.textColor = .secondaryLabelColor
            d.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            d.setAccessibilityElement(false)
            let row = NSStackView(views: [b, d])
            row.spacing = 12
            row.alignment = .firstBaseline
            return row
        }
        privacyNote.textColor = .secondaryLabelColor
        privacyNote.setAccessibilityLabel("Status")
        privacyNote.setAccessibilityRole(.staticText)

        let stack = NSStackView(views: [
            button("Clear History…", #selector(clearHistory), "Pages you visited."),
            button("Clear Cookies…", #selector(clearCookies), "Signs you out of most sites."),
            button("Clear Cache…", #selector(clearCache), "Cached images and files."),
            button("Clear All Browsing Data…", #selector(clearAll), "History now; cookies and site data after relaunch."),
            privacyNote,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        let v = NSView()
        v.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: v.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -20),
        ])
        return v
    }

    private func confirm(_ message: String, info: String, ok: String, then: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.alertStyle = .warning
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "Cancel")
        let run: (NSApplication.ModalResponse) -> Void = { if $0 == .alertFirstButtonReturn { then() } }
        if let window { alert.beginSheetModal(for: window, completionHandler: run) } else { run(alert.runModal()) }
    }

    private func note(_ s: String) {
        privacyNote.stringValue = s
        NSAccessibility.post(element: privacyNote, notification: .valueChanged)
    }

    @objc private func clearHistory() {
        confirm("Clear browsing history?", info: "This removes all visited pages. It can't be undone.",
                ok: "Clear History") { [weak self] in
            HistoryStore.shared.clear()
            self?.note("History cleared.")
        }
    }

    @objc private func clearCookies() {
        confirm("Clear cookies?", info: "You will be signed out of most websites.", ok: "Clear Cookies") { [weak self] in
            BREngine.clearCookies { self?.note("Cookies cleared.") }
        }
    }

    @objc private func clearCache() {
        confirm("Clear cache?", info: "Cached images and files will be removed.", ok: "Clear Cache") { [weak self] in
            BREngine.clearCache { self?.note("Cache cleared.") }
        }
    }

    @objc private func clearAll() {
        confirm("Clear all browsing data?",
                info: "History is cleared now. Cookies, cache and site data are deleted the next time newc starts.",
                ok: "OK") { [weak self] in
            HistoryStore.shared.clear()
            BREngine.scheduleProfileWipeOnNextLaunch()
            self?.note("History cleared. Other browsing data will be removed after you relaunch newc.")
        }
    }

    // MARK: Site permissions

    private func buildPermissions() -> NSView {
        table.onDelete = { [weak self] in self?.removeSelected() }
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel("Site permissions")
        for (id, title, width) in [("site", "Site", 220.0), ("kind", "Permission", 110.0),
                                   ("state", "Setting", 70.0), ("date", "Date", 140.0)] {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = width
            c.minWidth = 50
            table.addTableColumn(c)
        }
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        removeButton = NSButton(title: "Remove", target: self, action: #selector(removeSelected))
        removeButton.setAccessibilityLabel("Remove selected permissions")
        let removeAll = NSButton(title: "Remove All…", target: self, action: #selector(removeAllPermissions))
        let buttons = NSStackView(views: [removeButton, removeAll])
        buttons.spacing = 8
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let v = NSView()
        v.addSubview(scroll)
        v.addSubview(buttons)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: v.topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 12),
            scroll.trailingAnchor.constraint(equalTo: v.trailingAnchor, constant: -12),
            buttons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 10),
            buttons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            buttons.bottomAnchor.constraint(equalTo: v.bottomAnchor, constant: -12),
        ])
        return v
    }

    @objc private func permissionsChanged() { reloadPermissions() }

    private func reloadPermissions() {
        records = PermissionStore.shared.all().sorted {
            ($0.origin, $0.kind) < ($1.origin, $1.kind)
        }
        table.reloadData()
        updateRemoveEnabled()
    }

    private func updateRemoveEnabled() { removeButton?.isEnabled = !table.selectedRowIndexes.isEmpty }
    func tableViewSelectionDidChange(_ notification: Notification) { updateRemoveEnabled() }

    @objc private func removeSelected() {
        let selected = table.selectedRowIndexes.compactMap { $0 < records.count ? records[$0] : nil }
        for r in selected { PermissionStore.shared.remove(origin: r.origin, kind: r.kind) }
    }

    @objc private func removeAllPermissions() {
        guard !records.isEmpty else { return }
        confirm("Remove all site permissions?", info: "Sites will ask again the next time they need access.",
                ok: "Remove All") { PermissionStore.shared.removeAll() }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { records.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, row < records.count else { return nil }
        let r = records[row]
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingMiddle
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        switch id.rawValue {
        case "site": cell.textField?.stringValue = r.origin
        case "kind": cell.textField?.stringValue = r.kind.capitalized
        case "state": cell.textField?.stringValue = r.allowed ? "Allowed" : "Blocked"
        default: cell.textField?.stringValue = Self.dateFormatter.string(from: r.date)
        }
        return cell
    }
}
