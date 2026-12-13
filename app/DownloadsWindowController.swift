import AppKit

/// Toolbar button with a small progress ring while downloads are active.
final class DownloadsButton: NSButton {
    var ringProgress: Double? { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let p = ringProgress else { return }
        let rect = bounds.insetBy(dx: 2, dy: 2)
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) / 2
        let track = NSBezierPath()
        track.appendArc(withCenter: center, radius: radius, startAngle: 0, endAngle: 360)
        NSColor.tertiaryLabelColor.setStroke()
        track.lineWidth = 2
        track.stroke()
        let arc = NSBezierPath()
        arc.appendArc(withCenter: center, radius: radius, startAngle: 90,
                      endAngle: 90 - 360 * CGFloat(max(0.03, min(p, 1))), clockwise: true)
        NSColor.controlAccentColor.setStroke()
        arc.lineWidth = 2
        arc.stroke()
    }
}

/// One download row: name, progress bar, status and actions.
final class DownloadRowView: NSView {
    private let info: BRDownloadInfo

    init(info: BRDownloadInfo) {
        self.info = info
        super.init(frame: .zero)
        let name = NSTextField(labelWithString: (info.fullPath as NSString?)?.lastPathComponent ?? info.suggestedName)
        name.font = .systemFont(ofSize: 13, weight: .medium)
        name.lineBreakMode = .byTruncatingMiddle
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let status = NSTextField(labelWithString: DownloadRowView.statusText(info))
        status.font = .systemFont(ofSize: 11)
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail

        var buttons: [NSButton] = []
        switch info.state {
        case .inProgress:
            buttons.append(button("pause.circle", "Pause", #selector(pause)))
            buttons.append(button("xmark.circle", "Cancel", #selector(cancel)))
        case .paused:
            buttons.append(button("play.circle", "Resume", #selector(resume)))
            buttons.append(button("xmark.circle", "Cancel", #selector(cancel)))
        case .complete:
            buttons.append(button("magnifyingglass.circle", "Show in Finder", #selector(showInFinder)))
        default: break
        }

        let top = NSStackView(views: [name] + buttons)
        top.spacing = 6
        var rows: [NSView] = [top]
        if info.state == .inProgress || info.state == .paused {
            let bar = NSProgressIndicator()
            bar.style = .bar
            bar.minValue = 0
            bar.maxValue = 100
            if info.percent >= 0 { bar.isIndeterminate = false; bar.doubleValue = Double(info.percent) }
            else { bar.isIndeterminate = true; bar.startAnimation(nil) }
            bar.setAccessibilityLabel("Download progress")
            rows.append(bar)
        }
        rows.append(status)
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            top.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24),
        ])
        for v in rows.dropFirst() where v is NSProgressIndicator {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -24).isActive = true
        }
        if info.state == .complete {
            let click = NSClickGestureRecognizer(target: self, action: #selector(openFile))
            click.numberOfClicksRequired = 2
            addGestureRecognizer(click)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("\(name.stringValue), \(status.stringValue)")
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> NSButton {
        let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label) ?? NSImage(),
                         target: self, action: action)
        b.isBordered = false
        b.toolTip = label
        b.setAccessibilityLabel(label)
        return b
    }

    @objc private func pause() { BREngine.pauseDownload(info.downloadId) }
    @objc private func resume() { BREngine.resumeDownload(info.downloadId) }
    @objc private func cancel() { BREngine.cancelDownload(info.downloadId) }
    @objc private func showInFinder() {
        if let p = info.fullPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
    }
    @objc private func openFile() {
        if let p = info.fullPath { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
    }

    static func statusText(_ info: BRDownloadInfo) -> String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        let got = fmt.string(fromByteCount: info.receivedBytes)
        let amount = info.totalBytes > 0 ? "\(got) of \(fmt.string(fromByteCount: info.totalBytes))" : got
        switch info.state {
        case .inProgress:
            return info.bytesPerSecond > 0 ? "\(amount) — \(fmt.string(fromByteCount: info.bytesPerSecond))/s" : amount
        case .paused: return "Paused — \(amount)"
        case .complete: return "Completed — \(got)"
        case .canceled: return "Canceled"
        case .interrupted: return "Failed — \(amount)"
        @unknown default: return amount
        }
    }
}

/// Popover content: list of this session's downloads plus Clear.
final class DownloadsViewController: NSViewController {
    private let rows = NSStackView()
    private let empty = NSTextField(labelWithString: "No downloads this session")
    private var observer: NSObjectProtocol?

    override func loadView() {
        rows.orientation = .vertical
        rows.alignment = .leading
        rows.spacing = 0
        rows.translatesAutoresizingMaskIntoConstraints = false
        let clear = NSButton(title: "Clear", target: self, action: #selector(clearClicked))
        clear.setAccessibilityLabel("Clear finished downloads")
        empty.textColor = .secondaryLabelColor
        let footer = NSStackView(views: [clear])
        footer.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 8, right: 12)
        footer.setHuggingPriority(.required, for: .vertical)
        let root = NSStackView(views: [rows, footer])
        root.orientation = .vertical
        root.alignment = .leading
        root.spacing = 0
        root.widthAnchor.constraint(equalToConstant: 380).isActive = true
        view = root
        setAccessibilityLabelOnView()
        observer = NotificationCenter.default.addObserver(forName: .downloadsDidChange, object: nil, queue: .main) { [weak self] _ in
            self?.rebuild()
        }
        rebuild()
    }

    deinit { if let o = observer { NotificationCenter.default.removeObserver(o) } }

    private func setAccessibilityLabelOnView() { view.setAccessibilityLabel("Downloads") }

    private func rebuild() {
        rows.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let list = DownloadManager.shared.visibleDownloads
        if list.isEmpty {
            let wrap = NSStackView(views: [empty])
            wrap.edgeInsets = NSEdgeInsets(top: 14, left: 12, bottom: 6, right: 12)
            rows.addArrangedSubview(wrap)
        }
        for info in list.prefix(30) {
            let row = DownloadRowView(info: info)
            rows.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: rows.widthAnchor).isActive = true
        }
    }

    @objc private func clearClicked() { DownloadManager.shared.clearFinished() }
}
