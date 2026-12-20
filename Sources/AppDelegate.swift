import AppKit
import ServiceManagement

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let camera: CameraMonitor
    private let gate: OwnerGate
    private let preferences: UserDefaults
    private let controls: StatusMenu
    private let profiles: ProfileSession
    private let login: LoginService
    private let presentProfile: @MainActor () async throws -> Void
    private let openPane: @MainActor (SystemActions.Pane) throws -> Void
    private let updates: UpdateController
    private let launch: UpdateLaunch?
    private var item: NSStatusItem?
    private var busy = false {
        didSet { redraw() }
    }
    private var approvedQuit = false
    private var notice: String?
    private var tracking = false
    private var openedBlocked = false
    private var lastUpdate = UpdateState.idle

    init(
        gate: OwnerGate = OwnerGate(), camera: CameraMonitor = CameraMonitor(),
        controls: StatusMenu = StatusMenu(), preferences: UserDefaults = .standard,
        updates: UpdateController? = nil, profiles: ProfileSession? = nil,
        login: LoginService = SMAppService.mainApp,
        presentProfile: @escaping @MainActor () async throws -> Void = SystemActions.presentProfile,
        openPane: @escaping @MainActor (SystemActions.Pane) throws -> Void = SystemActions.open,
        launch: UpdateLaunch? = nil
    ) {
        self.gate = gate
        self.camera = camera
        self.controls = controls
        self.preferences = preferences
        self.updates = updates ?? UpdateController(preferences: preferences)
        self.profiles = profiles ?? ProfileSession(preferences: preferences)
        self.login = login
        self.presentProfile = presentProfile
        self.openPane = openPane
        self.launch = launch
        super.init()
        controls.menu.delegate = self
        controls.onAction = { [weak self] action in self?.perform(action) }
        controls.onShortcut = { [weak self] in
            guard let self, let displayed = self.state.shortcut else { return false }
            self.camera.refresh()
            guard self.state.shortcut == displayed else { return false }
            self.perform(displayed)
            return true
        }
        camera.onChange = { [weak self] value in self?.profiles.receive(value.policy) }
        self.profiles.onChange = { [weak self] in self?.redraw() }
        self.profiles.refreshCamera = { [weak camera] in camera?.refresh() }
        self.updates.canInstall = { [weak self] in
            guard let self else { return false }
            return !self.busy && !self.gate.busy && self.profiles.progress == .idle
        }
        self.updates.onChange = { [weak self] value in
            guard let self else { return }
            let previous = self.lastUpdate
            self.lastUpdate = value
            if case .downloading = previous, case .downloading = value {
                if self.tracking { self.controls.displayUpdate(value, enabled: !self.busy) }
            } else {
                self.redraw()
            }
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
        profiles.receive(camera.state.policy)
        controls.update(state)
        let workspace = NSWorkspace.shared.notificationCenter
        for event in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            workspace.addObserver(self, selector: #selector(refresh), name: event, object: nil)
        }
        workspace.addObserver(
            self, selector: #selector(appDeactivated(_:)),
            name: NSWorkspace.didDeactivateApplicationNotification, object: nil)
        workspace.addObserver(
            self, selector: #selector(redraw),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        let pending = launch != nil || UpdateFiles(Bundle.main.bundleURL).hasJournal
        busy = pending
        Task {
            if let launch {
                let deadline = ContinuousClock.now + .seconds(9)
                while !camera.hasSample || camera.state.activity == .checking {
                    guard ContinuousClock.now < deadline else { exit(EXIT_FAILURE) }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard item.button != nil, controls.menu.items.first?.view is CameraButton else { exit(EXIT_FAILURE) }
                do { try await launch.signalReady() } catch { exit(EXIT_FAILURE) }
            } else if pending, let recovery = await UpdateInstaller.recovery() {
                updates.requireRecovery(recovery)
            }
            busy = false
            updates.scheduleNextCheck()
            if updates.state == .failed(.recovery)
                || (!preferences.bool(forKey: "shownMenu") && LoginState(login.status) != .enabled)
            {
                showMenu()
            }
        }
    }

    private var state: MenuState {
        MenuState(
            camera: camera.state, login: LoginState(login.status), source: profiles.source,
            progress: profiles.progress, authorizing: busy, notice: notice,
            expectsRestriction: profiles.expectsRestriction,
            update: updates.state, automaticUpdates: updates.automatic, allowsUnblock: !tracking || openedBlocked,
            cameraIcons: preferences.bool(forKey: "cameraIcons"), canRestore: updates.canRestore)
    }

    @objc private func redraw() {
        let value = state
        if value.primary != .manage { openedBlocked = false }
        if tracking { controls.update(value) }
        guard let button = item?.button else { return }
        button.image = StatusMenu.statusImage(value.indicator, cameraIcons: value.cameraIcons)
        button.toolTip = value.statusHelp
        button.setAccessibilityLabel("ShutterKey. " + value.title + ". " + value.camera.summary)
    }

    @objc private func appDeactivated(_ notification: Notification) {
        let previous = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if previous?.bundleIdentifier == "com.apple.systempreferences" { refresh() }
    }

    @objc private func refresh() {
        camera.refreshAfterChange()
        profiles.receive(camera.state.policy, force: true)
    }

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
        camera.refresh()
        profiles.refreshSource()
        controls.update(state)
    }

    func menuWillOpen(_ menu: NSMenu) {
        // Never replace a safe action under the pointer with a removal request.
        openedBlocked = state.primary == .manage && camera.confirmed
        tracking = true
        updates.menuWillOpen()
        if !preferences.bool(forKey: "shownMenu") { preferences.set(true, forKey: "shownMenu") }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        controls.highlight(item)
    }

    func menuDidClose(_ menu: NSMenu) {
        tracking = false
        openedBlocked = false
        controls.highlight(nil)
        item?.menu = nil
        updates.menuDidClose()
        redraw()
    }

    private func perform(_ action: MenuAction) {
        guard !busy, !updates.installing else { return }
        let current = state
        switch action {
        case .quit: NSApp.terminate(nil)
        case .block, .reopenProfile:
            camera.refresh()
            guard camera.state.policy == .unmanaged, !current.removing,
                action == .block ? !current.waiting : current.waiting
            else {
                showMenu()
                return
            }
            beginInstall()
        case .resumeInstall:
            if current.waiting && current.camera.policy == .unmanaged { open(.profiles) }
        case .cancelWaiting: profiles.cancelWaiting()
        case .verify:
            guard current.primary == .verify else { return }
            refresh()
        case .manage:
            guard current.primary == .manage, camera.confirmed, let profile = profiles.source.owned else {
                showMenu()
                return
            }
            removeRestriction(profile)
        case .enableLogin:
            if current.login == .off { setLogin(true) }
        case .disableLogin:
            if current.login == .enabled || current.login == .needsApproval {
                authorize(.disableLogin) { [weak self] in self?.setLogin(false) }
            }
        case .approveLogin: SMAppService.openSystemSettingsLoginItems()
        case .cameraSettings: open(.camera)
        case .profiles: open(.profiles)
        case .screenTime: open(.screenTime)
        case .enableAutomatic, .disableAutomatic: updates.setAutomatic(action == .enableAutomatic)
        case .cameraIcons, .powerIcons: preferences.set(action == .cameraIcons, forKey: "cameraIcons")
        case .updates: updates.activate()
        case .refreshUpdates:
            updates.refreshOffer()
            showMenu()
        case .revealBackup:
            guard updates.state == .failed(.recovery) else { return }
            NSWorkspace.shared.activateFileViewerSelecting([UpdateInstaller.backup()])
        case .restore:
            guard updates.canRestore else { return }
            authorize(.restore) { [weak self] in self?.restoreBackup() }
        case .dismiss: notice = nil
        }
        redraw()
    }

    private func restoreBackup() {
        guard updates.canRestore else { return }
        busy = true
        Task {
            do {
                try await UpdateInstaller.restore()
                updates.restored()
            } catch {
                notice = localized(
                    "Не удалось вернуть версию. Обе копии сохранены.",
                    "Restore failed. Both copies have been retained.")
            }
            busy = false
            showMenu()
        }
    }

    private func removeRestriction(_ expected: CameraProfile) {
        busy = true
        Task {
            guard await camera.verifyRestriction() else {
                busy = false
                showMenu()
                return
            }
            let result = await ProfileRemoval.remove(
                expected, gate: gate, isVerified: { self.camera.confirmed && self.profiles.source.owned == expected },
                inspect: profiles.inspect)
            camera.refreshAfterChange()
            switch result {
            case .submitted, .uncertain: profiles.removalSubmitted(current: camera.state.policy)
            case .cancelled: break
            case .authentication(let approval): notice = approval.message
            case .changed:
                profiles.refreshSource(force: true)
                notice = localized(
                    "Профиль изменился. Проверьте управление профилями.",
                    "The profile changed. Check Profiles in Settings.")
            case .failed:
                notice = localized(
                    "macOS не сняла запрет. Проверьте управление профилями.",
                    "Removal failed. Check Profiles in Settings.")
            }
            busy = false
            if notice != nil || result == .uncertain { showMenu() }
        }
    }

    private func beginInstall() {
        busy = true
        Task {
            do {
                try await presentProfile()
                camera.refreshAfterChange()
                if camera.state.policy != .denied {
                    profiles.waitForInstallation()
                    open(.profiles)
                }
            } catch {
                notice = error.localizedDescription
            }
            busy = false
            if notice != nil { showMenu() }
        }
    }

    private func open(_ pane: SystemActions.Pane) {
        do { try openPane(pane) } catch {
            notice = error.localizedDescription
            showMenu()
        }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            try SystemActions.changeLogin(enabled: enabled, service: login)
            preferences.set(enabled, forKey: "loginRequested")
            preferences.set(true, forKey: "loginConfigured")
        } catch { notice = error.localizedDescription }
        redraw()
        if notice != nil || LoginState(login.status) == .needsApproval { showMenu() }
    }

    private func authorize(_ action: ProtectedAction, completion: @escaping () -> Void) {
        busy = true
        Task {
            let approval = await gate.request(action)
            busy = false
            if approval == .granted { completion() }
            if let message = approval.message {
                notice = message
                redraw()
            }
            if notice != nil { showMenu() }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if approvedQuit || SystemActions.isEndingSession(NSAppleEventManager.shared().currentAppleEvent) {
            return .terminateNow
        }
        guard !busy, !updates.installing else { return .terminateCancel }
        authorize(.quit) { [weak self] in
            guard let self else { return }
            self.approvedQuit = true
            defer { self.approvedQuit = false }
            sender.terminate(nil)
        }
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        profiles.stop()
        updates.stop()
        camera.stop()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }
}
