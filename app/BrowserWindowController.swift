import AppKit

/// Single browser window: tab strip, top bar (back/forward/reload-stop/address), progress, pages.
/// Toolbar, address, progress, title and menu validation follow the ACTIVE tab; background
/// tabs only update their own TabItem. All tab views stay in the hierarchy; inactive ones are hidden.
final class BrowserWindowController: NSObject, NSWindowDelegate, NSPopoverDelegate, BRTabDelegate, TabStripDelegate {
    let window: NSWindow
    private var items: [TabItem] = []
    private var activeIndex = -1
    private var active: TabItem? { items.indices.contains(activeIndex) ? items[activeIndex] : nil }
    private let tabStrip = TabStripView(frame: .zero)
    private let backButton = BrowserWindowController.barButton("chevron.left", "Back")
    private let forwardButton = BrowserWindowController.barButton("chevron.right", "Forward")
    private let reloadButton = BrowserWindowController.barButton("arrow.clockwise", "Reload")
    private let addressField = AddressField(frame: .zero)
    private let progress = NSProgressIndicator()
    /// Tab that was active before a background tab was selected just to close it; restored after.
    private var restoreItem: TabItem?
    private var homeURL: URL { Preferences.shared.homepage }
    private let downloadsButton = DownloadsButton()
    private let aiButton = AIModelMenuButton(frame: .zero)
    private var downloadsPopover: NSPopover?
    private var permissionPopover: NSPopover?
    private var shownPermissionId: UInt64?
    private var pageTop: NSLayoutYAxisAnchor { findBar.bottomAnchor }
    private let findBar = FindBar(frame: .zero)
    private var findHeight: NSLayoutConstraint!
    private var findVisible = false
    private let zoomBadge = NSButton()
    // Focus look: slim address row at rest, full chrome revealed over the page on demand.
    private static let slimHeight: CGFloat = 30
    private let slimRow = HoverView(frame: .zero)
    private let quietRow = QuietTabRow(frame: .zero)
    // Same size and position as the strip's buttons, so nothing jumps during the reveal cross-fade.
    private let slimPlus = ChromeIconButton(symbol: "plus", label: "New Tab", toolTip: "New Tab (\u{2318}T)")
    private let slimAI = ChromeIconButton(symbol: "sparkles", label: "New AI Tab", toolTip: "New AI Tab (\u{21E7}\u{2318}A)")
    private let chrome = HoverView(frame: .zero)
    private let pageGuide = NSLayoutGuide()
    private var guideAtRest: NSLayoutConstraint!
    private var guideFull: NSLayoutConstraint!
    /// Target state: true while the chrome is shown or on its way in.
    private var chromeVisible = false
    /// Animated reveal amount, 0 (hidden) ... 1 (shown); drives alpha, slide and the quiet row fade.
    private var chromeProgress: CGFloat = 0
    private var animTimer: Timer?
    private var animLink: AnyObject?   // CADisplayLink on macOS 14+ (synced to the display, 120 Hz on ProMotion)
    private var animFrom: CGFloat = 0
    private var animTarget: CGFloat = 0
    private var animStart: CFTimeInterval = 0
    private var animDuration: TimeInterval = 0
    private var revealTimer: Timer?
    private var suppressReveal = false   // set by a title click until the pointer leaves the row
    private var revealEnteredAt: CFTimeInterval = 0
    private var focusInChrome = false
    private var responderObservation: NSKeyValueObservation?
    private var voiceOverObservation: NSKeyValueObservation?
    private var hideTimer: Timer?
    private static let hideDelay: TimeInterval = 0.35
    private static let flashDuration: TimeInterval = 1.2
    private static let revealIntent: TimeInterval = 0.1      // pointer must stay this long in the row
    private static let revealDwellOnTitle: TimeInterval = 0.5 // longer over a title, so clicking one needs no reveal
    private static let slideDistance: CGFloat = 9
    private var closedTabs: [(url: URL, index: Int)] = []
    private static let maxClosedTabs = 20
    /// Called when the History window should open a URL; set by the app delegate.
    var hasClosedTabs: Bool { !closedTabs.isEmpty }

    /// Smallest remembered window size still worth restoring; anything smaller opens at the default.
    private static let comfortableMin = NSSize(width: 1000, height: 640)

