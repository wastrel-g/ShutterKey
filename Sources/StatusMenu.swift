import AppKit

@MainActor
final class StatusMenu: NSObject {
    let menu = NSMenu(title: "ShutterKey")
    var onAction: ((MenuAction) -> Void)?
    var onShortcut: (() -> Bool)?
    private weak var statusItem: NSStatusItem?
    private weak var updateItem: NSMenuItem?
    private var opening = false
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        super.init()
        menu.autoenablesItems = false
        menu.minimumWidth = 266
        menu.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) { menu.automaticallyInsertsWritingToolsItems = false }
    }

    func attach(to item: NSStatusItem) {
        statusItem = item
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
    }

    func show() {
        guard !opening, statusItem?.menu == nil else { return }
        opening = true
        // Tracking a menu inside a main queue callback blocks subsequent MainActor work.
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.opening = false
                guard let item = self.statusItem, item.menu == nil, let button = item.button else { return }
                item.menu = self.menu
                button.performClick(nil)
            }
        }
    }

    static func isShortcut(event: NSEvent.EventType?, buttons: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        // The system can deliver a secondary click as a primary click on macOS 27.
        event == .rightMouseDown || buttons == 2 || modifiers.contains(.option)
    }

    @objc private func clicked() {
        let shortcut = Self.isShortcut(
            event: NSApp.currentEvent?.type, buttons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags)
        if shortcut, onShortcut?() == true { return }
        show()
    }

    static func powerImage(blocked: Bool) -> NSImage? {
        let config = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        guard
            let power = NSImage(systemSymbolName: "power", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
        else { return nil }
        if blocked {
            power.isTemplate = true
            return power
        }
        // Keep the power symbol's metrics so changing state never moves adjacent menu items.
        let ring = NSImage(size: power.size, flipped: false) { rect in
            let diameter = min(rect.width, rect.height) - 5
            let circle = NSBezierPath(
                ovalIn: NSRect(
                    x: rect.midX - diameter / 2, y: rect.midY - diameter / 2,
                    width: diameter, height: diameter))
            circle.lineWidth = 2
            NSColor(srgbRed: 0.875, green: 0.49, blue: 0.50, alpha: 1).setStroke()
            circle.stroke()
            return true
        }
        ring.alignmentRect = power.alignmentRect
        ring.isTemplate = false
        return ring
    }

    func update(_ state: MenuState) {
        menu.removeAllItems()
        let status = add(state.title, state.primary, key: "\r")
        status.keyEquivalentModifierMask = []
        status.view = CameraButton(state: state) { [weak self, weak status] in
            guard let self, let status, status.menu === self.menu, status.isEnabled else { return }
            self.menu.cancelTracking()
            self.selected(status)
        }
        menu.addItem(.separator())

        if let message = state.notice {
            add(
                localized("Не удалось выполнить действие", "Action failed"), .dismiss,
                symbol: "exclamationmark.triangle", detail: message)
            menu.addItem(.separator())
        }
        if state.primary == .resumeInstall {
            add(localized("Открыть профиль заново", "Open Profile Again"), .reopenProfile, symbol: "arrow.clockwise")
        }
        switch state.login {
        case .enabled, .off:
            let enabled = state.login == .enabled
            add(
                enabled
                    ? localized("Отключить автозапуск", "Disable Open at Login")
                    : localized("Включить автозапуск", "Open at Login"), .login,
                symbol: enabled ? "checkmark.circle" : "circle")
        case .needsApproval:
            add(localized("Разрешить автозапуск", "Allow Open at Login"), .approveLogin, symbol: "arrow.up.forward")
        case .unavailable:
            add(localized("Настройки автозапуска", "Login Items Settings"), .approveLogin)
        }
        let settings = NSMenuItem(title: localized("Настройки", "Settings"), action: nil, keyEquivalent: "")
        setSymbol("gearshape", for: settings)
        let submenu = NSMenu(title: settings.title)
        submenu.autoenablesItems = false
        submenu.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) { submenu.automaticallyInsertsWritingToolsItems = false }
        let automatic = add(
            localized("Обновляться автоматически", "Update Automatically"), .automaticUpdates, in: submenu)
        automatic.state = state.automaticUpdates ? .on : .off
        automatic.toolTip = localized(
            "Раз в сутки проверять обновления и устанавливать их с перезапуском ShutterKey",
            "Check daily, install updates and restart ShutterKey")
        submenu.addItem(.separator())
        add(localized("Доступ к камере", "Camera Access"), .cameraSettings, in: submenu)
        add(localized("Экранное время", "Screen Time"), .screenTime, in: submenu)
        settings.submenu = submenu
        menu.addItem(settings)
        let update = add(state.update.title, .updates)
        updateItem = update
        update.view = UpdateButton { [weak self, weak update] in
            guard let self, let update, update.menu === self.menu else { return }
            self.selected(update)
        }
        displayUpdate(state.update, enabled: !state.busy)
        menu.addItem(.separator())
        let quit = add(localized("Выйти из ShutterKey", "Quit ShutterKey"), .quit, symbol: "touchid", key: "q")
        quit.toolTip = localized(
            "Подтвердите выход с помощью Touch ID или пароля Mac.", "Confirm with Touch ID or your Mac password.")
        addFooter()
        if state.busy {
            for item in menu.items { item.isEnabled = false }
        }
    }

    func displayUpdate(_ value: UpdateState, enabled: Bool) {
        guard let item = updateItem, let button = item.view as? UpdateButton else { return }
        item.title = value.title
        item.isEnabled = enabled && value.actionable
        item.toolTip = value.help
        button.display(value, enabled: enabled)
    }

    func highlightUpdate(_ item: NSMenuItem?) {
        (updateItem?.view as? UpdateButton)?.menuHighlight = item === updateItem
    }

    private func addFooter() {
        guard let credit = bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String,
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return }
        let footer = NSView(frame: NSRect(x: 0, y: 0, width: 254, height: 22))
        footer.autoresizingMask = .width
        let text = NSMutableAttributedString(
            string: credit,
            attributes: [
                .font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor,
            ])
        if let name = credit.range(of: "wstrl") {
            text.addAttributes(
                [
                    .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
                    .foregroundColor: NSColor.labelColor,
                ], range: NSRange(name, in: credit))
        }
        let author = NSTextField(labelWithAttributedString: text)
        author.sizeToFit()
        author.setFrameOrigin(NSPoint(x: 12, y: 4))
        let number = NSTextField(labelWithString: version)
        number.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        number.textColor = .secondaryLabelColor
        number.sizeToFit()
        number.setFrameOrigin(NSPoint(x: footer.bounds.width - number.frame.width - 12, y: 4))
        number.autoresizingMask = .minXMargin
        number.setAccessibilityLabel(localized("Версия ", "Version ") + version)
        footer.addSubview(author)
        footer.addSubview(number)

        let item = NSMenuItem(title: credit, action: nil, keyEquivalent: "")
        item.isEnabled = false
        item.view = footer
        menu.addItem(.separator())
        menu.addItem(item)
    }

    @discardableResult
    private func add(
        _ title: String, _ action: MenuAction, symbol: String? = nil, detail: String? = nil,
        key: String = "", in parent: NSMenu? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selected(_:)), keyEquivalent: key)
        item.target = self
        item.identifier = .init(action.rawValue)
        if let symbol { setSymbol(symbol, for: item) }
        if #available(macOS 14.4, *) { item.subtitle = detail }
        item.toolTip = detail
        (parent ?? menu).addItem(item)
        return item
    }

    private func setSymbol(_ symbol: String, for item: NSMenuItem) {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        #if compiler(>=6.4)
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        #endif
    }

    @objc private func selected(_ item: NSMenuItem) {
        guard item.isEnabled, let id = item.identifier?.rawValue, let action = MenuAction(rawValue: id) else { return }
        onAction?(action)
    }
}

