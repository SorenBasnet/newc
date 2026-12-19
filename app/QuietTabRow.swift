import AppKit

/// What the quiet row needs to know about one tab.
struct QuietTab {
    var title: String
    var favicon: NSImage?
    var selected: Bool
    var crashed: Bool

    func same(as o: QuietTab) -> Bool {
        title == o.title && selected == o.selected && crashed == o.crashed && favicon === o.favicon
    }
}

/// One title (or, when narrow, one favicon) in the quiet row. Click selects; never drags the window.
private final class QuietTabItemView: NSView {
    let index: Int
    private let onSelect: (Int) -> Void
    private let tabTitle: String
    private let selected: Bool

    static let height: CGFloat = 22
    static let compactWidth: CGFloat = 22
    static let iconSize: CGFloat = 14
    static let iconRoom: CGFloat = 20   // icon + gap before the title

    static func makeLabel(_ s: String, selected: Bool) -> NSTextField {
        let label = NSTextField(labelWithString: s)
        label.font = .systemFont(ofSize: 12.5, weight: selected ? .medium : .regular)
        label.textColor = selected ? Theme.text : Theme.muted
        label.lineBreakMode = .byTruncatingTail
        label.alignment = .left
        return label
    }

    /// Width the title needs without truncating: the label's own cell size (includes its padding).
    private static var widthCache: [String: CGFloat] = [:]

    static func naturalWidth(_ tab: QuietTab) -> CGFloat {
        let title = tab.crashed ? "! " + tab.title : tab.title
        let key = (tab.selected ? "1" : "0") + title
        let text: CGFloat
        if let w = widthCache[key] { text = w } else {
            text = ceil(makeLabel(title, selected: tab.selected).cell?.cellSize.width ?? 0) + 1
            if widthCache.count > 256 { widthCache.removeAll() }
            widthCache[key] = text
        }
        return text + (tab.favicon != nil && !tab.crashed ? iconRoom : 0)
    }

    init(tab: QuietTab, index: Int, width: CGFloat, compact: Bool, textWidth: CGFloat, onSelect: @escaping (Int) -> Void) {
        self.index = index
        self.onSelect = onSelect
        self.tabTitle = tab.title
        self.selected = tab.selected
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: QuietTabItemView.height))
        toolTip = tab.title
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Tab: \(tab.title)" + (tab.selected ? ", selected" : ""))
        setAccessibilitySelected(tab.selected)

        let color = tab.selected ? Theme.text : Theme.muted
        var underline = textWidth
        if compact {
            let d: CGFloat = 16
            let box = NSRect(x: (width - d) / 2, y: 4, width: d, height: d)
            if let icon = tab.favicon, !tab.crashed {
                let v = NSImageView(frame: box.insetBy(dx: 1, dy: 1))
                v.image = icon
                v.imageScaling = .scaleProportionallyUpOrDown
                addSubview(v)
            } else {
                let circle = ThemedView(frame: box)
                circle.fill = Theme.raised
                circle.cornerRadius = d / 2
                let letter = NSTextField(labelWithString: tab.crashed ? "!" : String(tab.title.first.map { Character($0.uppercased()) } ?? "·"))
                letter.font = .systemFont(ofSize: 10, weight: .medium)
                letter.textColor = color
                letter.alignment = .center
                letter.frame = NSRect(x: 0, y: (d - 13) / 2, width: d, height: 13)
                circle.addSubview(letter)
                addSubview(circle)
            }
            underline = d
        } else {
            let title = tab.crashed ? "! " + tab.title : tab.title
            let label = QuietTabItemView.makeLabel(title, selected: tab.selected)
            var x: CGFloat = 0
            if let icon = tab.favicon, !tab.crashed, width >= min(textWidth, QuietTabItemView.iconRoom + 24) {
                let v = NSImageView(frame: NSRect(x: 0, y: 5, width: QuietTabItemView.iconSize, height: QuietTabItemView.iconSize))
                v.image = icon
                v.imageScaling = .scaleProportionallyUpOrDown
                v.alphaValue = tab.selected ? 1 : 0.7
                addSubview(v)
                x = QuietTabItemView.iconRoom
            }
            label.frame = NSRect(x: x, y: 3, width: max(0, width - x), height: 17)
            label.setAccessibilityElement(false)
            addSubview(label)
            underline = min(textWidth, width)
        }
        if tab.selected {
            let bar = ThemedView(frame: NSRect(x: compact ? (width - underline) / 2 : 0, y: 0, width: underline, height: 2))
            bar.fill = Theme.text
            bar.cornerRadius = 1
            addSubview(bar)
        }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    // Always the hit view (children report mouseDownCanMoveWindow == true and would drag the window).
    // `point` is in the superview's coordinates.
    override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
    override func mouseDown(with event: NSEvent) { onSelect(index) }
    override func accessibilityPerformPress() -> Bool { onSelect(index); return true }
}

