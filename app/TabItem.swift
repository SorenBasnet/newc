import AppKit

/// One browser tab as seen by the UI: the bridge tab plus cached display state.
/// Background tabs keep updating their own item; only the active item drives the toolbar.
final class TabItem {
    /// The web page. nil for an AI tab (`chat` is set instead); set when an AI tab becomes a web tab.
    var tab: BRTab?
    /// The native chat of an AI tab; nil for web tabs.
    var chat: AIChatViewController?
    var title: String = ""
    var url: URL?
    var favicon: NSImage?
    var isLoading = true
    var progress: Double = 0
    /// close() was requested and tabDidClose has not arrived (a beforeunload "Stay" can leave it set;
    /// selecting the tab again clears it).
    var isClosing = false
    /// The user (not quit teardown) asked to close it: eligible for Reopen Closed Tab.
    var userClosed = false
    /// Last URL recorded in history for this tab (skips consecutive duplicates).
    var lastHistoryURL: URL?
    /// Last tab this one opened as a popup (for click-order insertion).
    weak var lastPopupChild: TabItem?
    /// Permission requests waiting for an answer (oldest first).
    var pendingPermissions: [PendingPermission] = []
    /// Set while the renderer is dead; `crashView` overlays this tab's page.
    var crashStatus: BRTerminationStatus?
    var crashView: CrashView?
    var isCrashed: Bool { crashStatus != nil }
    var zoomObservation: NSKeyValueObservation?

    init(tab: BRTab) { self.tab = tab }

    /// An AI tab: no page, no CEF process, nothing loading.
    init(chat: AIChatViewController) {
        self.chat = chat
        isLoading = false
        favicon = AIChatViewController.tabIcon
    }

    var isAI: Bool { chat != nil }

    /// The native view that fills the page area for this tab.
    var contentView: NSView { chat?.view ?? tab!.view }

    func focusContent() {
        if let chat { chat.focusInput() } else { tab?.focus() }
    }

    /// Title for the strip and window: page title, else URL host, else "New Tab".
    var displayTitle: String {
        if let chat { return chat.tabTitle }
        if !title.isEmpty { return title }
        if let host = url?.host, !host.isEmpty { return host }
        return "New Tab"
    }
}
