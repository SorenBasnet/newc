import AppKit

protocol TabStripDelegate: AnyObject {
    func tabStrip(_ strip: TabStripView, didSelect index: Int)
    func tabStrip(_ strip: TabStripView, didClose index: Int)
    func tabStripDidRequestNewTab(_ strip: TabStripView)
    func tabStripDidRequestNewAITab(_ strip: TabStripView)
}

/// A single tab: favicon (or spinner while loading), title, close button.
final class TabView: NSView {
    weak var strip: TabStripView?
    var index = 0
    private static let warning = NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                          accessibilityDescription: "Page crashed")
    private let iconView = NSImageView()
    private let spinner = NSProgressIndicator()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var tracking: NSTrackingArea?
    private var isHovered = false { didSet { refreshState() } }
    private(set) var isSelected = false
    private var isCompact = false     // narrow: no title (and no close button unless selected)
    private var iconLeading: NSLayoutConstraint!
    private var iconCenter: NSLayoutConstraint!

    private static let globe = NSImage(systemSymbolName: "globe", accessibilityDescription: nil)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 7

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.font = .systemFont(ofSize: 12)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close Tab")
        closeButton.imagePosition = .imageOnly
        closeButton.isBordered = false
        closeButton.toolTip = "Close Tab"
        closeButton.setAccessibilityLabel("Close Tab")
        closeButton.target = self
        closeButton.action = #selector(closeClicked)
        closeButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView); addSubview(spinner); addSubview(titleLabel); addSubview(closeButton)
        iconLeading = iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10)
        iconCenter = iconView.centerXAnchor.constraint(equalTo: centerXAnchor)
        iconCenter.isActive = false
        NSLayoutConstraint.activate([
            iconLeading,
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 16),
            iconView.heightAnchor.constraint(equalToConstant: 16),
            spinner.centerXAnchor.constraint(equalTo: iconView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            spinner.widthAnchor.constraint(equalToConstant: 16),
            spinner.heightAnchor.constraint(equalToConstant: 16),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            closeButton.centerYAnchor.constraint(equalTo: centerYAnchor),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.heightAnchor.constraint(equalToConstant: 18),
            titleLabel.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            titleLabel.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -4),
            titleLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        refreshState()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(item: TabItem, selected: Bool) {
        titleLabel.stringValue = item.displayTitle
        toolTip = item.displayTitle
        if item.isCrashed {
            iconView.image = TabView.warning
            iconView.contentTintColor = .systemOrange
        } else {
            iconView.image = item.favicon ?? TabView.globe
            iconView.contentTintColor = item.favicon == nil ? Theme.muted : nil
        }
        iconView.isHidden = item.isLoading
        if item.isLoading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        isSelected = selected
        refreshState()
    }

    /// Called by the strip before framing: narrow tabs drop the title (and unselected ones centre the icon).
    func applyWidth(_ width: CGFloat) {
        let compact = width < 80
        guard compact != isCompact else { return }
        isCompact = compact
        refreshState()
    }

    private func refreshState() {
        titleLabel.isHidden = isCompact
        let centered = isCompact && !isSelected
        iconLeading.isActive = !centered
        iconCenter.isActive = centered
        closeButton.isHidden = !(isSelected || (isHovered && !isCompact))
        titleLabel.textColor = isSelected ? Theme.text : Theme.muted
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color: NSColor = isSelected ? Theme.raised
                : (isHovered ? Theme.raised.withAlphaComponent(0.6) : .clear)
            layer?.backgroundColor = color.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshState() }

    // A click on a tab must never drag the window (the strip sits in the title bar area).
    override var mouseDownCanMoveWindow: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }
    override func mouseDown(with event: NSEvent) { strip?.select(index) }
    override func otherMouseDown(with event: NSEvent) {
        if event.buttonNumber == 2 { strip?.close(index) }
    }
    @objc private func closeClicked() { strip?.close(index) }

    // Accessibility: a selectable tab (radio-button role) labelled with the title.
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilityLabel() -> String? { titleLabel.stringValue }
    override func accessibilityValue() -> Any? { isSelected ? 1 : 0 }
    override func accessibilityPerformPress() -> Bool { strip?.select(index); return true }
    // The close button may be hidden, so VoiceOver gets Close as a custom action.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Close Tab") { [weak self] in
            guard let self else { return false }
            self.strip?.close(self.index)
            return true
        }]
    }
}

