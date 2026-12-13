import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var browser: BrowserWindowController?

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

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let b = browser else { return false }
        switch item.action {
        case #selector(goBack(_:)): return b.canGoBack
        case #selector(goForward(_:)): return b.canGoForward
        case #selector(reloadPage(_:)): return b.hasTab
        case #selector(stopPage(_:)): return b.pageIsLoading
        case #selector(openLocation(_:)): return b.hasTab
        default: return true
        }
    }
}
