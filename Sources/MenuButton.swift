import AppKit

@MainActor
class MenuButton: NSButton {
    static let width: CGFloat = {
        let version = "999999.999999.999999"
        let font = NSFont.menuFont(ofSize: 0)
        let longest = [
            localized("Версия \(version) актуальна", "Version \(version) Is Up to Date"),
            localized("Обновить до \(version)", "Update to \(version)"),
        ]
        let measured = longest.map { ($0 as NSString).size(withAttributes: [.font: font]).width }.max() ?? 0
        return max(326, ceil(measured) + 62)
    }()

    private let activate: () -> Void
    private var hovered = false
    var menuHighlight = false {
        didSet { if menuHighlight != oldValue { refreshAppearance() } }
    }
    var selected: Bool {
        isEnabled && (menuHighlight || isHighlighted || (hovered && enclosingMenuItem?.menu?.highlightedItem == nil))
    }

    init(height: CGFloat, activate: @escaping () -> Void) {
        self.activate = activate
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: height))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(press)
        autoresizingMask = .width
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways, .enabledDuringMouseDrag],
                owner: self, userInfo: nil))
    }

    func addLabel(_ label: NSTextField, x: CGFloat, y: CGFloat, height: CGFloat, font: NSFont) {
        label.font = font
        label.frame = NSRect(
            x: x, y: isFlipped ? y : bounds.height - y - height, width: bounds.width - x - 10, height: height)
        label.autoresizingMask = .width
        label.setAccessibilityElement(false)
        addSubview(label)
    }

    func refreshAppearance() { needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
        menuHighlight = false
        refreshAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        refreshAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        refreshAppearance()
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected {
            NSColor.controlAccentColor.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 0), xRadius: 7, yRadius: 7).fill()
        }
    }

    @objc private func press() {
        if isEnabled { activate() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class CameraButton: MenuButton {
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let camera = NSImageView(frame: NSRect(x: 11, y: 15, width: 38, height: 38))
    private var indicator = StatusIndicator.off

    init(activate: @escaping () -> Void) {
        super.init(height: 68, activate: activate)
        camera.imageScaling = .scaleProportionallyUpOrDown
        camera.setAccessibilityElement(false)
        addSubview(camera)
        addLabel(heading, x: 55, y: 7, height: 18, font: .systemFont(ofSize: 14, weight: .semibold))
        addLabel(detail, x: 55, y: 27, height: 17, font: .systemFont(ofSize: 13))
        addLabel(hint, x: 55, y: 46, height: 15, font: .systemFont(ofSize: 11))
    }

    func display(_ state: MenuState) {
        indicator = state.indicator
        heading.stringValue = state.title
        detail.stringValue = state.detail
        hint.stringValue = state.hint
        isEnabled = !state.busy && state.primary != nil
        setAccessibilityLabel([state.title, state.detail, state.hint].joined(separator: ". "))
        setAccessibilityHelp(state.camera.summary)
        refreshAppearance()
    }

    override func refreshAppearance() {
        let color: NSColor
        switch indicator {
        case .warning, .activeWarning: color = .systemOrange
        case .active: color = .systemGreen
        case .blocked: color = .systemBlue
        default: color = .systemGray
        }
        let symbol = indicator == .blocked ? "video.slash.circle.fill" : "video.circle.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 32, weight: .regular)
            .applying(.init(paletteColors: selected ? [.controlAccentColor, .white] : [.white, color]))
        camera.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        heading.textColor = selected ? .selectedMenuItemTextColor : .labelColor
        detail.textColor =
            selected ? .selectedMenuItemTextColor : (isEnabled ? .controlAccentColor : .secondaryLabelColor)
        hint.textColor = selected ? .selectedMenuItemTextColor : .secondaryLabelColor
        super.refreshAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