/// Tab strip: equal-width tabs (min/max clamped) plus a "+" button.
final class TabStripView: NSView {
    weak var delegate: TabStripDelegate?
    static let height: CGFloat = 34
    private static let minTabWidth: CGFloat = 40
    private static let minSelectedWidth: CGFloat = 72
    private static let maxTabWidth: CGFloat = 240
    private var tabViews: [TabView] = []
    /// Room kept free on the left (traffic-light buttons); 8 in full screen.
    var leadingInset: CGFloat = 78 { didSet { needsLayout = true } }
    private let plusButton = ChromeIconButton(symbol: "plus", label: "New Tab", toolTip: "New Tab (\u{2318}T)")
    private let aiButton = ChromeIconButton(symbol: "sparkles", label: "New AI Tab", toolTip: "New AI Tab (\u{21E7}\u{2318}A)")

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        plusButton.target = self
        plusButton.action = #selector(plusClicked)
        aiButton.target = self
        aiButton.action = #selector(aiClicked)
        addSubview(plusButton)
        addSubview(aiButton)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel("Tabs")
        refreshBackground()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: TabStripView.height) }

    func update(items: [TabItem], selected: Int) {
        while tabViews.count > items.count { tabViews.removeLast().removeFromSuperview() }
        while tabViews.count < items.count {
            let v = TabView(frame: .zero)
            v.strip = self
            addSubview(v)
            tabViews.append(v)
        }
        for (i, item) in items.enumerated() {
            tabViews[i].index = i
            tabViews[i].configure(item: item, selected: i == selected)
        }
        needsLayout = true
    }

    func select(_ index: Int) { delegate?.tabStrip(self, didSelect: index) }
    func close(_ index: Int) { delegate?.tabStrip(self, didClose: index) }
    @objc private func plusClicked() { delegate?.tabStripDidRequestNewTab(self) }
    @objc private func aiClicked() { delegate?.tabStripDidRequestNewAITab(self) }

    /// Right-end buttons: identical frames in the slim row (see `ChromeIconButton`).
    static let buttonGap: CGFloat = 2
    static let buttonMargin: CGFloat = 8

    override func layout() {
        super.layout()
        let size = ChromeIconButton.size
        let margin = TabStripView.buttonMargin
        // "+" and AI are pinned to the right and never overlap tabs.
        let y = floor((bounds.height - size) / 2)
        aiButton.frame = NSRect(x: bounds.width - size - margin, y: y, width: size, height: size)
        plusButton.frame = NSRect(x: aiButton.frame.minX - TabStripView.buttonGap - size, y: y, width: size, height: size)
        let avail = max(0, plusButton.frame.minX - leadingInset - 4)
        let n = tabViews.count
        guard n > 0 else { return }
        let sel = tabViews.firstIndex { $0.isSelected }
        func clamp(_ w: CGFloat) -> CGFloat { min(TabStripView.maxTabWidth, max(TabStripView.minTabWidth, floor(w))) }
        var widths = [CGFloat](repeating: clamp(avail / CGFloat(n)), count: n)
        if let sel, widths[sel] < TabStripView.minSelectedWidth, n > 1 {
            // Active tab keeps room for its icon and close button; others share the rest.
            let other = clamp((avail - TabStripView.minSelectedWidth) / CGFloat(n - 1))
            widths = [CGFloat](repeating: other, count: n)
            widths[sel] = TabStripView.minSelectedWidth
        }
        // Choose which tabs are visible: the longest prefix that fits, but the active tab always is
        // (it replaces the last prefix tabs if it would be in the overflow).
        let limit = avail + 0.5
        var visible = Set<Int>()
        var total: CGFloat = 0
        for i in 0..<n where total + widths[i] <= limit { total += widths[i]; visible.insert(i) }
        if visible.count < n || visible.isEmpty, let sel, !visible.contains(sel) {
            while let last = visible.max(), total + widths[sel] > limit {
                visible.remove(last); total -= widths[last]
            }
            visible.insert(sel)
        }
        var x = leadingInset
        for (i, v) in tabViews.enumerated() {
            v.isHidden = !visible.contains(i)
            guard visible.contains(i) else { continue }
            v.applyWidth(widths[i])
            v.frame = NSRect(x: x, y: 3, width: widths[i], height: bounds.height - 6)
            x += widths[i]
        }
    }

    private func refreshBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = Theme.chrome.cgColor
        }
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); refreshBackground() }
}
