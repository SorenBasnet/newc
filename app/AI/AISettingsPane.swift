import AppKit

/// Settings → AI: connect a model (local or hosted). Nothing here contacts a model except
/// the buttons the user presses ("Fetch models", "Test connection", "Send test message", "Sign in").
final class AISettingsPane: NSView, NSTableViewDataSource, NSTableViewDelegate,
                            NSTextFieldDelegate, NSComboBoxDelegate {
    private let store = AIProviderStore.shared
    private let service = AIService.shared
    private let credentials = AICredentialStore.shared
    private let oauth = OAuthSignIn()

    private var selectedID: UUID?
    private var fetchedModels: [UUID: [String]] = [:]
    private var task: Task<Void, Never>?
    private var taskProvider: UUID?
    private var hostPromptActive = false

    // List
    private let table = NSTableView()
    private let addButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let removeButton = NSButton(title: "Remove", target: nil, action: nil)

    // Detail
    private let detail = NSStackView()
    private let placeholder = NSTextField(wrappingLabelWithString: "Add a provider with “Add…” to connect a model.")
    private let nameField = NSTextField()
    private let typeLabel = NSTextField(labelWithString: "")
    private let endpointField = NSTextField()
    private let endpointError = NSTextField(wrappingLabelWithString: "")
    private let modelCombo = NSComboBox()
    private let fetchButton = NSButton(title: "Fetch models", target: nil, action: nil)
    private let authPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var topGrid: NSGridView!

    private let noneLabel = NSTextField(wrappingLabelWithString: "")
    private let keyField = NSSecureTextField()
    private let saveKeyButton = NSButton(title: "Save key", target: nil, action: nil)
    private let removeKeyButton = NSButton(title: "Remove key", target: nil, action: nil)
    private let keyStatus = NSTextField(labelWithString: "")
    private var keyRow: NSStackView!

    private let authorizeField = NSTextField()
    private let tokenField = NSTextField()
    private let clientIDField = NSTextField()
    private let scopesField = NSTextField()
    private let schemeField = NSTextField()
    private let signInButton = NSButton(title: "Sign in", target: nil, action: nil)
    private let signOutButton = NSButton(title: "Sign out", target: nil, action: nil)
    private let oauthStatus = NSTextField(labelWithString: "")
    private let oauthError = NSTextField(wrappingLabelWithString: "")
    private var oauthBox: NSStackView!

    private let useButton = NSButton(title: "Use this model for newc", target: nil, action: nil)
    private let testButton = NSButton(title: "Test connection", target: nil, action: nil)
    private let sendButton = NSButton(title: "Send test message", target: nil, action: nil)
    private let statusLabel = NSTextField(wrappingLabelWithString: "")

    private let small = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: .aiProvidersDidChange, object: nil)
        reload(selecting: store.activeID ?? store.providers.first?.id)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    deinit { task?.cancel() }

    /// Called when the Settings window closes: stop in-flight work and drop typed-but-unsaved key text.
    func windowWillClose() {
        task?.cancel()
        keyField.stringValue = ""
    }

    func refresh() { reload(selecting: selectedID ?? store.providers.first?.id) }

    /// For the toolbar AI menu: save typed edits before it changes the store.
    /// Returns false while the "server changed" question is open, or when a typed edit was
    /// rejected (a store change would reload the fields and silently discard it).
    func commitPendingEdits() -> Bool {
        commitEdits()
        let ok = !hostPromptActive && endpointError.stringValue.isEmpty && oauthError.stringValue.isEmpty
        if !ok && !hostPromptActive {
            setStatus("Fix or undo the change above first, then choose again from the ✨ menu.")
        }
        return ok
    }

    /// Selects a provider from outside (the toolbar AI menu), saving edits to the current one first.
    func select(_ id: UUID) {
        guard id != selectedID, store.provider(id: id) != nil, commitPendingEdits() else { return }
        selectedID = id
        reload(selecting: id)
        setStatus("")
        endpointError.stringValue = ""
        oauthError.stringValue = ""
        keyField.stringValue = ""
    }

    // MARK: Build

    private func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        return l
    }

    private func note(_ s: String, color: NSColor = .secondaryLabelColor) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.textColor = color
        l.font = small
        l.setAccessibilityElement(false)
        return l
    }

    private func build() {
        // Left: list + Add/Remove
        table.headerView = nil
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.setAccessibilityLabel("AI providers")
        let mark = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("active"))
        mark.width = 20; mark.minWidth = 20; mark.maxWidth = 20
        let name = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        name.resizingMask = .autoresizingMask
        table.addTableColumn(mark)
        table.addTableColumn(name)
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.translatesAutoresizingMaskIntoConstraints = false

        addButton.addItem(withTitle: "Add…")
        for p in AIProviderPreset.allCases { addButton.addItem(withTitle: p.displayName) }
        addButton.target = self
        addButton.action = #selector(addPreset(_:))
        addButton.setAccessibilityLabel("Add provider")
        removeButton.target = self
        removeButton.action = #selector(removeSelected)
        removeButton.setAccessibilityLabel("Remove selected provider")
        let listButtons = NSStackView(views: [addButton, removeButton])
        listButtons.spacing = 8
        listButtons.translatesAutoresizingMaskIntoConstraints = false

        // Right: detail
        nameField.delegate = self
        nameField.setAccessibilityLabel("Provider name")
        endpointField.delegate = self
        endpointField.setAccessibilityLabel("Endpoint URL")
        endpointError.textColor = .systemRed
        endpointError.font = small
        endpointError.setAccessibilityElement(false)
        modelCombo.delegate = self
        modelCombo.completes = true
        modelCombo.isEditable = true
        modelCombo.numberOfVisibleItems = 12
        modelCombo.itemHeight = 22            // roomier rows in the drop-down list
        modelCombo.intercellSpacing = NSSize(width: 0, height: 4)
        // Without a minimum the stack view shrinks the field (and its list) to a sliver.
        modelCombo.widthAnchor.constraint(greaterThanOrEqualToConstant: 300).isActive = true
        modelCombo.setAccessibilityLabel("Model")
        fetchButton.target = self
        fetchButton.action = #selector(fetchModels)
        fetchButton.setAccessibilityLabel("Fetch models from the server")
        modelCombo.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let modelRow = NSStackView(views: [modelCombo, fetchButton])
        modelRow.spacing = 8
        for t in ["None", "API key", "OAuth sign-in"] { authPopup.addItem(withTitle: t) }
        authPopup.target = self
        authPopup.action = #selector(authMethodChanged)
        authPopup.setAccessibilityLabel("Authentication method")
        authPopup.setContentHuggingPriority(.required, for: .horizontal)

        topGrid = NSGridView(views: [
            [label("Name:"), nameField],
            [label("Type:"), typeLabel],
            [label("Endpoint:"), endpointField],
            [NSGridCell.emptyContentView, endpointError],
            [label("Model:"), modelRow],
            [label("Sign-in:"), authPopup],
        ])
        topGrid.rowSpacing = 8
        topGrid.columnSpacing = 10
        topGrid.column(at: 0).xPlacement = .trailing
        topGrid.column(at: 1).xPlacement = .fill
        topGrid.row(at: 3).topPadding = -4
        topGrid.cell(for: authPopup)?.xPlacement = .leading

        // Auth: none
        noneLabel.textColor = .secondaryLabelColor

        // Auth: API key
        keyField.placeholderString = "Paste API key"
        keyField.setAccessibilityLabel("API key")
        keyField.target = self
        keyField.action = #selector(saveKey)
        saveKeyButton.target = self
        saveKeyButton.action = #selector(saveKey)
        removeKeyButton.target = self
        removeKeyButton.action = #selector(removeKey)
        keyStatus.setAccessibilityLabel("Key status")
        keyField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let keyButtons = NSStackView(views: [keyField, saveKeyButton, removeKeyButton])
        keyButtons.spacing = 8
        keyRow = NSStackView(views: [keyButtons, keyStatus])
        keyRow.orientation = .vertical
        keyRow.alignment = .leading
        keyRow.spacing = 6
        keyButtons.translatesAutoresizingMaskIntoConstraints = false
        keyButtons.widthAnchor.constraint(equalTo: keyRow.widthAnchor).isActive = true

        // Auth: OAuth
        for (f, ph, lbl) in [(authorizeField, "https://…/authorize", "Authorize URL"), (tokenField, "https://…/token", "Token URL"),
                             (clientIDField, "", "Client ID"), (scopesField, "space separated", "Scopes"),
                             (schemeField, "newc-oauth", "Callback scheme")] {
            f.placeholderString = ph
            f.delegate = self
            f.setAccessibilityLabel(lbl)
        }
        signInButton.target = self
        signInButton.action = #selector(signIn)
        signOutButton.target = self
        signOutButton.action = #selector(signOut)
        oauthError.textColor = .systemRed
        oauthError.font = small
        let oGrid = NSGridView(views: [
            [label("Authorize URL:"), authorizeField], [label("Token URL:"), tokenField],
            [label("Client ID:"), clientIDField], [label("Scopes:"), scopesField],
            [label("Callback scheme:"), schemeField],
        ])
        oGrid.rowSpacing = 6
        oGrid.columnSpacing = 10
        oGrid.column(at: 0).xPlacement = .trailing
        oGrid.column(at: 1).xPlacement = .fill
        let oRow = NSStackView(views: [signInButton, signOutButton, oauthStatus])
        oRow.spacing = 8
        oauthBox = NSStackView(views: [oGrid, oauthError, oRow])
        oauthBox.orientation = .vertical
        oauthBox.alignment = .leading
        oauthBox.spacing = 8
        oGrid.translatesAutoresizingMaskIntoConstraints = false
        oGrid.widthAnchor.constraint(equalTo: oauthBox.widthAnchor).isActive = true

        // Actions
        for (b, a) in [(useButton, #selector(useModel)), (testButton, #selector(testConnection)),
                       (sendButton, #selector(sendTest))] {
            b.target = self
            b.action = a
        }
        let actions = NSStackView(views: [useButton, testButton, sendButton])
        actions.spacing = 8
        statusLabel.isSelectable = true
        statusLabel.setAccessibilityLabel("Status")

        detail.orientation = .vertical
        detail.alignment = .leading
        detail.spacing = 14
        for v in [topGrid!, noneLabel, keyRow!, oauthBox!, actions, statusLabel] { detail.addArrangedSubview(v) }
        for v in [topGrid!, keyRow!, oauthBox!, statusLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            v.widthAnchor.constraint(equalTo: detail.widthAnchor).isActive = true
        }
        detail.translatesAutoresizingMaskIntoConstraints = false
        placeholder.textColor = .secondaryLabelColor
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        let footer = note("Local models keep everything on this Mac. Claude Pro/Max subscriptions can't be used in other apps under Anthropic's terms. Use an API key from the Claude Console instead. newc only contacts the model when you press a button here.")
        footer.translatesAutoresizingMaskIntoConstraints = false

        for v in [scroll, listButtons, detail, placeholder, footer] { addSubview(v) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: topAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            scroll.widthAnchor.constraint(equalToConstant: 190),
            listButtons.topAnchor.constraint(equalTo: scroll.bottomAnchor, constant: 8),
            listButtons.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            listButtons.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -10),
            detail.topAnchor.constraint(equalTo: topAnchor, constant: 14),
            detail.leadingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: 18),
            detail.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            placeholder.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            placeholder.leadingAnchor.constraint(equalTo: detail.leadingAnchor),
            placeholder.trailingAnchor.constraint(equalTo: detail.trailingAnchor),
            footer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            footer.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            footer.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
        ])
    }

    // MARK: Data

    private var providers: [AIProviderConfig] { store.providers }
    private var selected: AIProviderConfig? { selectedID.flatMap { store.provider(id: $0) } }

    @objc private func storeChanged() { reload(selecting: selectedID) }

    private func reload(selecting id: UUID?) {
        table.reloadData()
        if let id, let row = providers.firstIndex(where: { $0.id == id }) {
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            selectedID = id
        } else if let first = providers.first {
            table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
            selectedID = first.id
        } else {
            selectedID = nil
        }
        refreshDetail()
    }

    private func refreshDetail() {
        let p = selected
        detail.isHidden = p == nil
        placeholder.isHidden = p != nil
        removeButton.isEnabled = p != nil && task == nil
        guard let p else { return }
        nameField.stringValue = p.name
        typeLabel.stringValue = p.kind.displayName
        endpointField.stringValue = p.baseURL
        modelCombo.removeAllItems()
        modelCombo.addItems(withObjectValues: fetchedModels[p.id] ?? [])
        modelCombo.stringValue = p.model
        topGrid.row(at: 5).isHidden = !p.isCustom
        switch p.auth {
        case .none: authPopup.selectItem(at: 0)
        case .apiKey: authPopup.selectItem(at: 1)
        case .oauth: authPopup.selectItem(at: 2)
        }
        refreshAuth(p)
        let isActive = store.activeID == p.id
        useButton.title = isActive ? "In use for newc" : "Use this model for newc"
        useButton.isEnabled = !isActive
        setBusy(task != nil)
    }

    private func refreshAuth(_ p: AIProviderConfig) {
        noneLabel.isHidden = true
        keyRow.isHidden = true
        oauthBox.isHidden = true
        switch p.auth {
        case .none:
            noneLabel.isHidden = false
            let local = URL(string: p.baseURL).map(AIEndpointPolicy.isLoopback) ?? false
            noneLabel.stringValue = local ? "No sign-in needed (runs on this Mac)"
                                          : "No sign-in. Requests are sent without credentials."
        case .apiKey:
            keyRow.isHidden = false
            let has = credentials.hasAPIKey(p.id)
            keyStatus.stringValue = has ? "Key saved in Keychain" : "No key saved"
            removeKeyButton.isEnabled = has
        case .oauth(let c):
            oauthBox.isHidden = false
            authorizeField.stringValue = c.authorizeURL
            tokenField.stringValue = c.tokenURL
            clientIDField.stringValue = c.clientID
            scopesField.stringValue = c.scopes.joined(separator: " ")
            schemeField.stringValue = c.callbackScheme
            let has = credentials.hasTokens(p.id)
            oauthStatus.stringValue = has ? "Signed in" : "Not signed in"
            signOutButton.isEnabled = has
        }
    }

    private func setBusy(_ busy: Bool) {
        for b in [fetchButton, testButton, sendButton, saveKeyButton, signInButton, removeButton, addButton] as [NSControl] {
            b.isEnabled = !busy
        }
        removeButton.isEnabled = !busy && selected != nil
    }

    private func setStatus(_ s: String) {
        statusLabel.stringValue = s
        NSAccessibility.post(element: statusLabel, notification: .valueChanged)
    }

    // MARK: Editing

    func controlTextDidEndEditing(_ obj: Notification) { commitEdits() }
    func comboBoxSelectionDidChange(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in self?.commitEdits() }
    }

    private func hostKey(_ raw: String) -> String? {
        guard let u = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)), let h = u.host?.lowercased() else { return nil }
        return "\(h):\(u.port ?? 0)"
    }

    /// Saves the fields to provider `id` (default: the selected one). Bad URLs are rejected inline,
    /// never saved. A host change while a credential is saved asks for confirmation first.
    private func commitEdits(for id: UUID? = nil) {
        guard !hostPromptActive, let id = id ?? selectedID, var p = store.provider(id: id) else { return }
        let original = p
        let isSelected = id == selectedID
        var endpointProblem = "", oauthProblem = ""
        let name = nameField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { p.name = name }
        let ep = endpointField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        do { _ = try AIEndpointPolicy.parse(ep); p.baseURL = ep }
        catch let e as AIError { endpointProblem = "Not saved. " + e.userMessage } catch {}
        p.model = modelCombo.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .oauth = p.auth, !oauthBox.isHidden {
            let a = authorizeField.stringValue.trimmingCharacters(in: .whitespaces)
            let t = tokenField.stringValue.trimmingCharacters(in: .whitespaces)
            let httpsOK = [a, t].allSatisfy { $0.isEmpty || URL(string: $0).flatMap { try? AIEndpointPolicy.checkHTTPS($0) } != nil }
            if httpsOK {
                let scheme = schemeField.stringValue.trimmingCharacters(in: .whitespaces)
                p.auth = .oauth(OAuthConfig(authorizeURL: a, tokenURL: t,
                                            clientID: clientIDField.stringValue.trimmingCharacters(in: .whitespaces),
                                            scopes: scopesField.stringValue.split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init),
                                            callbackScheme: scheme.isEmpty ? "newc-oauth" : scheme))
            } else {
                oauthProblem = "Not saved. Authorize and token URLs must start with https://."
            }
        }
        // Host change with a saved credential: hold back those fields and ask.
        var credentialKind: String?
        switch original.auth {
        case .apiKey where credentials.hasAPIKey(id): credentialKind = "key"
        case .oauth where credentials.hasTokens(id): credentialKind = "sign-in"
        default: break
        }
        if let kind = credentialKind {
            var tokenHostChanged = false
            if case .oauth(let o) = original.auth, case .oauth(let n) = p.auth, let oldHost = hostKey(o.tokenURL) { tokenHostChanged = oldHost != hostKey(n.tokenURL) }
            // A credential saved before any endpoint was set was never sent anywhere: no prompt.
            let oldEndpointHost = hostKey(original.baseURL)
            let endpointHostChanged = oldEndpointHost != nil && oldEndpointHost != hostKey(p.baseURL)
            if endpointHostChanged || tokenHostChanged {
                var held = p
                held.baseURL = original.baseURL
                held.auth = original.auth
                store.update(held)
                askHostChange(id: id, kind: kind, apply: p)
                return
            }
        }
        store.update(p)
        if isSelected {
            endpointError.stringValue = endpointProblem
            oauthError.stringValue = oauthProblem
        }
    }

    private func askHostChange(id: UUID, kind: String, apply p: AIProviderConfig) {
        guard let window else { refreshDetail(); return }
        hostPromptActive = true
        let alert = NSAlert()
        alert.messageText = "Remove the saved \(kind)?"
        alert.informativeText = "The saved \(kind) will be removed because the server changed. This keeps it from being sent to a different server."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove \(kind) and change server")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard let self else { return }
            self.hostPromptActive = false
            if r == .alertFirstButtonReturn {
                self.credentials.deleteAll(for: id)
                self.store.update(p)
                if self.selectedID == id { self.setStatus("The saved \(kind) was removed because the server changed.") }
            }
            self.refreshDetail()
        }
    }

    @objc private func authMethodChanged() {
        guard var p = selected, p.isCustom else { return }
        switch authPopup.indexOfSelectedItem {
        case 1: p.auth = .apiKey
        case 2:
            if case .oauth = p.auth {} else { p.auth = .oauth(OAuthConfig()) }
        default: p.auth = .none
        }
        if p.auth != selected?.auth { credentials.deleteAll(for: p.id) }
        store.update(p)
        refreshDetail()
    }

    // MARK: List actions

    @objc private func addPreset(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem - 1
        sender.selectItem(at: 0)
        guard i >= 0, i < AIProviderPreset.allCases.count else { return }
        add(AIProviderPreset.allCases[i])
    }

    /// Adds a provider from a preset and selects it (Add… popup and the toolbar AI menu).
    func add(_ preset: AIProviderPreset) {
        commitEdits()   // a rejected edit is dropped, as with any switch to another provider
        guard !hostPromptActive else { return }
        let p = preset.makeConfig()
        keyField.stringValue = ""
        selectedID = p.id
        store.add(p)
        setStatus("")
        endpointError.stringValue = ""
        oauthError.stringValue = ""
    }

    @objc private func removeSelected() {
        guard let p = selected, let window else { return }
        let alert = NSAlert()
        alert.messageText = "Remove “\(p.name)”?"
        alert.informativeText = "Its saved key or sign-in is deleted from the Keychain."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn, let self else { return }
            if self.taskProvider == p.id { self.task?.cancel() }
            self.fetchedModels[p.id] = nil
            self.selectedID = nil
            self.store.remove(id: p.id)
            self.setStatus("")
        }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { providers.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, row < providers.count else { return nil }
        let p = providers[row]
        let cell: NSTableCellView
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView {
            cell = reused
        } else {
            cell = NSTableCellView()
            cell.identifier = id
            let tf = NSTextField(labelWithString: "")
            tf.lineBreakMode = .byTruncatingTail
            tf.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(tf)
            cell.textField = tf
            NSLayoutConstraint.activate([
                tf.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                tf.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                tf.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        let active = store.activeID == p.id
        if id.rawValue == "active" {
            cell.textField?.stringValue = active ? "✓" : ""
            cell.textField?.setAccessibilityElement(false)
        } else {
            cell.textField?.stringValue = p.name
            cell.textField?.setAccessibilityLabel(active ? "\(p.name), in use" : p.name)
        }
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        let row = table.selectedRow
        guard row >= 0, row < providers.count, providers[row].id != selectedID else { return }
        let old = selectedID
        selectedID = providers[row].id   // first, so the reload triggered by the commit shows the new one
        commitEdits(for: old)
        setStatus("")
        endpointError.stringValue = ""
        oauthError.stringValue = ""
        keyField.stringValue = ""
        refreshDetail()
    }

    // MARK: Requests (user-triggered only)

    private func run(_ id: UUID, start: String, _ work: @escaping () async throws -> String) {
        guard task == nil else { return }
        commitEdits()
        guard !hostPromptActive else { return }
        setStatus(start)
        taskProvider = id
        task = Task { [weak self] in
            let msg: String
            do { msg = try await work() }
            catch let e as AIError { msg = e.userMessage }
            catch is CancellationError { msg = AIError.cancelled.userMessage }
            catch { msg = error.localizedDescription }
            guard let self else { return }
            self.task = nil
            self.taskProvider = nil
            self.setBusy(false)
            if self.selectedID == id, !Task.isCancelled { self.setStatus(msg) }
        }
        setBusy(true)
    }

    @objc private func fetchModels() {
        commitEdits()
        guard !hostPromptActive else { return }
        guard let p = selected else { return }
        run(p.id, start: "Fetching models…") { [weak self] in
            guard let self else { return "" }
            let models = try await self.service.listModels(p)
            if self.store.provider(id: p.id) != nil { self.fetchedModels[p.id] = models }
            if self.selectedID == p.id {
                let current = self.modelCombo.stringValue
                self.modelCombo.removeAllItems()
                self.modelCombo.addItems(withObjectValues: models)
                self.modelCombo.stringValue = current
            }
            return models.isEmpty ? "The server lists no models." : "Found \(models.count) model\(models.count == 1 ? "" : "s"). Pick one from the Model list."
        }
    }

    @objc private func testConnection() {
        commitEdits()
        guard !hostPromptActive else { return }
        guard let p = selected else { return }
        run(p.id, start: "Testing connection…") { [weak self] in
            guard let self else { return "" }
            return try await self.service.testConnection(p).summary
        }
    }

    @objc private func sendTest() {
        commitEdits()
        guard !hostPromptActive else { return }
        guard let p = selected else { return }
        run(p.id, start: "Sending test message…") { [weak self] in
            guard let self else { return "" }
            return try await self.service.sendTestMessage(p).summary
        }
    }

    @objc private func useModel() {
        commitEdits()
        guard !hostPromptActive else { return }
        guard let p = selected else { return }
        guard !p.model.isEmpty else { setStatus("Choose a model first (use Fetch models)."); return }
        store.setActive(p.id)
        setStatus("newc will use \(p.model) from \(p.name).")
    }

    // MARK: Credentials

    @objc private func saveKey() {
        guard let p = selected else { return }
        let key = keyField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { setStatus("Paste a key first."); return }
        do {
            try credentials.saveAPIKey(key, for: p.id)
            keyField.stringValue = ""
            setStatus("Key saved in Keychain.")
        } catch { setStatus((error as? AIError)?.userMessage ?? error.localizedDescription) }
        refreshAuth(p)
    }

    @objc private func removeKey() {
        guard let p = selected else { return }
        credentials.deleteAPIKey(for: p.id)
        setStatus("Key removed.")
        refreshAuth(p)
    }

    @objc private func signIn() {
        commitEdits()
        guard !hostPromptActive else { return }
        guard let p = selected, case .oauth(let cfg) = p.auth else { return }
        let win = window
        run(p.id, start: "Waiting for sign-in…") { [weak self] in
            guard let self else { return "" }
            let tokens = try await self.oauth.signIn(config: cfg, presenting: win)
            try self.credentials.saveTokens(tokens, for: p.id)
            if let cur = self.selected { self.refreshAuth(cur) }
            return "Signed in."
        }
    }

    @objc private func signOut() {
        guard let p = selected else { return }
        credentials.deleteTokens(for: p.id)
        setStatus("Signed out.")
        refreshAuth(p)
    }
}
