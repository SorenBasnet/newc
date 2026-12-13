import AppKit

/// Single browser window: tab strip, top bar (back/forward/reload-stop/address), progress, pages.
/// Toolbar, address, progress, title and menu validation follow the ACTIVE tab; background
/// tabs only update their own TabItem. All tab views stay in the hierarchy; inactive ones are hidden.
final class BrowserWindowController: NSObject, NSWindowDelegate, BRTabDelegate, TabStripDelegate {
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
    private let homeURL = URL(string: "https://www.google.com")!
    private var pageTop: NSLayoutYAxisAnchor { progress.bottomAnchor }

    override init() {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "newc"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 480, height: 320)
        window.setFrameAutosaveName("newc.mainWindow")

        buildLayout()
        window.center()
        window.makeKeyAndOrderFront(nil)
        addTab(url: homeURL, focusAddress: false)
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
        addressField.onSubmit = { [weak self] text in self?.submit(text) ?? false }
        addressField.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let bar = NSStackView(views: [backButton, forwardButton, reloadButton, addressField])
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

        content.addSubview(tabStrip)
        content.addSubview(bar)
        content.addSubview(progress)
        NSLayoutConstraint.activate([
            tabStrip.topAnchor.constraint(equalTo: content.topAnchor),
            tabStrip.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            tabStrip.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            tabStrip.heightAnchor.constraint(equalToConstant: TabStripView.height),
            bar.topAnchor.constraint(equalTo: tabStrip.bottomAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.topAnchor.constraint(equalTo: bar.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
        ])
        window.initialFirstResponder = addressField
    }

    // MARK: Tab management

    /// Adds a tab and selects it. With `focusAddress` (new-tab shortcut) the address bar is
    /// emptied, focused and the page is not focused, so the user can type straight away.
    @discardableResult
    private func addTab(url: URL, focusAddress: Bool) -> TabItem? {
        guard let content = window.contentView else { return nil }
        let item = TabItem(tab: BRTab(url: url, delegate: self))
        let page = item.tab.view
        page.translatesAutoresizingMaskIntoConstraints = false
        page.isHidden = true
        content.addSubview(page)
        NSLayoutConstraint.activate([
            page.topAnchor.constraint(equalTo: pageTop),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        items.append(item)
        select(items.count - 1, focusPage: !focusAddress)
        if focusAddress {
            // New tab starts loading Google; show an empty, focused address bar meanwhile.
            addressField.forceText("")
            addressField.focusAndSelectAll()
        }
        return item
    }

    private func select(_ index: Int, focusPage: Bool, keepRestore: Bool = false) {
        guard items.indices.contains(index) else { return }
        if !keepRestore { restoreItem = nil }   // any other selection is the user's choice
        activeIndex = index
        for (i, item) in items.enumerated() { item.tab.view.isHidden = i != index }
        refreshChrome(resetAddress: true)
        if focusPage { items[index].tab.focus() }
    }

    private func index(of tab: BRTab) -> Int? { items.firstIndex { $0.tab === tab } }

    private func closeTab(at index: Int) {
        guard items.indices.contains(index) else { return }
        let others = items.enumerated().filter { $0.offset != index && !$0.element.isClosing }
        if others.isEmpty {
            // Closing the last live tab closes the window, which in this app quits.
            NSApp.terminate(nil)
            return
        }
        // Show the tab first so a beforeunload sheet appears over the right page.
        if index != activeIndex {
            let previous = (active?.isClosing ?? false) ? restoreItem : active
            select(index, focusPage: false)
            restoreItem = previous
        }
        items[index].isClosing = true
        items[index].tab.close()   // removed in tabDidClose (a "Stay" keeps it)
        refreshChrome()
    }

    /// Re-syncs everything that follows the active tab.
    private func refreshChrome(resetAddress: Bool = false) {
        tabStrip.update(items: items, selected: activeIndex)
        guard let item = active else { return }
        window.title = item.displayTitle
        if resetAddress { addressField.forceText(item.url?.absoluteString ?? "") }
        backButton.isEnabled = item.tab.canGoBack
        forwardButton.isEnabled = item.tab.canGoForward
        let symbol = item.isLoading ? "xmark" : "arrow.clockwise"
        let label = item.isLoading ? "Stop" : "Reload"
        reloadButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        reloadButton.toolTip = label
        reloadButton.setAccessibilityLabel(label)
        progress.doubleValue = item.progress
        progress.isHidden = !item.isLoading
    }

    // MARK: Actions (menu items go through AppDelegate)

    @objc func goBack(_ sender: Any?) { active?.tab.goBack() }
    @objc func goForward(_ sender: Any?) { active?.tab.goForward() }
    @objc func reload(_ sender: Any?) { active?.tab.reload() }
    @objc func stop(_ sender: Any?) { active?.tab.stopLoading() }
    @objc func reloadOrStop(_ sender: Any?) { (active?.isLoading ?? false) ? stop(sender) : reload(sender) }
    @objc func focusAddress(_ sender: Any?) {
        window.makeKeyAndOrderFront(nil)
        addressField.focusAndSelectAll()
    }
    @objc func newTab(_ sender: Any?) { if !isRepeatingKey { addTab(url: homeURL, focusAddress: true) } }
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

    var tabCount: Int { items.count }
    var canGoBack: Bool { active?.tab.canGoBack ?? false }
    var canGoForward: Bool { active?.tab.canGoForward ?? false }
    var pageIsLoading: Bool { active?.isLoading ?? false }
    var hasTab: Bool { active != nil }

    private func submit(_ text: String) -> Bool {
        guard let url = AddressNormalizer.url(from: text), let item = active else { return false }
        addressField.stringValue = url.absoluteString
        item.tab.navigate(to: url)
        item.tab.focus()
        return true
    }

    // MARK: TabStripDelegate

    func tabStrip(_ strip: TabStripView, didSelect index: Int) { select(index, focusPage: true) }
    func tabStrip(_ strip: TabStripView, didClose index: Int) { closeTab(at: index) }
    func tabStripDidRequestNewTab(_ strip: TabStripView) { newTab(nil) }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Closing the window quits, whatever the tab count. The bridge closes every tab.
        NSApp.terminate(nil)
        return false
    }

    // MARK: BRTabDelegate

    func tab(_ tab: BRTab, didChangeTitle title: String) {
        guard let i = index(of: tab) else { return }
        items[i].title = title
        refreshChrome()
    }

    func tab(_ tab: BRTab, didChangeURL url: URL) {
        guard let i = index(of: tab) else { return }
        items[i].url = url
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
        if isLoading { items[i].progress = tab.loadProgress }
        refreshChrome()
    }

    func tabDidClose(_ tab: BRTab) {
        guard let i = index(of: tab) else { return }
        tab.view.removeFromSuperview()
        let removed = items.remove(at: i)
        if restoreItem === removed { restoreItem = nil }
        if items.isEmpty {
            activeIndex = -1
            tabStrip.update(items: items, selected: -1)
            NSApp.terminate(nil)   // idempotent; also fine during quit
            return
        }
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

    func tabDidCancelClose(_ tab: BRTab) {
        guard let i = index(of: tab) else { return }
        items[i].isClosing = false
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
            switch chars {
            case "t": return run { newTab(nil) }
            case "w": return run { closeActiveTab(nil) }
            case "q": return run { NSApp.terminate(nil) }
            case "l": return run { focusAddress(nil) }
            default: return false
            }
        }
        if mods == [.command, .shift] {
            switch event.keyCode {
            case 30: return run { showNextTab(nil) }       // ]
            case 33: return run { showPreviousTab(nil) }   // [
            default: return false
            }
        }
        if event.keyCode == 48 {                           // Tab
            if mods == .control { return run { showNextTab(nil) } }
            if mods == [.control, .shift] { return run { showPreviousTab(nil) } }
        }
        return false
    }
}
