import AppKit

/// Table that reports Return/Enter (open) and Delete (remove).
private final class HistoryTable: NSTableView {
    var onOpen: (() -> Void)?
    var onDelete: (() -> Void)?
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76: onOpen?()
        case 51, 117: onDelete?()
        default: super.keyDown(with: event)
        }
    }
}

/// Single-instance, searchable history window (newest first).
final class HistoryWindowController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let window: NSWindow
    private let search = NSSearchField()
    private let table = HistoryTable()
    private var rows: [HistoryStore.Entry] = []
    private let openURL: (URL) -> Void
    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()

    init(openInNewTab: @escaping (URL) -> Void) {
        openURL = openInNewTab
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 520),
                          styleMask: [.titled, .closable, .resizable, .miniaturizable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "History"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.minSize = NSSize(width: 480, height: 280)
        window.setFrameAutosaveName("newc.historyWindow")

        search.placeholderString = "Search history"
        search.setAccessibilityLabel("Search history")
        search.delegate = self
        search.translatesAutoresizingMaskIntoConstraints = false

        for (id, title, width) in [("title", "Title", 280.0), ("url", "URL", 320.0), ("date", "Last Visited", 160.0)] {
            let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            col.title = title
            col.width = width
            col.minWidth = 80
            table.addTableColumn(col)
        }
        table.dataSource = self
        table.delegate = self
        table.allowsMultipleSelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(openSelected)
        table.onOpen = { [weak self] in self?.openSelected() }
        table.onDelete = { [weak self] in self?.deleteSelected() }
        table.setAccessibilityLabel("History entries")

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.translatesAutoresizingMaskIntoConstraints = false

        let content = window.contentView!
        content.addSubview(search)
        content.addSubview(scroll)
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: content.topAnchor, constant: 10),
            search.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 10),
            search.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -10),
            scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        NotificationCenter.default.addObserver(self, selector: #selector(storeChanged),
                                               name: .historyDidChange, object: nil)
        reload()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func show() {
        reload()
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
    }

    @objc private func storeChanged() { if window.isVisible { reload() } }

    private func reload() {
        let selected = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].url : nil })
        rows = HistoryStore.shared.search(search.stringValue)
        table.reloadData()
        let idx = IndexSet(rows.enumerated().filter { selected.contains($0.element.url) }.map { $0.offset })
        table.selectRowIndexes(idx, byExtendingSelection: false)
    }

    func controlTextDidChange(_ obj: Notification) { reload() }

    @objc private func openSelected() {
        let clicked = table.clickedRow
        let indexes = clicked >= 0 && !table.selectedRowIndexes.contains(clicked)
            ? IndexSet(integer: clicked) : table.selectedRowIndexes
        for i in indexes where rows.indices.contains(i) {
            if let url = URL(string: rows[i].url) { openURL(url) }
        }
    }

    private func deleteSelected() {
        let urls = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].url : nil })
        guard !urls.isEmpty else { return }
        HistoryStore.shared.remove(urls: urls)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let id = tableColumn?.identifier, rows.indices.contains(row) else { return nil }
        let cell: NSTextField
        if let reused = tableView.makeView(withIdentifier: id, owner: self) as? NSTextField {
            cell = reused
        } else {
            cell = NSTextField(labelWithString: "")
            cell.identifier = id
            cell.lineBreakMode = .byTruncatingTail
        }
        let e = rows[row]
        switch id.rawValue {
        case "title": cell.stringValue = e.title.isEmpty ? e.url : e.title; cell.textColor = .labelColor
        case "url": cell.stringValue = e.url; cell.textColor = .secondaryLabelColor
        default: cell.stringValue = HistoryWindowController.dateFormatter.string(from: e.lastVisit); cell.textColor = .secondaryLabelColor
        }
        return cell
    }
}
