import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var browser: BrowserWindowController?
    private var historyWindow: HistoryWindowController?
    private static let dynamicHistoryTag = 1000

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.build(target: self)
        browser = BrowserWindowController()
        NSApp.activate(ignoringOtherApps: true)
    }

    // Menu actions, forwarded to the window controller.
    @objc func openLocation(_ sender: Any?) { browser?.focusAddress(sender) }
    @objc func reloadPage(_ sender: Any?) { browser?.reload(sender) }
    @objc func stopPage(_ sender: Any?) { browser?.stop(sender) }
    @objc func goBack(_ sender: Any?) { browser?.goBack(sender) }
    @objc func goForward(_ sender: Any?) { browser?.goForward(sender) }

    @objc func newTab(_ sender: Any?) { browser?.newTab(sender) }
    @objc func closeTab(_ sender: Any?) { browser?.closeActiveTab(sender) }
    @objc func nextTab(_ sender: Any?) { browser?.showNextTab(sender) }
    @objc func previousTab(_ sender: Any?) { browser?.showPreviousTab(sender) }
    @objc func selectTabByNumber(_ sender: NSMenuItem) { browser?.selectTab(number: sender.tag) }

    // Find, zoom, history.
    @objc func showFind(_ sender: Any?) { browser?.showFind(sender) }
    @objc func findNextMatch(_ sender: Any?) { browser?.findNext(forward: true) }
    @objc func findPreviousMatch(_ sender: Any?) { browser?.findNext(forward: false) }
    @objc func zoomIn(_ sender: Any?) { browser?.zoomIn(sender) }
    @objc func zoomOut(_ sender: Any?) { browser?.zoomOut(sender) }
    @objc func zoomReset(_ sender: Any?) { browser?.resetZoom(sender) }
    @objc func reopenClosedTab(_ sender: Any?) { browser?.reopenClosedTab(sender) }

    @objc func showHistory(_ sender: Any?) {
        if historyWindow == nil {
            historyWindow = HistoryWindowController { [weak self] url in self?.browser?.openInNewTab(url) }
        }
        historyWindow?.show()
    }

    @objc func openHistoryItem(_ sender: NSMenuItem) {
        if let s = sender.representedObject as? String, let url = URL(string: s) { browser?.openInCurrentTab(url) }
    }

    @objc func clearHistory(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Clear all browsing history?"
        alert.informativeText = "This removes every visited page and the recently closed tabs. It cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear History")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        HistoryStore.shared.clear()
        browser?.clearClosedTabs()
    }

    /// Rebuilds the "recent pages" part of the History menu each time it opens.
    func menuNeedsUpdate(_ menu: NSMenu) {
        for item in menu.items where item.tag == AppDelegate.dynamicHistoryTag { menu.removeItem(item) }
        let recent = HistoryStore.shared.recent(15)
        guard !recent.isEmpty else { return }
        let sep = NSMenuItem.separator()
        sep.tag = AppDelegate.dynamicHistoryTag
        menu.addItem(sep)
        for e in recent {
            let title = e.title.isEmpty ? e.url : e.title
            let item = NSMenuItem(title: String(title.prefix(60)), action: #selector(openHistoryItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = e.url
            item.toolTip = e.url
            item.tag = AppDelegate.dynamicHistoryTag
            menu.addItem(item)
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let b = browser else { return false }
        switch item.action {
        case #selector(goBack(_:)): return b.canGoBack
        case #selector(goForward(_:)): return b.canGoForward
        case #selector(reloadPage(_:)): return b.hasTab
        case #selector(stopPage(_:)): return b.pageIsLoading
        case #selector(openLocation(_:)): return b.hasTab
        case #selector(closeTab(_:)): return b.hasTab
        case #selector(nextTab(_:)), #selector(previousTab(_:)): return b.tabCount > 1
        case #selector(selectTabByNumber(_:)): return item.tag == 9 ? b.tabCount > 0 : item.tag <= b.tabCount
        case #selector(showFind(_:)), #selector(zoomIn(_:)), #selector(zoomOut(_:)), #selector(zoomReset(_:)):
            return b.hasTab
        case #selector(findNextMatch(_:)), #selector(findPreviousMatch(_:)): return b.hasTab
        case #selector(reopenClosedTab(_:)): return b.hasClosedTabs
        case #selector(openHistoryItem(_:)): return b.hasTab
        default: return true
        }
    }
}