    /// Default window: most of the screen (85% wide, 90% tall, capped at 1600×1100), centred.
    private static func defaultFrame(on screen: NSScreen?) -> NSRect {
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let w = min(1600, max(min(visible.width, comfortableMin.width), floor(visible.width * 0.85)))
        let h = min(1100, max(min(visible.height, comfortableMin.height), floor(visible.height * 0.9)))
        return NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h).integral
    }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "newc"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Theme.chrome
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 480, height: 320)
        let restored = window.setFrameAutosaveName("newc.mainWindow")
            && window.setFrameUsingName("newc.mainWindow")

        buildLayout()
        // Open big enough to browse comfortably: a remembered size is kept unless it is cramped.
        if !restored || window.frame.width < Self.comfortableMin.width || window.frame.height < Self.comfortableMin.height {
            window.setFrame(Self.defaultFrame(on: window.screen ?? NSScreen.main), display: false)
        }
        window.makeKeyAndOrderFront(nil)
        addTab(url: homeURL, focusAddress: false)
        NotificationCenter.default.addObserver(self, selector: #selector(downloadsChanged(_:)),
                                               name: .downloadsDidChange, object: nil)
        updateDownloadsButton()
        NotificationCenter.default.addObserver(self, selector: #selector(syncAIMeaningOffer),
                                               name: .aiProvidersDidChange, object: nil)
        syncAIMeaningOffer()
        NotificationCenter.default.addObserver(self, selector: #selector(prefsChanged),
                                               name: .preferencesDidChange, object: nil)
        updateChromeMode()
    }

    /// The "AI Meaning" context-menu item is offered only while a model is chosen.
    @objc private func syncAIMeaningOffer() {
        let model = AIProviderStore.shared.activeProvider?.model ?? ""
        BREngine.setOffersAIMeaning(!model.isEmpty)
    }

    func tab(_ tab: BRTab, requestsAIMeaningOfText text: String, at point: NSPoint) {
        guard tab === active?.tab else { return }
        AIMeaningPopover.show(word: text, at: point, in: tab.view)
    }

    func tab(_ tab: BRTab, requestsAIExplanationOfText text: String, at point: NSPoint) {
        guard tab === active?.tab else { return }
        AIMeaningPopover.show(word: text, mode: .explanation, at: point, in: tab.view)
    }

    func tab(_ tab: BRTab, requestsAITranslationOfText text: String, at point: NSPoint) {
        guard tab === active?.tab else { return }
        AIMeaningPopover.show(word: text, mode: .translation, at: point, in: tab.view)
    }

    func tab(_ tab: BRTab, requestsAISummaryAt point: NSPoint) {
        guard tab === active?.tab else { return }
        AIMeaningPopover.showSummary(of: tab, at: point)
    }

    private static func barButton(_ symbol: String, _ label: String) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        let b = NSButton(image: image ?? NSImage(), target: nil, action: nil)
        b.bezelStyle = .texturedRounded
        b.isBordered = false
        b.imagePosition = .imageOnly
        b.toolTip = label
        b.setAccessibilityLabel(label)
        b.translatesAutoresizingMaskIntoConstraints = false
        b.widthAnchor.constraint(equalToConstant: 28).isActive = true
        b.heightAnchor.constraint(equalToConstant: 28).isActive = true
        return b
    }

    private func buildLayout() {
        guard let content = window.contentView else { return }
        tabStrip.delegate = self
        tabStrip.translatesAutoresizingMaskIntoConstraints = false
        backButton.target = self; backButton.action = #selector(goBack(_:))
        forwardButton.target = self; forwardButton.action = #selector(goForward(_:))
        reloadButton.target = self; reloadButton.action = #selector(reloadOrStop(_:))
        addressField.onEscapeWhenUnchanged = { [weak self] in self?.active?.focusContent() }
        addressField.onSubmit = { [weak self] text in self?.submit(text) ?? false }
        addressField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        zoomBadge.bezelStyle = .inline
        zoomBadge.controlSize = .small
        zoomBadge.target = self
        zoomBadge.action = #selector(resetZoom(_:))
        zoomBadge.toolTip = "Zoom level. Click to reset to 100%"
        zoomBadge.setAccessibilityLabel("Zoom level, click to reset")
        zoomBadge.isHidden = true
        findBar.isHidden = true
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.onSearch = { [weak self] text in self?.findSearch(text) }
        findBar.onStep = { [weak self] forward in self?.findStep(forward: forward) }
        findBar.onDone = { [weak self] in self?.hideFind() }

        downloadsButton.image = NSImage(systemSymbolName: "arrow.down.circle", accessibilityDescription: "Downloads")
        downloadsButton.isBordered = false
        downloadsButton.imagePosition = .imageOnly
        downloadsButton.toolTip = "Downloads"
        downloadsButton.setAccessibilityLabel("Downloads")
        downloadsButton.target = self
        downloadsButton.action = #selector(showDownloads(_:))
        downloadsButton.isHidden = true
        downloadsButton.translatesAutoresizingMaskIntoConstraints = false
        downloadsButton.widthAnchor.constraint(equalToConstant: 28).isActive = true
        downloadsButton.heightAnchor.constraint(equalToConstant: 28).isActive = true

        let bar = NSStackView(views: [backButton, forwardButton, reloadButton, addressField, zoomBadge, downloadsButton, aiButton])
        bar.orientation = .horizontal
        bar.spacing = 6
        bar.edgeInsets = NSEdgeInsets(top: 6, left: 10, bottom: 6, right: 10)
        bar.translatesAutoresizingMaskIntoConstraints = false

        progress.style = .bar
        progress.isIndeterminate = false
        progress.minValue = 0
        progress.maxValue = 1
        progress.controlSize = .small
        progress.isHidden = true
        progress.setAccessibilityLabel("Page load progress")
        progress.translatesAutoresizingMaskIntoConstraints = false

        // Full chrome (tab strip + toolbar) is an overlay above the page; at rest only the slim
        // row shows and the page starts below it (pageGuide), so revealing never moves the page.
        chrome.translatesAutoresizingMaskIntoConstraints = false
        chrome.fill = Theme.chrome
        chrome.isHidden = true
        applyChrome(progress: 0)
        let hairline = ThemedView(frame: .zero)
        hairline.fill = Theme.raised
        hairline.translatesAutoresizingMaskIntoConstraints = false
        chrome.addSubview(tabStrip)
        chrome.addSubview(bar)
        chrome.addSubview(hairline)

        slimRow.translatesAutoresizingMaskIntoConstraints = false
        quietRow.translatesAutoresizingMaskIntoConstraints = false
        quietRow.onSelect = { [weak self] i in
            guard let self else { return }
            // Clicking a title means "no reveal": cancel the pending dwell and ignore the pointer
            // until it leaves the row.
            self.revealTimer?.invalidate()
            self.revealTimer = nil
            self.suppressReveal = true
            self.select(i, focusPage: true)
        }
        slimRow.addSubview(quietRow)
        slimRow.addSubview(slimPlus)
        slimRow.addSubview(slimAI)
        for (button, action) in [(slimPlus, #selector(slimNewTab)), (slimAI, #selector(slimNewAITab))] {
            button.target = self
            button.action = action
            button.translatesAutoresizingMaskIntoConstraints = false
        }
        slimRow.onEnter = { [weak self] in self?.scheduleReveal() }
        slimRow.onExit = { [weak self] in
            self?.suppressReveal = false
            self?.revealTimer?.invalidate(); self?.revealTimer = nil; self?.scheduleHide()
        }
        chrome.onEnter = { [weak self] in self?.showChrome() }
        chrome.onExit = { [weak self] in self?.scheduleHide() }
        // Keyboard focus anywhere in the chrome (address field, Full Keyboard Access on a button)
        // keeps it up. The field editor's responder changes asynchronously: look one tick later.
        responderObservation = window.observe(\.firstResponder, options: [.new]) { [weak self] _, _ in
            DispatchQueue.main.async { self?.refreshFocusInChrome() }
        }
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            DispatchQueue.main.async { self?.updateChromeMode() }
        }

        content.addLayoutGuide(pageGuide)
        content.addSubview(slimRow)
        content.addSubview(findBar)
        content.addSubview(progress)
        content.addSubview(chrome)   // topmost: overlays page, find bar and progress
        findHeight = findBar.heightAnchor.constraint(equalToConstant: 0)
        guideAtRest = pageGuide.heightAnchor.constraint(equalToConstant: BrowserWindowController.slimHeight)
        guideFull = pageGuide.bottomAnchor.constraint(equalTo: chrome.bottomAnchor)
        guideFull.isActive = false
        NSLayoutConstraint.activate([
            pageGuide.topAnchor.constraint(equalTo: content.topAnchor),
            guideAtRest,
            slimRow.topAnchor.constraint(equalTo: content.topAnchor),
            slimRow.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            slimRow.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            slimRow.heightAnchor.constraint(equalToConstant: BrowserWindowController.slimHeight),
            slimAI.trailingAnchor.constraint(equalTo: slimRow.trailingAnchor, constant: -TabStripView.buttonMargin),
            slimAI.topAnchor.constraint(equalTo: slimRow.topAnchor, constant: floor((TabStripView.height - ChromeIconButton.size) / 2)),
            slimAI.widthAnchor.constraint(equalToConstant: ChromeIconButton.size),
            slimAI.heightAnchor.constraint(equalToConstant: ChromeIconButton.size),
            slimPlus.trailingAnchor.constraint(equalTo: slimAI.leadingAnchor, constant: -TabStripView.buttonGap),
            slimPlus.topAnchor.constraint(equalTo: slimAI.topAnchor),
            slimPlus.widthAnchor.constraint(equalToConstant: ChromeIconButton.size),
            slimPlus.heightAnchor.constraint(equalToConstant: ChromeIconButton.size),
            quietRow.topAnchor.constraint(equalTo: slimRow.topAnchor),
            quietRow.bottomAnchor.constraint(equalTo: slimRow.bottomAnchor),
            quietRow.leadingAnchor.constraint(equalTo: slimRow.leadingAnchor),
            quietRow.trailingAnchor.constraint(equalTo: slimRow.trailingAnchor),
            progress.topAnchor.constraint(equalTo: pageGuide.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
            findBar.topAnchor.constraint(equalTo: progress.bottomAnchor),
            findBar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            findHeight,
            chrome.topAnchor.constraint(equalTo: content.topAnchor),
            chrome.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            chrome.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabStrip.topAnchor.constraint(equalTo: chrome.topAnchor),
            tabStrip.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            tabStrip.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            tabStrip.heightAnchor.constraint(equalToConstant: TabStripView.height),
            bar.topAnchor.constraint(equalTo: tabStrip.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: chrome.bottomAnchor),
            hairline.leadingAnchor.constraint(equalTo: chrome.leadingAnchor),
            hairline.trailingAnchor.constraint(equalTo: chrome.trailingAnchor),
            hairline.bottomAnchor.constraint(equalTo: chrome.bottomAnchor),
            hairline.heightAnchor.constraint(equalToConstant: 1),
        ])
        // No initial first responder: focusing the address bar at launch would hold the Focus
        // chrome open. The page takes focus when the first tab is selected; ⌘L reaches the bar.
    }

    // MARK: Tab management

    /// Adds a tab and selects it. With `focusAddress` (new-tab shortcut) the address bar is
    /// emptied, focused and the page is not focused, so the user can type straight away.
    @discardableResult
    private func addTab(url: URL, focusAddress: Bool, at insertAt: Int? = nil, activate: Bool = true) -> TabItem? {
        guard window.contentView != nil else { return nil }
        return insert(TabItem(tab: BRTab(url: url, delegate: self)), focusAddress: focusAddress, at: insertAt, activate: activate)
    }

    /// Adds an AI tab (native chat, no page, no CEF process) and selects it.
    @discardableResult
    private func addAITab(at insertAt: Int? = nil) -> TabItem? {
        guard window.contentView != nil else { return nil }
        let chat = AIChatViewController()
        let item = TabItem(chat: chat)
        wire(chat, of: item)
        return insert(item, focusAddress: false, at: insertAt, activate: true)
    }

    private func wire(_ chat: AIChatViewController, of item: TabItem) {
        chat.onTitleChange = { [weak self] in self?.refreshChrome() }
        chat.onOpenLink = { [weak self] url in self?.openInNewTab(url) }
        chat.onOpenSettings = { SettingsWindowController.shared.showAI(selecting: nil) }
    }

    /// Puts the item's content view under the chrome, pinned below the slim row/find bar.
    private func installContent(of item: TabItem) {
        guard let content = window.contentView else { return }
        let page = item.contentView
        page.translatesAutoresizingMaskIntoConstraints = false
        page.isHidden = true
        content.addSubview(page, positioned: .below, relativeTo: slimRow)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: pageTop),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        if let tab = item.tab {
            item.zoomObservation = tab.observe(\.zoomPercent) { [weak self, weak item] _, _ in
                guard let self, let item, item === self.active else { return }
                self.refreshChrome()
                self.flashChrome()   // the zoom badge lives in the hidden toolbar: show it briefly
            }
        }
    }

    private func insert(_ item: TabItem, focusAddress: Bool, at insertAt: Int?, activate: Bool) -> TabItem {
        installContent(of: item)
        let hadTabs = !items.isEmpty   // the very first tab (launch) must not flash the chrome
        let pos = min(max(insertAt ?? items.count, 0), items.count)
        items.insert(item, at: pos)
        if activate {
            select(pos, focusPage: !focusAddress)
        } else {
            if pos <= activeIndex { activeIndex += 1 }
            refreshChrome()
        }
        if hadTabs { flashChrome() }
        if focusAddress && activate {
            // New tab starts loading Google; show an empty, focused address bar meanwhile.
            addressField.forceText("")
            showChrome()
            addressField.focusAndSelectAll()
        }
        return item
    }

    /// Navigates `item` to `url`. An AI tab becomes a web tab in place (same index); its chat is discarded.
    private func navigate(_ item: TabItem, to url: URL) {
        if let chat = item.chat {
            chat.teardown()
            chat.view.removeFromSuperview()
            item.chat = nil
            item.favicon = nil
            item.title = ""
            item.isLoading = true
            item.tab = BRTab(url: url, delegate: self)
            installContent(of: item)
            item.contentView.isHidden = item !== active
            refreshChrome(resetAddress: true)
            item.focusContent()
            return
        }
        clearCrash(item)
        item.tab?.navigate(to: url)
        item.tab?.focus()
    }

    private func select(_ index: Int, focusPage: Bool, keepRestore: Bool = false) {
        guard items.indices.contains(index) else { return }
        if !keepRestore { restoreItem = nil }   // any other selection is the user's choice
        if index != activeIndex { items.forEach { $0.lastPopupChild = nil } }   // end popup ordering chains
        if findVisible && index != activeIndex { hideFind(refocus: false) }   // find state is per-tab: end it
        if index != activeIndex { closePermissionPopover(); AIMeaningPopover.closeCurrent() }   // prompts belong to their tab; queued ones stay
        activeIndex = index
        for (i, item) in items.enumerated() {
            item.contentView.isHidden = i != index
            item.crashView?.isHidden = i != index
        }
        refreshChrome(resetAddress: true)
        if focusPage { items[index].focusContent() }
        showNextPermissionPrompt()
    }

    private func index(of tab: BRTab) -> Int? { items.firstIndex { $0.tab === tab } }

    /// `automatic`: closed by us (finished download-only tab): no prompt, not "recently closed".
    private func closeTab(at index: Int, automatic: Bool = false) {
        guard items.indices.contains(index) else { return }
        let item = items[index]   // indices can go stale during the modal alert below: hold the item
        let others = items.filter { $0 !== item && !$0.isClosing }
        if others.isEmpty {
            // Closing the last live tab closes the window, which in this app quits
            // (the app delegate asks about running downloads).
            NSApp.terminate(nil)
            return
        }
        if !automatic {
            let running = item.tab.map { DownloadManager.shared.activeDownloads(for: $0) } ?? []
            if !running.isEmpty {
                let alert = NSAlert()
                alert.alertStyle = .warning
                alert.messageText = running.count == 1
                    ? "This tab has 1 download in progress."
                    : "This tab has \(running.count) downloads in progress."
                alert.informativeText = "Close it and cancel them?"
                alert.addButton(withTitle: "Close and Cancel")
                alert.addButton(withTitle: "Keep Tab")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                running.forEach { BREngine.cancelDownload($0.downloadId) }
            }
        }
        // Re-validate: the tab may have closed or the tab set changed while the alert was up.
        guard let index = items.firstIndex(where: { $0 === item }), !item.isClosing else { return }
        if !items.contains(where: { $0 !== item && !$0.isClosing }) {
            NSApp.terminate(nil)
            return
        }
        if item.tab == nil {
            // AI tab: no page, no beforeunload. Remove it without selecting it first, so the
            // active tab's find bar and popovers are not disturbed.
            item.isClosing = true
            item.userClosed = !automatic
            removeItem(at: index)
            return
        }
        // Show the tab first so a beforeunload sheet appears over the right page.
        if index != activeIndex {
            let previous = (active?.isClosing ?? false) ? restoreItem : active
            select(index, focusPage: false)
            restoreItem = previous
        }
        items[index].isClosing = true
        items[index].userClosed = !automatic
        items[index].tab?.close()   // removed in tabDidClose (a "Stay" keeps it)
        refreshChrome()
    }

    /// Re-syncs everything that follows the active tab.
    private func refreshChrome(resetAddress: Bool = false) {
        tabStrip.update(items: items, selected: activeIndex)
        quietRow.update(items.enumerated().map { i, t in
            QuietTab(title: t.displayTitle, favicon: t.favicon, selected: i == activeIndex, crashed: t.isCrashed)
        })
        guard let item = active else { return }
        window.title = item.displayTitle
        if resetAddress { addressField.forceText(item.url?.absoluteString ?? "") }
        backButton.isEnabled = item.tab?.canGoBack ?? false
        forwardButton.isEnabled = item.tab?.canGoForward ?? false
        reloadButton.isEnabled = !item.isAI
        let symbol = item.isLoading ? "xmark" : "arrow.clockwise"
        let label = item.isLoading ? "Stop" : "Reload"
        reloadButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        reloadButton.toolTip = label
        reloadButton.setAccessibilityLabel(label)
        progress.doubleValue = item.progress
        progress.isHidden = !item.isLoading
        let zoom = Int((item.tab?.zoomPercent ?? 100).rounded())
        zoomBadge.isHidden = zoom == 100
        zoomBadge.title = "\(zoom)%"
    }

    // MARK: Actions (menu items go through AppDelegate)

    @objc func goBack(_ sender: Any?) { active.map(clearCrash); active?.tab?.goBack() }
    @objc func goForward(_ sender: Any?) { active.map(clearCrash); active?.tab?.goForward() }
    @objc func toggleDevTools(_ sender: Any?) {
        guard let tab = active?.tab else { return }
        if tab.hasDevTools { tab.closeDevTools() } else { tab.showDevTools() }
    }
    @objc func reload(_ sender: Any?) { active?.tab?.reload() }
    @objc func stop(_ sender: Any?) { active?.tab?.stopLoading() }
    @objc func reloadOrStop(_ sender: Any?) { (active?.isLoading ?? false) ? stop(sender) : reload(sender) }
    @objc func focusAddress(_ sender: Any?) {
        window.makeKeyAndOrderFront(nil)
        showChrome()   // a hidden field cannot take focus
        addressField.focusAndSelectAll()
    }
    @objc func newTab(_ sender: Any?) { if !isRepeatingKey { addTab(url: homeURL, focusAddress: true) } }
    @objc func newAITab(_ sender: Any?) { if !isRepeatingKey { addAITab() } }
    @objc func closeActiveTab(_ sender: Any?) { if !isRepeatingKey { closeTab(at: activeIndex) } }
    @objc func showNextTab(_ sender: Any?) { cycle(by: 1) }
    @objc func showPreviousTab(_ sender: Any?) { cycle(by: -1) }
    private func cycle(by step: Int) {
        let n = items.count
        guard n > 1 else { return }
        for k in 1..<n {
            let i = ((activeIndex + step * k) % n + n) % n
            if !items[i].isClosing { select(i, focusPage: true); return }
        }
    }
    /// 1...8 select that tab, 9 selects the last tab. Tabs being closed are skipped.
    func selectTab(number: Int) {
        guard !items.isEmpty, number >= 1 else { return }
        if number >= 9 {
            if let i = items.lastIndex(where: { !$0.isClosing }) { select(i, focusPage: true) }
        } else if number <= items.count, !items[number - 1].isClosing {
            select(number - 1, focusPage: true)
        }
    }

    /// Ignores key autorepeat from menu shortcuts (holding Cmd-W would close many tabs).
    private var isRepeatingKey: Bool {
        guard let e = NSApp.currentEvent, e.type == .keyDown else { return false }
        return e.isARepeat
    }

    // MARK: History / recently closed

    func openInNewTab(_ url: URL) {
        addTab(url: url, focusAddress: false, at: (activeIndex >= 0 ? activeIndex + 1 : items.count))
    }

    func openInCurrentTab(_ url: URL) {
        guard let item = active else { openInNewTab(url); return }
        navigate(item, to: url)
    }

    @objc func reopenClosedTab(_ sender: Any?) {
        if isRepeatingKey { return }
        guard let last = closedTabs.popLast() else { return }
        addTab(url: last.url, focusAddress: false, at: last.index)
    }

    func clearClosedTabs() { closedTabs.removeAll() }

    // MARK: Find in page
    // Done/Esc hides the bar and ends the search but leaves the active match selected
    // on the page (stopFinding(clearSelection: false), Safari-like).

    var findIsVisible: Bool { findVisible }

    @objc func showFind(_ sender: Any?) {
        guard active?.tab != nil else { return }
        findVisible = true
        findBar.isHidden = false
        findHeight.constant = FindBar.height
        updateChromeMode()
        findBar.focusField()
        if !findBar.text.isEmpty { findSearch(findBar.text) }
    }

    func hideFind(refocus: Bool = true) {
        guard findVisible else { return }
        active?.tab?.stopFinding(false)
        hideFindUI()
        if refocus { active?.focusContent() }
    }

    /// Hides the bar without talking to any tab (e.g. its tab is already gone).
    private func hideFindUI() {
        findVisible = false
        findBar.clearResult()
        findBar.isHidden = true
        findHeight.constant = 0
        updateChromeMode()
    }

    private func findSearch(_ text: String) {
        guard let tab = active?.tab else { return }
        if text.isEmpty {
            tab.stopFinding(true)
            findBar.clearResult()
        } else {
            tab.findText(text, forward: true, matchCase: false, findNext: false)
        }
    }

    private func findStep(forward: Bool) {
        guard let tab = active?.tab, !findBar.text.isEmpty else { return }
        tab.findText(findBar.text, forward: forward, matchCase: false, findNext: true)
    }

    /// Find Next / Previous menu items (⌘G / ⌘⇧G).
    func findNext(forward: Bool) {
        if !findVisible { showFind(nil); return }
        findStep(forward: forward)
    }

    // MARK: Zoom

    @objc func zoomIn(_ sender: Any?) { active?.tab?.zoomIn() }
    @objc func zoomOut(_ sender: Any?) { active?.tab?.zoomOut() }
    @objc func resetZoom(_ sender: Any?) { active?.tab?.resetZoom() }

    var tabCount: Int { items.count }
    var canGoBack: Bool { active?.tab?.canGoBack ?? false }
    var canGoForward: Bool { active?.tab?.canGoForward ?? false }
    var pageIsLoading: Bool { active?.isLoading ?? false }
    var hasTab: Bool { active != nil }
    /// True when the active tab is a web page (AI tabs have no navigation, find, zoom or DevTools).
    var hasWebTab: Bool { active?.tab != nil }

    private func submit(_ text: String) -> Bool {
        guard let url = AddressNormalizer.url(from: text), let item = active else { return false }
        addressField.stringValue = url.absoluteString
        navigate(item, to: url)
        return true
    }

    // MARK: TabStripDelegate

    func tabStrip(_ strip: TabStripView, didSelect index: Int) { select(index, focusPage: true) }
    func tabStrip(_ strip: TabStripView, didClose index: Int) { closeTab(at: index) }
    func tabStripDidRequestNewTab(_ strip: TabStripView) { newTab(nil) }
    func tabStripDidRequestNewAITab(_ strip: TabStripView) { newAITab(nil) }

    /// Clicks on the resting-row buttons just act (no hover-reveal dwell afterwards).
    @objc private func slimNewTab() { suppressRevealUntilExit(); newTab(nil) }
    @objc private func slimNewAITab() { suppressRevealUntilExit(); newAITab(nil) }
    private func suppressRevealUntilExit() {
        revealTimer?.invalidate()
        revealTimer = nil
        suppressReveal = true
    }

    // MARK: Window

    // MARK: Focus chrome (reveal / hide)

    private var alwaysShowToolbar: Bool { Preferences.shared.alwaysShowToolbar }
    /// Chrome stays up while any of these holds; otherwise it hides after the pointer leaves.
    private var chromeForced: Bool {
        alwaysShowToolbar || findVisible || focusInChrome || NSWorkspace.shared.isVoiceOverEnabled
            || permissionPopover != nil || downloadsPopover?.isShown == true
    }

    private func refreshFocusInChrome() {
        var view = window.firstResponder as? NSView
        if view == nil, let text = window.firstResponder as? NSText { view = text.delegate as? NSView }
        let inChrome = view?.isDescendant(of: chrome) ?? false
        guard inChrome != focusInChrome else { return }
        focusInChrome = inChrome
        updateChromeMode()
    }

    @objc private func prefsChanged() { updateChromeMode() }

    /// Re-evaluates layout (overlay vs. page pushed down) and visibility after any trigger changed.
    private func updateChromeMode() {
        // Always-visible chrome and the find bar (which sits under the chrome) push the page down;
        // only the transient hover/address reveal overlays it.
        let pushed = alwaysShowToolbar || findVisible
        NSLayoutConstraint.deactivate(pushed ? [guideAtRest] : [guideFull])
        NSLayoutConstraint.activate(pushed ? [guideFull] : [guideAtRest])
        slimRow.isHidden = alwaysShowToolbar
        if chromeForced { showChrome() } else if chromeVisible { scheduleHide() }
    }

    private func showChrome() {
        hideTimer?.invalidate()
        hideTimer = nil
        revealTimer?.invalidate()
        revealTimer = nil
        guard !chromeVisible else { return }
        chromeVisible = true
        chrome.isHidden = false
        animateChrome(to: 1)
    }

    /// Hover reveal with intent: the pointer must stay in the row (longer over a title).
    private func scheduleReveal() {
        guard !suppressReveal else { return }
        guard !chromeVisible else { showChrome(); return }
        revealTimer?.invalidate()
        revealEnteredAt = CACurrentMediaTime()
        revealTimer = Timer.scheduledTimer(withTimeInterval: BrowserWindowController.revealIntent, repeats: false) { [weak self] _ in
            self?.revealTimerFired()
        }
    }

    private func revealTimerFired() {
        revealTimer = nil
        guard !chromeVisible, pointerInChromeRegion() else { return }
        let overTitle = quietRow.isOverItem(windowPoint: window.mouseLocationOutsideOfEventStream)
        let waited = CACurrentMediaTime() - revealEnteredAt
        if overTitle, waited < BrowserWindowController.revealDwellOnTitle {
            revealTimer = Timer.scheduledTimer(withTimeInterval: BrowserWindowController.revealDwellOnTitle - waited,
                                               repeats: false) { [weak self] _ in self?.revealTimerFired() }
            return
        }
        showChrome()
    }

    private func scheduleHide(after delay: TimeInterval = BrowserWindowController.hideDelay) {
        hideTimer?.invalidate()
        hideTimer = nil
        guard chromeVisible, !chromeForced else { return }
        hideTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.hideTimerFired()
        }
    }

    /// Brief reveal (tab opened/closed, zoom changed); hides again like a hover reveal.
    private func flashChrome() {
        showChrome()
        scheduleHide(after: BrowserWindowController.flashDuration)
    }

    private func hideTimerFired() {
        hideTimer = nil
        guard chromeVisible, !chromeForced else { return }
        // Tracking events can be missed (view occlusion, window changes): trust the pointer position.
        if pointerInChromeRegion() { scheduleHide(); return }
        chromeVisible = false
        animateChrome(to: 0)
    }

    private func pointerInChromeRegion() -> Bool {
        guard let content = window.contentView, window.isKeyWindow else { return false }
        let p = content.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let height = chromeVisible ? chrome.frame.height : BrowserWindowController.slimHeight
        return content.bounds.contains(p) && p.y >= content.bounds.height - height
    }

    /// Applies one reveal amount: fade + slide of the overlay, inverse fade of the quiet row.
    /// The slide is a layer transform (hit-testing and layout never move), so the page is untouched.
    private func applyChrome(progress p: CGFloat) {
        chromeProgress = p
        chrome.alphaValue = p
        slimRow.alphaValue = 1 - p
        quietRow.isHidden = p >= 1   // keep slimRow itself (hover tracking); hide the duplicate tab list from VoiceOver
        chrome.layer?.transform = CATransform3DMakeTranslation(0, BrowserWindowController.slideDistance * (1 - p), 0)
    }

    /// Frame-driven animation from the CURRENT amount, so a reversal mid-way is continuous and
    /// a stale completion can never hide a re-shown chrome (state is the single target).
    private func animateChrome(to target: CGFloat) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            stopChromeTicker()
            animTarget = target
            applyChrome(progress: target)
            if target == 0 { chrome.isHidden = true }
            return
        }
        if animTarget == target, chromeTickerRunning || chromeProgress == target { return }
        animTarget = target
        animFrom = chromeProgress
        animStart = CACurrentMediaTime()
        animDuration = (target > animFrom ? 0.18 : 0.2) * Double(abs(target - animFrom))
        stopChromeTicker()
        if animDuration <= 0 { finishChromeAnimation(); return }
        if #available(macOS 14.0, *) {
            let link = chrome.displayLink(target: self, selector: #selector(chromeLinkFired(_:)))
            link.add(to: .main, forMode: .common)
            animLink = link
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] t in
                guard let self else { t.invalidate(); return }
                self.stepChromeAnimation()
            }
            RunLoop.main.add(timer, forMode: .common)
            animTimer = timer
        }
    }

    @objc private func chromeLinkFired(_ link: AnyObject) { stepChromeAnimation() }

    private var chromeTickerRunning: Bool { animTimer != nil || animLink != nil }

    private func stopChromeTicker() {
        animTimer?.invalidate(); animTimer = nil
        if #available(macOS 14.0, *) { (animLink as? CADisplayLink)?.invalidate() }
        animLink = nil
    }

    private func stepChromeAnimation() {
        let t = min(1, (CACurrentMediaTime() - animStart) / animDuration)
        // Ease-out when appearing; ease-in-out when leaving (starts gently, settles without a hard stop).
        let eased = animTarget > animFrom ? 1 - pow(1 - t, 3)
            : (t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2)
        applyChrome(progress: animFrom + (animTarget - animFrom) * CGFloat(eased))
        if t >= 1 { finishChromeAnimation() }
    }

    private func finishChromeAnimation() {
        stopChromeTicker()
        applyChrome(progress: animTarget)
        if animTarget == 0 && !chromeVisible { chrome.isHidden = true }
    }

    func popoverDidClose(_ notification: Notification) { updateChromeMode() }

    func windowDidFailToEnterFullScreen(_ window: NSWindow) { tabStrip.leadingInset = 78 }
    func windowDidFailToExitFullScreen(_ window: NSWindow) { tabStrip.leadingInset = 8 }
    func windowWillEnterFullScreen(_ notification: Notification) { tabStrip.leadingInset = 8 }
    func windowDidExitFullScreen(_ notification: Notification) { tabStrip.leadingInset = 78 }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        AIMeaningPopover.closeCurrent()
        // Closing the window quits, whatever the tab count. The bridge closes every tab.
        NSApp.terminate(nil)
        return false
    }

    // MARK: BRTabDelegate

    func tab(_ tab: BRTab, didChangeTitle title: String) {
        guard let i = index(of: tab) else { return }
        items[i].title = title
        if let url = items[i].url { HistoryStore.shared.updateTitle(url: url, title: title) }
        refreshChrome()
    }

    func tab(_ tab: BRTab, didChangeURL url: URL) {
        guard let i = index(of: tab) else { return }
        items[i].url = url
        dismissPermissions(of: i, notMatching: url)
        if items[i].lastHistoryURL != url {
            items[i].lastHistoryURL = url
            items[i].lastPopupChild = nil   // opener navigated: new popup chain
            HistoryStore.shared.record(url: url, title: "")
        }
        if i == activeIndex { addressField.setCurrent(url.absoluteString) }
        refreshChrome()
    }

    func tab(_ tab: BRTab, didChangeFavicon favicon: NSImage?) {
        guard let i = index(of: tab) else { return }
        items[i].favicon = favicon
        refreshChrome()
    }

    func tab(_ tab: BRTab, didChangeLoadProgress progressValue: Double) {
        guard let i = index(of: tab) else { return }
        items[i].progress = progressValue
        if i == activeIndex { progress.doubleValue = progressValue }
    }

    func tab(_ tab: BRTab, didChangeLoadingState isLoading: Bool) {
        guard let i = index(of: tab) else { return }
        items[i].isLoading = isLoading
        if isLoading { clearCrash(items[i]) }
        if isLoading { items[i].progress = tab.loadProgress }
        refreshChrome()
    }

    func tab(_ tab: BRTab, renderProcessTerminated status: BRTerminationStatus) {
        guard let i = index(of: tab), let content = window.contentView else { return }
        AIMeaningPopover.closeCurrent()
        let item = items[i]
        item.crashView?.removeFromSuperview()
        let view = CrashView(status: status) { [weak self, weak item] in
            guard let self, let item else { return }
            self.clearCrash(item)
            item.tab?.reload()
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = i != activeIndex
        let page = tab.view
        content.addSubview(view, positioned: .above, relativeTo: page)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: page.topAnchor),
            view.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            view.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            view.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        item.crashStatus = status
        item.crashView = view
        if i == activeIndex { hideFindUI(); closePermissionPopover(); AIMeaningPopover.closeCurrent() }
        refreshChrome()
    }

    /// Removes the crash overlay (next load started or the user navigated).
    private func clearCrash(_ item: TabItem) {
        guard item.isCrashed else { return }
        item.crashView?.removeFromSuperview()
        item.crashView = nil
        item.crashStatus = nil
        if item === active, window.firstResponder == nil || window.firstResponder === window { item.focusContent() }
        refreshChrome()
    }

    func tabDidClose(_ tab: BRTab) {
        guard let i = index(of: tab) else { return }
        removeItem(at: i)
    }

    /// Drops the tab at `i` (a web tab the engine finished closing, or an AI tab) and picks the next one.
    private func removeItem(at i: Int) {
        guard items.indices.contains(i) else { return }
        items[i].crashView?.removeFromSuperview()
        if i == activeIndex { hideFindUI(); closePermissionPopover(); AIMeaningPopover.closeCurrent() }   // find state belonged to the tab that is going away
        items[i].chat?.teardown()
        items[i].contentView.removeFromSuperview()
        let removed = items.remove(at: i)
        if restoreItem === removed { restoreItem = nil }
        // Recently closed: only tabs the user closed (not the quit teardown), and not the last one.
        if removed.userClosed, !items.isEmpty, let u = removed.url, HistoryStore.shouldRecord(u) {
            closedTabs.append((u, i))
            if closedTabs.count > BrowserWindowController.maxClosedTabs { closedTabs.removeFirst() }
        }
        if items.isEmpty {
            HistoryStore.shared.flush()
            activeIndex = -1
            tabStrip.update(items: items, selected: -1)
            NSApp.terminate(nil)   // idempotent; also fine during quit
            return
        }
        if removed.userClosed { flashChrome() }   // briefly show the strip (not on quit / download-tab cleanup)
        if i == activeIndex {
            if let r = restoreItem, let ri = items.firstIndex(where: { $0 === r }), !r.isClosing {
                select(ri, focusPage: true)   // background tab closed: keep the user's tab
                return
            }
            // Prefer the right neighbour (now at i), else the left; never a tab that is closing.
            let candidates = Array(i..<items.count) + Array((0..<i).reversed())
            if let next = candidates.first(where: { !items[$0].isClosing }) {
                select(next, focusPage: true)
            } else {
                activeIndex = -1
                refreshChrome()
            }
        } else {
            if i < activeIndex { activeIndex -= 1 }
            refreshChrome()
        }
    }

    func tab(_ tab: BRTab, requestsNewTabWith url: URL, inBackground background: Bool) {
        guard let oi = index(of: tab) else {
            addTab(url: url, focusAddress: false, activate: !background)
            return
        }
        let opener = items[oi]
        // Chrome-like: several popups from one opener stay in click order.
        var at = oi + 1
        if let child = opener.lastPopupChild, let ci = items.firstIndex(where: { $0 === child }), ci > oi { at = ci + 1 }
        let created = addTab(url: url, focusAddress: false, at: at, activate: !background)
        opener.lastPopupChild = created   // set after addTab: selecting the new tab resets chains
    }

    func tab(_ tab: BRTab, didUpdateFindResults matchCount: Int, activeMatch: Int, finalUpdate: Bool) {
        guard findVisible, tab === active?.tab else { return }
        findBar.setResult(current: activeMatch, total: matchCount)
    }

    // MARK: Permissions

    func tab(_ tab: BRTab, requestsPermission kinds: BRPermissionKind, origin: String,
             requestId: UInt64, decide: @escaping (BRPermissionDecision) -> Void) {
        if let allowed = PermissionStore.shared.decision(origin: origin, kinds: kinds) {
            decide(allowed ? .allow : .deny)
            return
        }
        guard let i = index(of: tab) else { decide(.dismiss); return }
        items[i].pendingPermissions.append(PendingPermission(requestId: requestId, kinds: kinds, origin: origin, decide: decide))
        if i == activeIndex { showNextPermissionPrompt() }
    }

    func tab(_ tab: BRTab, permissionRequestCancelled requestId: UInt64) {
        guard let i = index(of: tab) else { return }
        items[i].pendingPermissions.removeAll { $0.requestId == requestId }
        if i == activeIndex, shownPermissionId == requestId {
            closePermissionPopover()
            showNextPermissionPrompt()
        }
    }

    private static func originKey(_ s: String) -> String {
        guard let u = URL(string: s), let scheme = u.scheme?.lowercased(), let host = u.host?.lowercased() else {
            return s.lowercased()
        }
        return "\(scheme)://\(host)" + (u.port.map { ":\($0)" } ?? "")
    }

    /// Media prompts get no dismiss callback from the engine, so a navigation to another
    /// origin answers that tab's pending prompts with .dismiss.
    private func dismissPermissions(of i: Int, notMatching url: URL) {
        let now = BrowserWindowController.originKey(url.absoluteString)
        let stale = items[i].pendingPermissions.filter { BrowserWindowController.originKey($0.origin) != now }
        guard !stale.isEmpty else { return }
        let ids = Set(stale.map { $0.requestId })
        items[i].pendingPermissions.removeAll { ids.contains($0.requestId) }
        let showing = i == activeIndex && shownPermissionId.map(ids.contains) == true
        if showing { closePermissionPopover() }
        stale.forEach { $0.decide(.dismiss) }
        if showing { showNextPermissionPrompt() }
    }

    private func closePermissionPopover() {
        permissionPopover?.close()
        permissionPopover = nil
        shownPermissionId = nil
        updateChromeMode()
    }

    /// Shows the oldest queued request of the ACTIVE tab, anchored under the address bar.
    private func showNextPermissionPrompt() {
        guard permissionPopover == nil, window.isVisible, let item = active,
              let request = item.pendingPermissions.first else { return }
        let vc = PermissionPromptViewController(
            message: PermissionPrompt.message(origin: request.origin, kinds: request.kinds),
            canRemember: request.kinds != .other
        ) { [weak self, weak item] decision, remember in
            guard let self else { return }
            item?.pendingPermissions.removeAll { $0.requestId == request.requestId }
            self.closePermissionPopover()
            if remember && decision != .dismiss {
                PermissionStore.shared.set(origin: request.origin, kinds: request.kinds, allowed: decision == .allow)
            }
            request.decide(decision)
            self.showNextPermissionPrompt()
        }
        let popover = NSPopover()
        popover.behavior = .applicationDefined   // stays until answered or the tab changes
        popover.contentViewController = vc
        showChrome()
        popover.show(relativeTo: addressField.bounds, of: addressField, preferredEdge: .maxY)
        permissionPopover = popover
        shownPermissionId = request.requestId
    }

    // MARK: Downloads

    @objc func showDownloads(_ sender: Any?) {
        if let p = downloadsPopover, p.isShown { p.close(); return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = DownloadsViewController()
        let anchor: NSView = downloadsButton.isHidden ? addressField : downloadsButton
        showChrome()
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        downloadsPopover = popover
    }

    @objc private func downloadsChanged(_ note: Notification) {
        updateDownloadsButton()
        // A tab that never committed a page and only started a download closes when it finishes.
        guard let info = note.object as? BRDownloadInfo,
              [.complete, .canceled, .interrupted].contains(info.state),
              let tab = info.tab, let i = index(of: tab), items[i].url == nil,
              !items[i].isClosing, items.count > 1 else { return }
        closeTab(at: i, automatic: true)
    }

    private func updateDownloadsButton() {
        let manager = DownloadManager.shared
        downloadsButton.isHidden = manager.visibleDownloads.isEmpty
        downloadsButton.ringProgress = manager.aggregateProgress
    }

    func tabDidCancelClose(_ tab: BRTab) {
        guard let i = index(of: tab) else { return }
        items[i].isClosing = false
        items[i].userClosed = false
        if i == activeIndex, let r = restoreItem, let ri = items.firstIndex(where: { $0 === r }), !r.isClosing {
            select(ri, focusPage: true)
        } else {
            refreshChrome()
        }
    }

    /// Reserved browser shortcuts are handled before the page sees them; everything else
    /// (Cmd-C/V/F ...) returns false so pages keep it.
    func tab(_ tab: BRTab, shouldHandleKeyEquivalent event: NSEvent) -> Bool {
        // Only key-downs carry characters; e.g. a lone ⌘ press is .flagsChanged and
        // charactersIgnoringModifiers would raise an exception on it.
        guard event.type == .keyDown else { return false }
        let mods = event.modifierFlags.intersection([.command, .shift, .control, .option])
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        // Reserved shortcuts are swallowed; autorepeat does nothing.
        func run(_ action: () -> Void) -> Bool { if !event.isARepeat { action() }; return true }
        // ANSI key codes for 1...9 (layout independent, so AZERTY works).
        let digitCodes: [UInt16: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
        if mods == .command {
            if let n = digitCodes[event.keyCode] { return run { selectTab(number: n) } }
            // Zoom: by key code (=, -, 0); repeat is allowed so holding the key keeps zooming.
            switch event.keyCode {
            case 24: zoomIn(nil); return true
            case 27: zoomOut(nil); return true
            case 29: if !event.isARepeat { resetZoom(nil) }; return true
            default: break
            }
            switch chars {
            case "t": return run { newTab(nil) }
            case "w": return run { closeActiveTab(nil) }
            case "q": return run { NSApp.terminate(nil) }
            case "l": return run { focusAddress(nil) }
            case "y": return run { (NSApp.delegate as? AppDelegate)?.showHistory(nil) }
            default: return false
            }
        }
        if mods == [.command, .shift] {
            if chars == "t" { return run { reopenClosedTab(nil) } }
            if chars == "a" { return run { newAITab(nil) } }
            if chars == "l" { return run { Preferences.shared.alwaysShowToolbar.toggle() } }
            if event.keyCode == 24 { zoomIn(nil); return true }   // ⌘+
            switch event.keyCode {
            case 30: return run { showNextTab(nil) }       // ]
            case 33: return run { showPreviousTab(nil) }   // [
            default: return false
            }
        }
        if mods == [.command, .option], chars == "i" {
            return run { toggleDevTools(nil) }
        }
        if event.keyCode == 48 {                           // Tab
            if mods == .control { return run { showNextTab(nil) } }
            if mods == [.control, .shift] { return run { showPreviousTab(nil) } }
        }
        return false
    }
}
