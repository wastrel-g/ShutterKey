import AppKit
import QuartzCore

@MainActor
final class UpdateButton: MenuButton {
    private let label = NSTextField(labelWithString: "")
    private let hint = NSTextField(labelWithString: "")
    private let symbol = CALayer()
    private var stateValue: UpdateState = .idle

    init(activate: @escaping () -> Void) {
        super.init(height: 42, activate: activate)
        wantsLayer = true
        symbol.frame = NSRect(x: 15, y: 14, width: 14, height: 14)
        symbol.contentsGravity = .resizeAspect
        layer?.addSublayer(symbol)
        addLabel(label, x: 34, y: 4, height: 18, font: .menuFont(ofSize: 0))
        addLabel(hint, x: 34, y: 23, height: 15, font: .systemFont(ofSize: 11))
    }

    func alignWithItems(showingCheckmark: Bool) {
        let x: CGFloat = showingCheckmark ? 48 : 34
        guard label.frame.minX != x else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.position.x = x - 14
        CATransaction.commit()
        for field in [label, hint] {
            field.frame.origin.x = x
            field.frame.size.width = bounds.width - x - 10
        }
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
        hint.stringValue = value.hint
        setAccessibilityLabel(value.title)
        setAccessibilityHelp(value.help)
        toolTip = value.help
        if !progressOnly { refreshAppearance() }
        refreshRotation()
    }

    override func refreshAppearance() {
        hint.textColor = selected ? .selectedMenuItemTextColor : .secondaryLabelColor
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
        refreshRotation()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
