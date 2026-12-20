import AppKit
import QuartzCore

@MainActor
final class UpdateButton: NSButton {
    private let label = NSTextField(labelWithString: "")
    private let symbol = CALayer()
    private var stateValue: UpdateState = .idle
    private var hovered = false
    var menuHighlight = false {
        didSet { if menuHighlight != oldValue { refreshAppearance() } }
    }
    private let activate: () -> Void
    private var selected: Bool {
        isEnabled && (hovered || isHighlighted || menuHighlight)
    }

    init(activate: @escaping () -> Void) {
        self.activate = activate
        super.init(frame: NSRect(x: 0, y: 0, width: 254, height: 24))
        title = ""
        isBordered = false
        setButtonType(.momentaryChange)
        target = self
        action = #selector(press)
        autoresizingMask = .width
        wantsLayer = true
        symbol.frame = NSRect(x: 15, y: 5, width: 14, height: 14)
        symbol.contentsGravity = .resizeAspect
        layer?.addSublayer(symbol)
        label.font = .menuFont(ofSize: 0)
        label.frame = NSRect(x: 34, y: 4, width: bounds.width - 44, height: 17)
        label.autoresizingMask = .width
        label.lineBreakMode = .byTruncatingTail
        label.setAccessibilityElement(false)
        addSubview(label)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero, options: [.inVisibleRect, .mouseEnteredAndExited, .activeAlways, .enabledDuringMouseDrag],
                owner: self, userInfo: nil))
    }

    func display(_ value: UpdateState, enabled: Bool) {
        let progressOnly: Bool
        if case .downloading = stateValue, case .downloading = value {
            progressOnly = true
        } else {
            progressOnly = false
        }
        stateValue = value
        isEnabled = enabled && value.actionable
        label.stringValue = value.title
        setAccessibilityLabel(value.title)
        setAccessibilityHelp(value.help)
        toolTip = value.help
        if !progressOnly { refreshAppearance() }
        refreshRotation()
    }

    private func refreshAppearance() {
        let color: NSColor
        switch stateValue {
        case .available: color = .controlAccentColor
        case .current: color = .systemGreen
        case .failed: color = .systemOrange
        default: color = stateValue.animates ? .controlAccentColor : .labelColor
        }
        let tint = selected ? NSColor.selectedMenuItemTextColor : color
        label.textColor =
            selected ? .selectedMenuItemTextColor : (stateValue.animates ? .secondaryLabelColor : .labelColor)
        let palette: [NSColor] =
            stateValue.symbol.hasSuffix(".fill")
            ? [selected ? .controlAccentColor : .white, tint] : [tint]
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            .applying(.init(paletteColors: palette))
        let icon = NSImage(systemSymbolName: stateValue.symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        let scale = window?.backingScaleFactor ?? 2
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.contentsScale = scale
        effectiveAppearance.performAsCurrentDrawingAppearance {
            symbol.contents = icon?.layerContents(forContentsScale: scale)
        }
        CATransaction.commit()
        needsDisplay = true
    }

    private func refreshRotation() {
        guard window != nil, stateValue.animates, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            symbol.removeAnimation(forKey: "rotation")
            return
        }
        guard symbol.animation(forKey: "rotation") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.byValue = isFlipped ? 2 * Double.pi : -2 * Double.pi
        spin.duration = 0.9
        spin.repeatCount = .infinity
        spin.timingFunction = CAMediaTimingFunction(name: .linear)
        symbol.add(spin, forKey: "rotation")
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        hovered = false
        refreshAppearance()
        refreshRotation()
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
            NSBezierPath(roundedRect: bounds.insetBy(dx: 5, dy: 0), xRadius: 6, yRadius: 6).fill()
        }
    }

    @objc private func press() {
        if isEnabled { activate() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
