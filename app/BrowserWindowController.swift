import AppKit

/// Single browser window: top bar (back/forward/reload-stop/address), progress, page view.
final class BrowserWindowController: NSObject, NSWindowDelegate, BRTabDelegate {
    let window: NSWindow
    private var tab: BRTab?
    private let backButton = BrowserWindowController.barButton("chevron.left", "Back")
    private let forwardButton = BrowserWindowController.barButton("chevron.right", "Forward")
    private let reloadButton = BrowserWindowController.barButton("arrow.clockwise", "Reload")
    private let addressField = AddressField(frame: .zero)
    private let progress = NSProgressIndicator()
    private var isLoading = false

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
        syncControls()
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
        let newTab = BRTab(url: URL(string: "https://www.google.com")!, delegate: self)
        tab = newTab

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

        let page = newTab.view
        page.translatesAutoresizingMaskIntoConstraints = false

        content.addSubview(bar)
        content.addSubview(progress)
        content.addSubview(page)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: content.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.topAnchor.constraint(equalTo: bar.bottomAnchor),
            progress.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            progress.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            progress.heightAnchor.constraint(equalToConstant: 3),
            page.topAnchor.constraint(equalTo: progress.bottomAnchor),
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        // Keyboard order: back, forward, reload, address.
        window.initialFirstResponder = addressField
    }

    // MARK: Actions (also used by menu items via AppDelegate)

    @objc func goBack(_ sender: Any?) { tab?.goBack() }
    @objc func goForward(_ sender: Any?) { tab?.goForward() }
    @objc func reload(_ sender: Any?) { tab?.reload() }
    @objc func stop(_ sender: Any?) { tab?.stopLoading() }
    @objc func reloadOrStop(_ sender: Any?) { isLoading ? stop(sender) : reload(sender) }
    @objc func focusAddress(_ sender: Any?) {
        window.makeKeyAndOrderFront(nil)
        addressField.focusAndSelectAll()
    }

    var canGoBack: Bool { tab?.canGoBack ?? false }
    var canGoForward: Bool { tab?.canGoForward ?? false }
    var pageIsLoading: Bool { tab != nil && isLoading }
    var hasTab: Bool { tab != nil }

    private func submit(_ text: String) -> Bool {
        guard let url = AddressNormalizer.url(from: text) else { return false }
        addressField.stringValue = url.absoluteString
        tab?.navigate(to: url)
        tab?.focus()
        return true
    }

    private func syncControls() {
        backButton.isEnabled = tab?.canGoBack ?? false
        forwardButton.isEnabled = tab?.canGoForward ?? false
        let symbol = isLoading ? "xmark" : "arrow.clockwise"
        let label = isLoading ? "Stop" : "Reload"
        reloadButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        reloadButton.toolTip = label
        reloadButton.setAccessibilityLabel(label)
        progress.isHidden = !isLoading
    }

    // MARK: Window

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Single window: closing means quit. The bridge closes the tab and ends the loop.
        NSApp.terminate(nil)
        return false
    }

    // MARK: BRTabDelegate

    func tab(_ tab: BRTab, didChangeTitle title: String) {
        window.title = title.isEmpty ? "newc" : title
    }

    func tab(_ tab: BRTab, didChangeURL url: URL) {
        addressField.setCurrent(url.absoluteString)
    }

    func tab(_ tab: BRTab, didChangeLoadProgress progressValue: Double) {
        progress.doubleValue = progressValue
    }

    func tab(_ tab: BRTab, didChangeLoadingState isLoading: Bool) {
        self.isLoading = isLoading
        if isLoading { progress.doubleValue = tab.loadProgress }
        syncControls()
    }

    func tabDidClose(_ tab: BRTab) {
        if self.tab === tab {
            tab.view.removeFromSuperview()
            self.tab = nil
        }
    }
}