/// The resting-state tab row: plain titles centred between the traffic lights and the right edge.
/// Narrow: titles truncate (min 72 pt), then favicons only, then a window around the active tab + "+N".
final class QuietTabRow: NSView {
    var onSelect: ((Int) -> Void)?
    /// Keeps clear of the traffic lights (and mirrors on the right).
    var sideInset: CGFloat = 90 { didSet { dirty = true; needsLayout = true } }
    private var tabs: [QuietTab] = []
    private var itemViews: [NSView] = []
    private var dirty = true
    private var laidOutWidth: CGFloat = -1

    private static let separatorWidth: CGFloat = 22
    private static let minTitleWidth: CGFloat = 72
    private static let iconGap: CGFloat = 6
    private static let moreWidth: CGFloat = 34

    func update(_ new: [QuietTab]) {
        if new.count == tabs.count, zip(new, tabs).allSatisfy({ $0.same(as: $1) }) { return }
        tabs = new
        dirty = true
        needsLayout = true
    }

    /// True when `windowPoint` is over a title/icon (used to dwell longer before the chrome reveal).
    func isOverItem(windowPoint: NSPoint) -> Bool {
        let p = convert(windowPoint, from: nil)
        return itemViews.contains { $0 is QuietTabItemView && $0.frame.insetBy(dx: -4, dy: -4).contains(p) }
    }

    override func layout() {
        super.layout()
        guard dirty || bounds.width != laidOutWidth else { return }   // nothing visible changed
        dirty = false
        laidOutWidth = bounds.width
        itemViews.forEach { $0.removeFromSuperview() }
        itemViews = []
        let n = tabs.count
        guard n > 0 else { return }
        let avail = max(0, bounds.width - 2 * sideInset)
        let sep = QuietTabRow.separatorWidth
        let natural = tabs.map { min(avail, QuietTabItemView.naturalWidth($0)) }   // full title whenever it fits
        let seps = sep * CGFloat(n - 1)
        let fitsNaturally = natural.reduce(0, +) + seps <= avail
        let share = (avail - seps) / CGFloat(n)

        var views: [(NSView, CGFloat)] = []
        var gap: CGFloat = 0   // spacing between items (separators supply it in title mode)
        func addItem(_ i: Int, width: CGFloat, compact: Bool) {
            let v = QuietTabItemView(tab: tabs[i], index: i, width: width, compact: compact,
                                     textWidth: natural[i]) { [weak self] in self?.onSelect?($0) }
            views.append((v, 0))
        }

        if fitsNaturally || share >= QuietTabRow.minTitleWidth {
            var widths = natural
            if !fitsNaturally {   // water-fill: short titles keep their size, long ones share the rest
                var remaining = avail - seps
                var open = Set(0..<n)
                while !open.isEmpty {
                    let s = remaining / CGFloat(open.count)
                    let fits = open.filter { natural[$0] <= s }
                    if fits.isEmpty { open.forEach { widths[$0] = floor(s) }; break }
                    for i in fits { widths[i] = natural[i]; remaining -= natural[i]; open.remove(i) }
                }
            }
            for i in 0..<n {
                addItem(i, width: widths[i], compact: false)
                if i < n - 1 {
                    let dot = NSTextField(labelWithString: "·")
                    dot.font = .systemFont(ofSize: 12)
                    dot.textColor = Theme.muted
                    dot.alignment = .center
                    dot.frame = NSRect(x: 0, y: 0, width: sep, height: 16)
                    dot.setAccessibilityElement(false)
                    views.append((dot, 0))
                }
            }
        } else {
            let w = QuietTabItemView.compactWidth
            gap = QuietTabRow.iconGap
            var capacity = max(1, Int(floor((avail + gap) / (w + gap))))
            var range = 0..<n
            var hidden = 0
            if n > capacity {
                capacity = max(1, Int(floor((avail - QuietTabRow.moreWidth + gap) / (w + gap))))
                let active = tabs.firstIndex { $0.selected } ?? 0
                let start = min(max(active - capacity / 2, 0), n - capacity)
                range = start..<(start + capacity)
                hidden = n - capacity
            }
            for i in range { addItem(i, width: w, compact: true) }
            if hidden > 0 {
                let more = NSTextField(labelWithString: "+\(hidden)")
                more.font = .systemFont(ofSize: 11, weight: .medium)
                more.textColor = Theme.muted
                more.alignment = .center
                more.frame = NSRect(x: 0, y: 0, width: QuietTabRow.moreWidth, height: 14)
                more.setAccessibilityLabel("\(hidden) more tabs")
                views.append((more, 0))
            }
        }

        // Centre the run of views in the available span.
        let total = views.reduce(0) { $0 + $1.0.frame.width } + gap * CGFloat(max(0, views.count - 1))
        var x = sideInset + max(0, (avail - total) / 2)
        for (v, _) in views {
            let y = v is QuietTabItemView ? floor((bounds.height - v.frame.height) / 2) : floor((bounds.height - v.frame.height) / 2) + 1
            v.frame.origin = NSPoint(x: x, y: y)
            addSubview(v)
            itemViews.append(v)
            x += v.frame.width + gap
        }
    }

    override func isAccessibilityElement() -> Bool { false }
}
