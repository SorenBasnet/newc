import AppKit

/// "Focus" look: one place for chrome colours. Each colour is dynamic (light + dark value), so
/// controls that read them follow the effective appearance. CALayer colours are NOT dynamic:
/// resolve with `cgColor(in:)` / `ThemedView` and re-apply on appearance change.
enum Theme {
    private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return color(isDark ? dark : light)
        }
    }

    private static func color(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                blue: CGFloat(hex & 0xff) / 255, alpha: 1)
    }

    /// Window / tab strip / toolbar background.
    static let chrome = dynamic(light: 0xffffff, dark: 0x131416)
    /// Hovered or selected tab, address pill, find field background.
    static let raised = dynamic(light: 0xf1f1f1, dark: 0x1f2124)
    static let text = dynamic(light: 0x111111, dark: 0xe9e9ea)
    static let muted = dynamic(light: 0x8a8a8a, dark: 0x85878c)

    /// Resolves a dynamic colour for `appearance` (for CALayer use).
    static func cgColor(_ color: NSColor, in appearance: NSAppearance) -> CGColor {
        var result = color.cgColor
        appearance.performAsCurrentDrawingAppearance { result = color.cgColor }
        return result
    }
}

/// Plain view with a themed (dynamic) background that updates on appearance change.
class ThemedView: NSView {
    var fill: NSColor = Theme.chrome { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 { didSet { layer?.cornerRadius = cornerRadius } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        layer?.cornerRadius = cornerRadius
        layer?.backgroundColor = Theme.cgColor(fill, in: effectiveAppearance)
    }
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// App-wide appearance preference.
enum AppearanceMode: String, CaseIterable {
    case system, light, dark

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    static func apply(_ mode: AppearanceMode) { NSApp.appearance = mode.nsAppearance }
}

/// Themed view that reports the pointer entering/leaving it (used for the hover reveal).
final class HoverView: ThemedView {
    var onEnter: (() -> Void)?
    var onExit: (() -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }
    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) { onExit?() }
}

/// Click-through-to-action label (the slim address line). Never drags the window.
final class ClickLabel: NSTextField {
    var onClick: (() -> Void)?

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        lineBreakMode = .byTruncatingTail
        alignment = .center
        setAccessibilityRole(.button)
        setAccessibilityLabel("Address. Activate to edit")
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { onClick?() }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}
