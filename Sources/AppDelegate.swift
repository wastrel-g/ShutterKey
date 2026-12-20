import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let camera: CameraMonitor
    private let gate: OwnerGate
    private let preferences: UserDefaults
    private let controls: StatusMenu
    private var expectsRestriction: Bool {
        get { preferences.bool(forKey: "expectsRestriction") }
        set {
            if newValue != expectsRestriction { preferences.set(newValue, forKey: "expectsRestriction") }
        }
    }
    private var item: NSStatusItem?
    private var pendingUntil: Date?
    private var busy = false {
        didSet { if tracking { controls.update(state) } }
    }
    private var approvedQuit = false
    private var notice: String?
    private var tracking = false
    private var openedBlocked = false
    private let updates: UpdateController

    init(
        gate: OwnerGate = OwnerGate(), camera: CameraMonitor = CameraMonitor(),
        controls: StatusMenu = StatusMenu(), preferences: UserDefaults = .standard,
        updates: UpdateController? = nil
    ) {
        self.gate = gate
        self.camera = camera
        self.controls = controls
        self.preferences = preferences
        self.updates = updates ?? UpdateController(preferences: preferences)
        super.init()
        controls.menu.delegate = self
        controls.onAction = { [weak self] action in self?.perform(action) }
        controls.onShortcut = { [weak self] in
            guard let self, !self.busy, !self.updates.installing else { return false }
            let displayed = self.state.shortcut
            self.camera.refresh()
            guard let action = self.state.shortcut, action == displayed else { return false }
            self.perform(action)
            return true
        }
        camera.onChange = { [weak self] value in self?.receive(value) }
        self.updates.canInstall = { [weak self] in
            guard let self else { return false }
            return !self.busy && !self.gate.busy && (self.pendingUntil ?? .distantPast) <= Date()
        }
        self.updates.onChange = { [weak self] value in
            guard let self, self.tracking else { return }
            self.controls.displayUpdate(value, enabled: !self.busy)
        }
        self.updates.onRelaunch = { [weak self] in
            guard let self, self.updates.installing else { return }
            self.approvedQuit = true
            NSApp.terminate(nil)
            self.approvedQuit = false
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        controls.attach(to: item)
        camera.start()
        receive(camera.state)
        updates.scheduleNextCheck()

        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(refresh), name: event, object: nil)
        }
        workspace.addObserver(
            self, selector: #selector(appDeactivated(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        // Respect changes the user made after installation.
        if CommandLine.arguments.dropFirst().contains("--enable-login"),
            !preferences.bool(forKey: "loginConfigured"), LoginState.current == .off
        {
            setLogin(true)
        }
        if notice != nil || (!preferences.bool(forKey: "shownMenu") && LoginState.current != .enabled) {
            showMenu()
        }
    }

    private var state: MenuState {
        MenuState(
            camera: camera.state, login: .current,
            includeLogin: !preferences.bool(forKey: "loginConfigured"),
            pending: (pendingUntil ?? .distantPast) > Date(), busy: busy || updates.installing, notice: notice,
            expectsRestriction: expectsRestriction, update: updates.state, automaticUpdates: updates.automatic,
            allowsUnblock: !tracking || openedBlocked)
    }

    private func receive(_ value: CameraState) {
        if !value.isBlocked { openedBlocked = false }
        if value.policy == .denied {
            pendingUntil = nil
            expectsRestriction = true
        }
        if tracking { controls.update(state) }
        guard let button = item?.button else { return }
        button.image = StatusMenu.powerImage(blocked: value.isBlocked)
        let warning =
            value.policy == .unmanaged && expectsRestriction
            ? localized("Системный запрет снят. ", "Camera restriction removed. ") : ""
        let label = "ShutterKey. " + warning + value.summary
        button.toolTip =
            label + "\n"
            + localized(
                "Правый клик или ⌥ + клик для быстрого доступа", "Right-click or ⌥-click for quick access")
        button.setAccessibilityLabel(label)
    }

    @objc private func appDeactivated(_ notification: Notification) {
        let previous = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if previous?.bundleIdentifier == "com.apple.systempreferences" { refresh() }
    }

    @objc private func refresh() { camera.refreshAfterChange() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMenu()
        return false
    }

    private func showMenu() {
        guard !tracking, !busy, !updates.installing else { return }
        controls.show()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard !tracking else { return }
        camera.refresh(recheck: true)
        if LoginState.current == .enabled && !preferences.bool(forKey: "loginConfigured") {
            preferences.set(true, forKey: "loginConfigured")
        }
        controls.update(state)
    }

    func menuWillOpen(_ menu: NSMenu) {
        // A button under the pointer must never turn into an unblock action.
        openedBlocked = camera.state.isBlocked
        tracking = true
        updates.menuWillOpen()
        if !preferences.bool(forKey: "shownMenu") { preferences.set(true, forKey: "shownMenu") }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        controls.highlightUpdate(item)
    }

    func menuDidClose(_ menu: NSMenu) {
        tracking = false
        openedBlocked = false
        item?.menu = nil
        updates.menuDidClose()
    }

    private func perform(_ action: MenuAction) {
        guard !busy, !updates.installing else { return }
        if action != .updates {
            notice = nil
            camera.refresh()
        }
        let current = state
        switch action {
        case .quit:
            NSApp.terminate(nil)
        case .block, .reopenProfile:
            guard current.camera.policy != .denied else {
                showMenu()
                return
            }
            if current.combineSetup { setLogin(true, showApproval: false) }
            beginInstall()
        case .resumeInstall:
            if current.camera.policy == .denied { showMenu() } else { open(.profiles) }
        case .verify:
            camera.refreshAfterChange()
        case .manage:
            guard current.primary == .manage else {
                showMenu()
                return
            }
            removeRestriction()
        case .login:
            if current.login == .enabled {
                authorize(.disableLogin) { [weak self] in self?.setLogin(false) }
            } else {
                setLogin(true)
                if notice != nil { showMenu() }
            }
        case .approveLogin:
            SMAppService.openSystemSettingsLoginItems()
        case .cameraSettings: open(.camera)
        case .screenTime: open(.screenTime)
        case .automaticUpdates:
            updates.setAutomatic(!updates.automatic)
        case .updates: updates.activate()
        case .dismiss: break
        }
    }

    private func removeRestriction() {
        busy = true
        Task {
            guard await camera.verifyRestriction() else {
                busy = false
                showMenu()
                return
            }
            let result = await ProfileRemoval.remove(gate: gate, isVerified: { self.camera.state.isBlocked })
            if result == .removed { expectsRestriction = false }
            busy = false
            camera.refreshAfterChange()
            receive(camera.state)
            switch result {
            case .removed, .cancelled: break
            case .authenticationFailed:
                notice = localized("macOS не подтвердила личность", "Authentication failed")
                showMenu()
            case .useSettings:
                notice = localized(
                    "Управление этим профилем доступно в macOS", "Manage this profile in System Settings")
                open(.profiles)
            case .failed:
                notice = localized(
                    "macOS не сняла запрет. Проверьте профиль", "Could not remove the restriction. Check the profile.")
                open(.profiles)
            case .stillRestricted:
                notice = localized("macOS пока не подтвердила снятие запрета", "macOS has not confirmed removal yet")
                showMenu()
            }
        }
    }

    private func beginInstall() {
        busy = true
        Task {
            do {
                try await SystemActions.presentProfile()
                busy = false
                camera.refreshAfterChange()
                guard camera.state.policy != .denied else { return }
                pendingUntil = Date().addingTimeInterval(8 * 60)
                open(.profiles)
            } catch {
                busy = false
                notice = error.localizedDescription
                showMenu()
            }
        }
    }

    private func open(_ pane: SystemActions.Pane) {
        do { try SystemActions.open(pane) } catch {
            notice = error.localizedDescription
            showMenu()
        }
    }

    private func setLogin(_ enabled: Bool, showApproval: Bool = true) {
        preferences.set(true, forKey: "loginConfigured")
        do {
            try SystemActions.changeLogin(enabled: enabled)
            if showApproval && enabled && LoginState.current == .needsApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch { notice = error.localizedDescription }
    }

    private func authorize(_ action: ProtectedAction, completion: @escaping () -> Void) {
        busy = true
        Task {
            let approval = await gate.request(action)
            busy = false
            if approval == .granted { completion() }
            if approval == .failed { notice = localized("macOS не подтвердила личность", "Authentication failed") }
            if notice != nil { showMenu() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if approvedQuit || SystemActions.isEndingSession(NSAppleEventManager.shared().currentAppleEvent) {
            return .terminateNow
        }
        guard !busy, !updates.installing else { return .terminateCancel }
        // Retry after authentication to avoid the nested run loop of terminateLater.
        authorize(.quit) { [weak self] in
            guard let self else { return }
            self.approvedQuit = true
            defer { self.approvedQuit = false }
            sender.terminate(nil)
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        updates.stop()
        camera.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