@MainActor
private final class CameraButton: NSButton {
    private let activate: () -> Void
    private var hovered = false {
        didSet { needsDisplay = true }
    }

    init(state: MenuState, activate: @escaping () -> Void) {
        self.activate = activate
        let heading = NSTextField(labelWithString: state.title)
        heading.font = .systemFont(ofSize: 14, weight: .semibold)
        heading.textColor = .labelColor
        heading.sizeToFit()
        let detail = NSTextField(labelWithString: state.detail)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.sizeToFit()
        let width = max(254, 67 + max(heading.frame.width, detail.frame.width))
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 54))
        autoresizingMask = [.width]
        title = ""
        isBordered = false
        isEnabled = !state.busy
        target = self
        action = #selector(press)
        setButtonType(.momentaryChange)
        let warning =
            state.camera.activity == .active || state.restrictionLost
            || (state.camera.policy == .denied && !state.camera.isBlocked && state.camera.activity != .checking)
        let blocked = state.camera.isBlocked
        let camera = NSImageView(frame: NSRect(x: 10, y: 8, width: 38, height: 38))
        let color: NSColor = warning ? .systemOrange : (blocked ? .systemBlue : .systemGray)
        let symbol = blocked ? "video.slash.circle.fill" : "video.circle.fill"
        let config = NSImage.SymbolConfiguration(pointSize: 32, weight: .regular)
            .applying(.init(paletteColors: [.white, color]))
        camera.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config)
        camera.imageScaling = .scaleProportionallyUpOrDown
        heading.setFrameOrigin(NSPoint(x: 54, y: isFlipped ? 9 : 27))
        detail.setFrameOrigin(NSPoint(x: 54, y: isFlipped ? 28 : 10))
        for view in [camera, heading, detail] as [NSView] {
            view.setAccessibilityElement(false)
            view.alphaValue = state.busy ? 0.55 : 1
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(state.title + ". " + state.detail)
        setAccessibilityHelp(state.camera.summary)
        addTrackingArea(
            NSTrackingArea(
                rect: .zero,
                options: [
                    .inVisibleRect, .mouseEnteredAndExited,
                    .activeAlways, .enabledDuringMouseDrag,
                ],
                owner: self, userInfo: nil))
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        if isEnabled && (hovered || isHighlighted || enclosingMenuItem?.isHighlighted == true) {
            NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.14 : 0.075).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 1), xRadius: 10, yRadius: 10).fill()
        }
    }

    @objc private func press() {
        if isEnabled { activate() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}
