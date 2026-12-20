import AppKit

@MainActor
final class StatusMenu: NSObject {
    let menu = NSMenu(title: "ShutterKey")
    var onAction: ((MenuAction) -> Void)?
    var onShortcut: (() -> Bool)?
    private weak var statusItem: NSStatusItem?
    private let settings = NSMenu(title: localized("Настройки", "Settings"))
    private let cameraItem = NSMenuItem()
    private let updateItem = NSMenuItem()
    private let loginItem = NSMenuItem()
    private let automatic = NSMenuItem()
    private let icons = NSMenuItem()
    private let message = NSMenuItem()
    private let warning = NSTextField(wrappingLabelWithString: "")
    private var commands: [MenuAction: NSMenuItem] = [:]
    private lazy var cameraButton = CameraButton { [weak self] in self?.pressCamera() }
    private lazy var updateButton = UpdateButton { [weak self] in
        guard let self else { return }
        self.selected(self.updateItem)
    }
    private var opening = false
    private var closing = false
    private var updateSelected = false
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
        super.init()
        menu.autoenablesItems = false
        menu.minimumWidth = MenuButton.width + 12
        menu.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) { menu.automaticallyInsertsWritingToolsItems = false }
    }

    func attach(to item: NSStatusItem) {
        statusItem = item
        (NSApp as? MenuApplication)?.statusMenu = self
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
                self.closing = false
                self.updateSelected = false
                guard let item = self.statusItem, item.menu == nil, let button = item.button else { return }
                item.menu = self.menu
                button.performClick(nil)
            }
        }
    }

    static func isShortcut(event: NSEvent.EventType?, buttons: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        event == .leftMouseDown && buttons == 1
            && modifiers.intersection([.option, .command, .control, .shift]) == .option
    }

    @objc private func clicked() {
        let shortcut = Self.isShortcut(
            event: NSApp.currentEvent?.type, buttons: NSEvent.pressedMouseButtons, modifiers: NSEvent.modifierFlags)
        if shortcut, onShortcut?() == true { return }
        show()
    }

    func handleKey(_ event: NSEvent) -> Bool {
        guard cameraButton.window?.isVisible == true, [36, 76, 49].contains(event.keyCode),
            event.modifierFlags.intersection([.option, .command, .control, .shift]).isEmpty
        else { return false }
        if closing { return true }
        let target = menu.highlightedItem ?? (updateSelected ? updateItem : cameraItem)
        guard target === cameraItem || target === updateItem else { return false }
        if target.isEnabled && !event.isARepeat {
            if target === cameraItem { pressCamera() } else { selected(updateItem) }
        }
        return true
    }

    private func pressCamera() {
        guard !closing, cameraItem.isEnabled, let action = command(cameraItem) else { return }
        closing = cameraButton.window?.isVisible == true
        menu.cancelTracking()
        onAction?(action)
    }

    static func statusImage(
        _ indicator: StatusIndicator, cameraIcons: Bool = false,
        highContrast: Bool = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    ) -> NSImage? {
        guard let power = powerImage(blocked: true) else { return nil }
        if indicator == .blocked && !cameraIcons { return power }
        if indicator == .off && !cameraIcons && !highContrast { return powerImage(blocked: false) }
        let name: String =
            switch indicator {
            case .blocked: "video.slash"
            case .off: cameraIcons ? "video" : "circle"
            case .active: "video.fill"
            case .activeWarning: "video.badge.exclamationmark"
            case .warning: "exclamationmark.triangle"
            case .checking: "clock"
            }
        let symbol =
            (NSImage(systemSymbolName: name, accessibilityDescription: nil)
            ?? NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil))?
            .withSymbolConfiguration(.init(pointSize: 14, weight: highContrast ? .bold : .semibold))
        guard let symbol else { return nil }
        let image = NSImage(size: power.size, flipped: false) { rect in
            let factor = min(rect.width / symbol.size.width, rect.height / symbol.size.height, 1)
            let size = NSSize(width: symbol.size.width * factor, height: symbol.size.height * factor)
            symbol.draw(
                in: NSRect(
                    x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                    width: size.width, height: size.height))
            return true
        }
        image.isTemplate = true
        image.alignmentRect = power.alignmentRect
        return image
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
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let tint =
                dark
                ? NSColor(srgbRed: 1, green: 0.62, blue: 0.64, alpha: 1)
                : NSColor(srgbRed: 0.78, green: 0.35, blue: 0.38, alpha: 1)
            tint.setStroke()
            circle.stroke()
            return true
        }
        ring.alignmentRect = power.alignmentRect
        ring.isTemplate = false
        return ring
    }

    private func buildMenu() {
        settings.autoenablesItems = false
        settings.allowsContextMenuPlugIns = false
        if #available(macOS 15.2, *) { settings.automaticallyInsertsWritingToolsItems = false }
        cameraItem.view = cameraButton
        menu.addItem(cameraItem)
        menu.addItem(.separator())
        add(localized("Отменить ожидание", "Stop Waiting"), .cancelWaiting, symbol: "xmark.circle")
        add(localized("Открыть профиль заново", "Open Profile Again"), .reopenProfile, symbol: "arrow.clockwise")
        setSymbol("arrow.right.to.line", for: loginItem)
        menu.addItem(loginItem)
        add(localized("Разрешить в macOS…", "Allow in System Settings…"), .approveLogin, symbol: "arrow.up.forward")
        let preferences = NSMenuItem(title: settings.title, action: nil, keyEquivalent: "")
        setSymbol("gearshape", for: preferences)
        preferences.submenu = settings
        menu.addItem(preferences)
        settings.addItem(automatic)
        automatic.toolTip = localized(
            "Раз в сутки проверять обновления и устанавливать их с перезапуском ShutterKey",
            "Check daily, install updates and restart ShutterKey")
        add(localized("Обновить сведения о версии", "Refresh Update Offer"), .refreshUpdates, in: settings)
        settings.addItem(icons)
        settings.addItem(.separator())
        add(localized("Управление профилями…", "Profiles…"), .profiles, in: settings)
        add(localized("Доступ к камере…", "Camera Access…"), .cameraSettings, in: settings)
        add(localized("Экранное время…", "Screen Time…"), .screenTime, in: settings)
        updateItem.view = updateButton
        menu.addItem(updateItem)
        add(
            localized("Восстановить предыдущую версию…", "Restore Previous Version…"), .restore,
            symbol: "arrow.uturn.backward")
        menu.addItem(.separator())
        let quit = add(localized("Выйти из ShutterKey", "Quit ShutterKey"), .quit, symbol: "power", key: "q")
        quit.toolTip = localized(
            "Подтвердите выход с помощью Touch ID или пароля Mac.", "Confirm with Touch ID or your Mac password.")
        warning.font = .systemFont(ofSize: 12)
        warning.textColor = .labelColor
        warning.frame = NSRect(x: 12, y: 3, width: MenuButton.width - 24, height: 34)
        warning.autoresizingMask = .width
        let box = NSView(frame: NSRect(x: 0, y: 0, width: MenuButton.width, height: 40))
        box.autoresizingMask = .width
        box.addSubview(warning)
        message.view = box
        menu.addItem(message)
        add(localized("Закрыть сообщение", "Dismiss Message"), .dismiss, symbol: "xmark.circle")
        addFooter()
    }

    func update(_ state: MenuState) {
        if menu.items.isEmpty { buildMenu() }
        for item in menu.items + settings.items where item.action != nil || item.submenu != nil {
            item.isEnabled = !state.busy
        }
        configure(cameraItem, title: state.title, action: state.primary, enabled: !state.busy)
        cameraButton.display(state)
        let removalHelp = localized(
            "На Mac с настроенным Touch ID нужен отпечаток. В остальных случаях используйте пароль Mac.",
            "Use your fingerprint if Touch ID is set up. Otherwise use your Mac password.")
        cameraButton.toolTip = state.primary == .manage ? removalHelp : state.camera.summary
        cameraButton.setAccessibilityHelp(cameraButton.toolTip)
        showCommand(.cancelWaiting, when: state.waiting || state.progress == .delayed)
        showCommand(.reopenProfile, when: state.progress == .waiting)
        let login = state.login
        let pending = login == .needsApproval
        let loginTitle =
            pending
            ? localized("Автозапуск ждёт разрешения", "Open at Login Pending")
            : localized("Запускать при входе", "Open at Login")
        configure(
            loginItem, title: loginTitle,
            action: login == .unavailable ? .approveLogin : (login == .off ? .enableLogin : .disableLogin),
            enabled: !state.busy)
        loginItem.state = pending ? .mixed : (login == .enabled ? .on : .off)
        updateButton.alignWithItems(showingCheckmark: loginItem.state != .off)
        loginItem.toolTip = pending ? localized("Отменить регистрацию", "Cancel Registration") : nil
        showCommand(.approveLogin, when: pending)
        configure(
            automatic, title: localized("Обновляться автоматически", "Update Automatically"),
            action: state.automaticUpdates ? .disableAutomatic : .enableAutomatic, enabled: !state.busy)
        automatic.state = state.automaticUpdates ? .on : .off
        configure(
            icons, title: localized("Значки камеры в строке меню", "Camera Icons in Menu Bar"),
            action: state.cameraIcons ? .powerIcons : .cameraIcons, enabled: !state.busy)
        icons.state = state.cameraIcons ? .on : .off
        displayUpdate(state.update, enabled: !state.busy, canRestore: state.canRestore)
        warning.stringValue = state.notice ?? ""
        message.setAccessibilityLabel(warning.stringValue)
        message.isHidden = state.notice == nil
        message.isEnabled = false
        commands[.dismiss]?.isHidden = state.notice == nil
        for item in menu.items where item.isHidden { item.isEnabled = false }
    }

    private func showCommand(_ action: MenuAction, when visible: Bool) {
        guard let item = commands[action] else { return }
        // Defer insertions and removals above the update row until tracking ends.
        if cameraButton.window?.isVisible != true { item.isHidden = !visible }
        if !visible { item.isEnabled = false }
    }

    func displayUpdate(_ value: UpdateState, enabled: Bool, canRestore: Bool = false) {
        let recovery = value == .failed(.recovery)
        commands[.restore]?.isHidden = !recovery || !canRestore
        commands[.restore]?.isEnabled = enabled && recovery && canRestore
        commands[.refreshUpdates]?.isEnabled =
            enabled && !recovery && !value.animates && value != .waiting && value != .restored
        // Disabling a highlighted NSMenuItem clears keyboard focus. Its embedded button
        // and the action handler still reject repeated checks while waiting for GitHub.
        configure(
            updateItem, title: value.title, action: recovery ? .revealBackup : .updates,
            enabled: enabled && (value.actionable || (value == .checking && menu.highlightedItem === updateItem)))
        updateItem.toolTip = value.help
        updateButton.display(value, enabled: enabled)
    }

    func highlight(_ item: NSMenuItem?) {
        if let item { updateSelected = item === updateItem }
        cameraButton.menuHighlight = item === cameraItem
        updateButton.menuHighlight = item === updateItem
    }

    private func configure(_ item: NSMenuItem, title: String, action: MenuAction?, enabled: Bool) {
        if item.title != title { item.title = title }
        item.identifier = action.map { .init($0.rawValue) }
        item.target = self
        item.action = action == nil ? nil : #selector(selected(_:))
        item.isEnabled = enabled && action != nil
    }

    private func addFooter() {
        guard let credit = bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String,
            let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return }
        let footer = NSView(frame: NSRect(x: 0, y: 0, width: MenuButton.width, height: 22))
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
        _ title: String, _ action: MenuAction, symbol: String? = nil,
        key: String = "", in parent: NSMenu? = nil
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(selected(_:)), keyEquivalent: key)
        item.target = self
        item.identifier = .init(action.rawValue)
        if let symbol { setSymbol(symbol, for: item) }
        commands[action] = item
        (parent ?? menu).addItem(item)
        return item
    }

    private func setSymbol(_ symbol: String, for item: NSMenuItem) {
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        #if compiler(>=6.4)
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        #endif
    }

    private func command(_ item: NSMenuItem) -> MenuAction? {
        guard item.isEnabled, !item.isHidden, let id = item.identifier?.rawValue else { return nil }
        return MenuAction(rawValue: id)
    }

    @objc private func selected(_ item: NSMenuItem) {
        if item === updateItem && !updateButton.isEnabled { return }
        guard let action = command(item) else { return }
        updateSelected = item === updateItem
        onAction?(action)
    }
}
