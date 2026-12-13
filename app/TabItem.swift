import AppKit

/// One browser tab as seen by the UI: the bridge tab plus cached display state.
/// Background tabs keep updating their own item; only the active item drives the toolbar.
final class TabItem {
    let tab: BRTab
    var title: String = ""
    var url: URL?
    var favicon: NSImage?
    var isLoading = true
    var progress: Double = 0
    /// close() was requested and tabDidClose has not arrived (a beforeunload "Stay" can leave it set;
    /// selecting the tab again clears it).
    var isClosing = false

    init(tab: BRTab) { self.tab = tab }

    /// Title for the strip and window: page title, else URL host, else "New Tab".
    var displayTitle: String {
        if !title.isEmpty { return title }
        if let host = url?.host, !host.isEmpty { return host }
        return "New Tab"
    }
}
