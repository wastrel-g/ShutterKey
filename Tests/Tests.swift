import AppKit
import LocalAuthentication
import ServiceManagement

@main
struct Tests {
    @MainActor static func main() {
        let app = NSApplication.shared
        let driver = TestDriver()
        app.setActivationPolicy(.prohibited)
        app.delegate = driver
        DispatchQueue.global().asyncAfter(deadline: .now() + 45) {
            print("FAIL: application quit did not finish")
            exit(1)
        }
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
final class FakeLogin: LoginService {
    var status: SMAppService.Status = .notFound
    var next: SMAppService.Status = .enabled
    var registrationCount = 0
    var removalCount = 0
    func register() throws {
        registrationCount += 1
        status = next
        if status == .requiresApproval { throw CocoaError(.userCancelled) }
    }
    func unregister() throws {
        removalCount += 1
        status = .notRegistered
    }
}

@MainActor
final class TestDriver: NSObject, NSApplicationDelegate {
    private var checks = 0
    private var quitAttempts = 0
    private var subject: AppDelegate?

    func check(_ success: Bool, _ message: String, line: Int = #line) {
        guard success else {
            print("FAIL at line \(line): \(message)")
            exit(1)
        }
        checks += 1
    }

    func waitFor(_ condition: () async -> Bool, line: Int = #line) async {
        let deadline = ContinuousClock.now + .seconds(3)
        while ContinuousClock.now < deadline {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        check(false, "state transition timed out", line: line)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let gate = OwnerGate { [unowned self] action in
            check(action == .quit, "quit authorization")
            quitAttempts += 1
            if quitAttempts == 1 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { NSApp.terminate(nil) }
                return .cancelled
            }
            return .granted
        }
        subject = AppDelegate(gate: gate, login: FakeLogin())
        Task {
            do {
                try bundle()
                try await updates()
                policy()
                try await cameraRegressions()
                switching()
                await delayedPolicy()
                await staleCameraList()
                await interruptedVerification()
                await installationInOpenMenu()
                try login()
                try menu()
                await authorization()
                try profiles()
                await removal()
                try await profileTransitions()
                let app = Bundle(path: CommandLine.arguments[1])!
                let monitor = CameraMonitor(verify: { await CameraVerification.check(bundle: app) })
                monitor.start()
                monitor.start()
                let blocked = await monitor.verifyRestriction()
                check(monitor.state.policy == CameraPolicy.read(), "live policy")
                check(blocked == (CameraVerification.inspect() == .hidden), "fresh process agrees with live policy")
                print("Local read-only check:", monitor.state.summary)
                monitor.stop()
                monitor.stop()
                DispatchQueue.main.async { NSApp.terminate(nil) }
            } catch {
                print("FAIL: \(error)")
                exit(1)
            }
        }
    }

    private func switching() {
        var state = MenuState(camera: .init(policy: .unmanaged, activity: .idle), login: .enabled)
        let off = localized("Блокировка выключена", "Camera block off")
        check(state.title == off && state.shortcut == .block, "unrestricted camera")
        state.camera.activity = .unavailable
        check(state.title == off && !state.camera.isBlocked, "empty list alone says nothing about hardware")
        check(state.shortcut == .block, "can block before devices reappear")
        state.progress = .waiting
        check(state.title == localized("Ожидание установки", "Waiting for installation"), "profile pending")
        check(state.hint.contains(localized("Загружено", "Downloaded")), "point to the downloaded profile")
        check(state.shortcut == .resumeInstall, "resume without loading a second profile")
        state.camera.policy = .denied
        check(state.camera.isBlocked && state.shortcut == nil, "pending installation cannot trigger removal")
        state.progress = .idle
        state.source = .owned(.current)
        check(state.shortcut == .manage, "verified block can be lifted")
        state.authorizing = true
        check(state.shortcut == nil, "no interaction during approval")
        state.authorizing = false
        state.notice = "Retry"
        check(state.shortcut == nil, "read the error before retrying")
        state.notice = nil
        state.camera.policy = .unmanaged
        check(state.title == off && state.primary == .block, "profile removed before devices return")
        state.camera.activity = .idle
        check(state.title == off, "device reappears after removal")
        state.camera.policy = .denied
        check(
            state.primary == .verify && state.shortcut == nil && !state.camera.isBlocked,
            "visible device only permits verification")
        state.camera.activity = .unavailable
        check(
            state.camera.isBlocked && state.title == localized("Камера заблокирована", "Camera blocked"),
            "device list catches up after reinstall")
        state.camera.policy = .unverified
        check(state.shortcut == nil && !state.camera.isBlocked, "unknown policy requires a menu")
        state.camera.policy = .unmanaged
        state.login = .off
        check(state.shortcut == .block, "profile setup is independent from login")
    }

    private func delayedPolicy() async {
        var policy = CameraPolicy.unmanaged
        let monitor = CameraMonitor(readPolicy: { policy }, activity: { .idle }, verify: { .hidden })
        monitor.start()
        check(monitor.state.policy == .unmanaged, "initial camera preference")
        await withCheckedContinuation { ready in
            monitor.onChange = { state in
                guard state.policy == .denied else { return }
                monitor.onChange = nil
                ready.resume()
            }
            monitor.refreshAfterChange(delays: [.zero])
            policy = .denied
        }
        check(monitor.state.policy == .denied, "late change without a second event")
        monitor.refreshAfterChange(delays: [.zero])
        monitor.stop()
        policy = .unmanaged
        await Task.yield()
        check(monitor.state.policy == .denied, "ignore a scheduled refresh after stop")
    }

    private func staleCameraList() async {
        var policy = CameraPolicy.unmanaged
        var activity = CameraActivity.idle
        @MainActor final class Probe {
            var answer = CameraVerification.hidden
            var calls = 0
        }
        let probe = Probe()
        let monitor = CameraMonitor(
            readPolicy: { policy }, activity: { activity },
            verify: {
                probe.calls += 1
                return probe.answer
            })
        monitor.start()
        defer { monitor.stop() }
        check(monitor.state.policy == .unmanaged && probe.calls == 0, "no child process while unrestricted")
        policy = .denied
        await withCheckedContinuation { ready in
            monitor.onChange = { state in
                guard state.activity != .checking else { return }
                monitor.onChange = nil
                ready.resume()
            }
            monitor.refresh()
            let pending = MenuState(camera: monitor.state, login: .enabled)
            check(pending.camera.activity == .checking, "installation starts verification automatically")
            check(pending.primary == nil && pending.shortcut == nil, "checking cannot prompt for removal")
        }
        check(monitor.state.isBlocked, "confirm the new restriction without another click")
        for _ in 0..<4 { monitor.refresh() }
        check(monitor.state.isBlocked && probe.calls == 1, "stale readings cannot reverse a confirmed block")
        let openMenu = MenuState(camera: monitor.state, login: .enabled, source: .owned(.current), allowsUnblock: false)
        check(openMenu.primary == nil && openMenu.shortcut == nil, "do not change an open button to removal")
        probe.answer = .visible
        check(await !monitor.verifyRestriction(), "a fresh visible device prevents confirmation")
        check(monitor.state.activity == .idle, "visible camera stays unverified")
        probe.answer = .inconclusive
        activity = .unavailable
        check(await !monitor.verifyRestriction(), "an old empty inventory cannot confirm an unreadable result")
        check(monitor.state.activity == .unknown, "failed probe has no authority")
        probe.answer = .hidden
        activity = .active
        check(await !monitor.verifyRestriction(), "active capture wins over an empty inventory")
        check(monitor.state.activity == .active, "activity is visible")
        policy = .unmanaged
        activity = .unavailable
        check(await !monitor.verifyRestriction(), "removal wins over a stale empty list")
        check(monitor.state.policy == .unmanaged, "unrestricted after removal")
        policy = .denied
        check(await monitor.verifyRestriction(), "verify again on reinstall")
        monitor.stop()
        check(await !monitor.verifyRestriction(), "a stopped monitor cannot approve removal")
    }

    private func interruptedVerification() async {
        var policy = CameraPolicy.denied
        var pending: CheckedContinuation<CameraVerification, Never>?
        let monitor = CameraMonitor(
            readPolicy: { policy }, activity: { .idle },
            verify: { await withCheckedContinuation { pending = $0 } })
        monitor.start()
        defer { monitor.stop() }
        let checking = Task { await monitor.verifyRestriction() }
        while pending == nil { await Task.yield() }
        policy = .unmanaged
        monitor.refresh()
        pending?.resume(returning: .hidden)
        check(await !checking.value && monitor.state.policy == .unmanaged, "ignore a stale process response")
    }

    private func installationInOpenMenu() async {
        let domain = "ShutterKeyTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        preferences.set(true, forKey: "loginConfigured")
        let app = Bundle(path: CommandLine.arguments[1])!
        let panel = StatusMenu(bundle: app)
        let menu = panel.menu
        var prompts = 0
        let gate = OwnerGate { _ in
            prompts += 1
            return .cancelled
        }
        var policy = CameraPolicy.unmanaged
        let liveRestriction = CameraPolicy.read() == .denied
        let monitor = CameraMonitor(
            readPolicy: { policy }, activity: { .idle },
            verify: { liveRestriction ? await CameraVerification.check(bundle: app) : .hidden })
        let profiles = ProfileSession(preferences: preferences, inspect: { .owned(.current) })
        defer { profiles.stop() }
        let delegate = AppDelegate(
            gate: gate, camera: monitor, controls: panel, preferences: preferences, profiles: profiles,
            login: FakeLogin())
        func action() -> String? { menu.items.first?.identifier?.rawValue }
        monitor.start()
        defer { monitor.stop() }
        delegate.menuNeedsUpdate(menu)
        delegate.menuWillOpen(menu)
        check(action() == "block", "start with a camera visible in the menu process")
        let staleHeader = menu.items[0].view as! NSButton
        policy = .denied
        monitor.refreshAfterChange()
        check(action() == nil, "a newly installed restriction is being checked")
        staleHeader.performClick(nil)
        (menu.items[0].view as! NSButton).performClick(nil)
        menu.performActionForItem(at: 0)
        check(panel.onShortcut?() == false, "quick action disabled while checking")
        let verified = await monitor.verifyRestriction()
        if !liveRestriction || CameraVerification.inspect() == .hidden {
            check(verified, "confirm an installed profile with a stale camera list in the menu process")
        }
        check(action() == (verified ? nil : "verify"), "no automatic removal under an open menu")
        check(
            !verified || staleHeader.accessibilityLabel()?.contains(localized("снова", "Reopen")) == true,
            "explain how to unblock")
        check(prompts == 0 && !gate.busy, "no authentication while confirming a new installation")
        check(preferences.bool(forKey: "expectsRestriction"), "track the installed restriction")
        delegate.menuDidClose(menu)
        delegate.menuNeedsUpdate(menu)
        delegate.menuWillOpen(menu)
        check(action() == (verified ? "manage" : "verify"), "only a reopened, verified menu offers removal")
        if verified {
            check(menu.items[0].title == localized("Камера заблокирована", "Camera blocked"), "confirmed title")
        }
        policy = .unmanaged
        monitor.refresh()
        check(action() == "block" && prompts == 0, "external change clears the removal route")
        delegate.menuDidClose(menu)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        subject?.applicationShouldTerminate(sender) ?? .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        check(quitAttempts == 2, "cancelled quit must keep the app running")
        print("\(checks) checks passed")
    }

    private func policy() {
        check(CameraPolicy.resolve(value: kCFBooleanFalse, forced: true) == .denied, "forced false")
        check(CameraPolicy.resolve(value: kCFBooleanFalse, forced: false) == .unverified, "local defaults")
        check(CameraPolicy.resolve(value: kCFBooleanTrue, forced: true) == .unmanaged, "forced true")
        check(CameraPolicy.resolve(value: nil, forced: false) == .unmanaged, "no policy")
        check(CameraPolicy.resolve(value: nil, forced: true) == .unverified, "unreadable policy")
        check(CameraPolicy.resolve(value: "false" as CFString, forced: true) == .unverified, "string is not a bool")
        check(CameraPolicy.resolve(value: NSNumber(value: 0), forced: true) == .unverified, "number is not a bool")
        check(CameraActivity.resolve(nil) == .unknown, "failed query")
        check(CameraActivity.resolve([]) == .unavailable, "no device")
        check(CameraActivity.resolve([false, false]) == .idle, "idle devices")
        check(CameraActivity.resolve([nil, false]) == .unknown, "partial query")
        check(CameraActivity.resolve([nil, false, true]) == .active, "activity takes precedence")
        var history = MenuState(
            camera: .init(policy: .denied, activity: .unavailable), login: .off,
            source: .owned(.current), expectsRestriction: true)
        check(!history.restrictionLost && history.camera.isBlocked, "verified system restriction")
        history.camera.activity = .unknown
        check(
            !history.camera.isBlocked && !history.title.contains(localized("заблокирована", "blocked")),
            "unreadable inventory")
        history.camera.activity = .idle
        check(
            !history.camera.isBlocked && !history.title.contains(localized("заблокирована", "blocked")),
            "devices still visible")
        history.camera.policy = .unmanaged
        check(history.restrictionLost && history.primary == .block, "loss of the previous policy")
        check(
            history.title.contains(localized("снят", "removed"))
                && history.detail.contains(localized("Установить", "Install")), "loss warning")
        history.expectsRestriction = false
        check(!history.restrictionLost && !history.camera.isBlocked, "local history cannot fake a lock")
        history.camera = .init(policy: .denied, activity: .unavailable)
        check(history.camera.isBlocked, "cleared preferences cannot remove system protection")
        for policy in [CameraPolicy.denied, .unmanaged, .unverified] {
            for activity in [CameraActivity.idle, .active, .unavailable, .unknown, .checking] {
                let state = CameraState(policy: policy, activity: activity)
                check(state.isBlocked == (policy == .denied && activity == .unavailable), "no false lock")
                let menu = MenuState(camera: state, login: .off, progress: .waiting)
                check(menu.primary != .manage, "pending installation never authorizes removal")
                let ready = MenuState(camera: state, login: .enabled, source: .owned(.current))
                check((ready.primary == .manage) == state.isBlocked, "only a verified block can be removed")
                check((ready.shortcut == .manage) == state.isBlocked, "shortcut follows the same rule")
                check(
                    menu.title.contains(localized("заблокирована", "blocked")) == state.isBlocked,
                    "visible title must match")
                if activity == .active {
                    check([.activeWarning, .active].contains(menu.indicator), "show activity")
                }
            }
        }
    }

    private func login() throws {
        let mock = FakeLogin()
        check(LoginState(mock.status) == .off, "first launch before a login record exists")
        try SystemActions.changeLogin(enabled: true, service: mock)
        check(mock.registrationCount == 1 && mock.status == .enabled, "register even on notFound")
        try SystemActions.changeLogin(enabled: true, service: mock)
        check(mock.registrationCount == 1, "idempotent registration")
        try SystemActions.changeLogin(enabled: false, service: mock)
        check(mock.removalCount == 1 && mock.status == .notRegistered, "unregister")
        mock.next = .requiresApproval
        try SystemActions.changeLogin(enabled: true, service: mock)
        check(LoginState(mock.status) == .needsApproval, "approval is not success")
        mock.status = .notRegistered
        mock.next = .notFound
        do {
            try SystemActions.changeLogin(enabled: true, service: mock)
            check(false, "failed registration must be reported")
        } catch SystemActionError.login { check(true, "error propagated") }
        mock.status = .requiresApproval
        try SystemActions.changeLogin(enabled: false, service: mock)
        check(mock.removalCount == 2 && mock.status == .notRegistered, "withdraw pending registration")
    }

    private func authorization() async {
        let removal = ProtectedAction.manageRestriction
        check(
            removal.policy(touchID: true, availabilityError: nil) == .deviceOwnerAuthenticationWithBiometrics,
            "an enrolled Touch ID device requires a fingerprint to remove the restriction")
        check(
            removal.policy(touchID: true, availabilityError: LAError.Code.biometryLockout.rawValue)
                == .deviceOwnerAuthenticationWithBiometrics, "no downgrade during lockout")
        check(
            removal.policy(touchID: false, availabilityError: LAError.Code.biometryLockout.rawValue)
                == .deviceOwnerAuthenticationWithBiometrics, "lockout with unknown sensor type")
        check(
            removal.policy(touchID: true, availabilityError: LAError.Code.biometryNotEnrolled.rawValue)
                == .deviceOwnerAuthentication, "Mac without enrolled fingerprints")
        check(
            removal.policy(touchID: false, availabilityError: nil) == .deviceOwnerAuthentication,
            "Mac without Touch ID")
        for action in [ProtectedAction.quit, .disableLogin] {
            check(
                action.policy(touchID: true, availabilityError: nil) == .deviceOwnerAuthentication,
                "allow password or fingerprint for local app controls")
        }
        check(!SystemActions.isEndingSession(nil), "ordinary quit requires authentication")
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass), eventID: kAEQuitApplication,
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID), transactionID: 0)
        event.setParam(NSAppleEventDescriptor(enumCode: kAEShutDown), forKeyword: AEKeyword(kAEQuitReason))
        check(!SystemActions.isEndingSession(event), "quit reason is not proof of system shutdown")
        for operation in ProtectedAction.allCases {
            var results = [Approval.cancelled, .failed, .granted, .cancelled]
            let gate = OwnerGate { _ in results.removeFirst() }
            for result in [Approval.cancelled, .failed, .granted, .cancelled] {
                check(await gate.request(operation) == result, "independent authorization")
            }
            check(results.isEmpty && !gate.busy, "never cache approval")
        }
        var pending: CheckedContinuation<Approval, Never>?
        let gate = OwnerGate { _ in await withCheckedContinuation { pending = $0 } }
        let first = Task { await gate.request(.disableLogin) }
        while pending == nil { await Task.yield() }
        check(await gate.request(.manageRestriction) == .busy, "no overlapping prompts")
        pending?.resume(returning: .cancelled)
        check(await first.value == .cancelled && !gate.busy, "release after cancellation")
        pending = nil
        let revoked = Task { await gate.request(.manageRestriction) }
        while pending == nil { await Task.yield() }
        revoked.cancel()
        pending?.resume(returning: .granted)
        check(await revoked.value == .cancelled && !gate.busy, "ignore a late approval after cancellation")
    }

    private func bundle() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let info = try Data(contentsOf: root.appendingPathComponent("Contents/Info.plist"))
        let plist = try PropertyListSerialization.propertyList(from: info, format: nil) as! [String: Any]
        check(plist["LSUIElement"] as? Bool == true, "menu bar app")
        check(plist["CFBundleExecutable"] as? String == "ShutterKey", "app name")
        check(plist["NSHumanReadableCopyright"] as? String == "Created by wstrl", "Finder credit")
        check(plist.keys.allSatisfy { !$0.hasSuffix("UsageDescription") }, "no capture permission")
        check(plist["CFBundleURLTypes"] == nil, "no remote command URL")
        guard let version = plist["CFBundleShortVersionString"] as? String else {
            throw CocoaError(.fileReadCorruptFile)
        }
        check(ReleaseVersion(version) != nil, "valid release version")
        let release = try ReleaseApp(root)
        check(
            release.version.description == version && release.identity.identifier == "app.shutterkey.mac",
            "release contents match bundle metadata")
        for suffix in ["", "-en"] {
            try profile(root.appendingPathComponent("Contents/Resources/ShutterKey-Camera" + suffix + ".mobileconfig"))
        }
    }

    private func profile(_ file: URL) throws {
        let data = try Data(contentsOf: file)
        check(SystemActions.profileIsIntact(data), "authentic bundled profile")
        check(!SystemActions.profileIsIntact(data + Data([0])), "reject modified resources")
        check(SystemActions.profileHandler(for: file) != nil, "system profile viewer")
        let profile = try PropertyListSerialization.propertyList(from: data, format: nil) as! [String: Any]
        check(profile["PayloadDisplayName"] as? String == "ShutterKey", "profile name in System Settings")
        check(profile["PayloadIdentifier"] as? String == CameraProfile.current.identifier, "own profile id")
        check(profile["PayloadUUID"] as? String == CameraProfile.current.profileUUID, "own profile UUID")
        check(profile["PayloadScope"] as? String == "System", "system scope")
        check(profile["TargetDeviceType"] as? Int == 5, "Mac profile")
        check(profile["PayloadRemovalDisallowed"] as? Bool == true, "admin removal")
        check(profile["PayloadType"] as? String == "Configuration", "configuration profile")
        let contents = profile["PayloadContent"] as! [[String: Any]]
        check(contents.count == 1, "single payload")
        let payload = contents[0]
        check(
            payload["PayloadIdentifier"] as? String == CameraProfile.current.identifier + ".restrictions",
            "restriction ID")
        check(payload["PayloadUUID"] as? String == CameraProfile.current.restrictionUUID, "restriction UUID")
        check(payload["PayloadType"] as? String == CameraPolicy.domain, "restriction domain")
        check(Set(payload.keys.filter { !$0.hasPrefix("Payload") }) == [CameraPolicy.key], "only camera restriction")
        check(
            CameraPolicy.resolve(value: payload[CameraPolicy.key] as CFPropertyList?, forced: true) == .denied,
            "profile denies camera with a Boolean")
    }

    private func profiles() throws {
        typealias Record = [String: Any]
        func record(_ profile: CameraProfile, data: String = "{\n    allowCamera = 0;\n}") -> Record {
            let item: Record = [
                "_name": CameraPolicy.domain,
                "spconfigprofile_payload_identifier": profile.identifier + ".restrictions",
                "spconfigprofile_payload_uuid": profile.restrictionUUID,
                "spconfigprofile_payload_data": data,
            ]
            return [
                "spconfigprofile_profile_identifier": profile.identifier,
                "spconfigprofile_profile_uuid": profile.profileUUID,
                "spconfigprofile_install_source": "Manual",
                "spconfigprofile_RemovalDisallowed": "yes",
                "_items": [item],
            ]
        }
        func source(_ records: [Record], device: Bool = true) throws -> ProfileSource {
            let section: Record = [
                "_name": device ? "spconfigprofile_section_deviceconfigprofiles" : "user",
                "_items": records,
            ]
            let data = try PropertyListSerialization.data(
                fromPropertyList: [["_items": [section]]],
                format: .xml, options: 0)
            return CameraProfile.source(data)
        }
        func match(_ records: [Record], device: Bool = true) throws -> CameraProfile? {
            try source(records, device: device).owned
        }
        check(CameraProfile.source(Data("not a plist".utf8)) == .unreadable, "malformed output")
        check(try source([]) == .external, "valid empty report")
        check(try source([[:]]) == .unreadable, "incomplete record")
        check(try source([record(.legacy), record(.current)]) == .conflict, "profile conflict")
        check(try match([]) == nil, "missing profile")
        check(try match([record(.legacy), record(.current)]) == nil, "multiple known profiles")
        let foreign = ["spconfigprofile_profile_identifier": "org.example.other"]
        check(try match([foreign]) == nil, "unrelated profile")
        for profile in CameraProfile.allCases {
            let known = record(profile)
            check(try match([known]) == profile, "recognize our profile")
            check(try match([foreign, known]) == profile, "do not target other profiles")
            check(try match([known], device: false) == nil, "never remove user profiles")
            check(try match([known, known]) == nil, "ambiguous identity")
            for key in known.keys {
                var altered = known
                altered[key] = "changed"
                check(try match([altered]) == nil, "reject a profile with a mismatched field")
            }
            var other = known
            other["spconfigprofile_install_source"] = "MDM"
            check(try source([other]) == .managed, "reject managed profiles")
            let items = known["_items"] as! [Record]
            other = known
            other["_items"] = items + items
            check(try match([other]) == nil, "reject extra payloads")
            for key in items[0].keys {
                var payload = items[0]
                payload.removeValue(forKey: key)
                other["_items"] = [payload]
                check(try match([other]) == nil, "reject incomplete restriction")
            }
            for data in ["{allowCamera=1;}", "{allowCamera=0;allowOther=0;}", "{allow Camera=0;}", ""] {
                check(try match([record(profile, data: data)]) == nil, "reject other restrictions")
            }
            let source = profile.removalScript
            check(source.contains("with administrator privileges") && !source.contains("-all"), "admin, single profile")
            check(
                source.contains(
                    "/usr/bin/profiles remove -type configuration -identifier " + profile.identifier + " -forced"),
                "known command and fixed target")
            var error: NSDictionary?
            check(
                NSAppleScript(source: source)?.compileAndReturnError(&error) == true && error == nil,
                "compile only, never run privileged commands during testing")
        }
    }

    private func menu() throws {
        check(!StatusMenu.isShortcut(event: .leftMouseDown, buttons: 1, modifiers: []), "normal menu click")
        check(!StatusMenu.isShortcut(event: nil, buttons: 0, modifiers: []), "keyboard menu access")
        check(!StatusMenu.isShortcut(event: .rightMouseDown, buttons: 0, modifiers: []), "secondary click")
        check(!StatusMenu.isShortcut(event: .leftMouseDown, buttons: 2, modifiers: []), "secondary press via menu bar")
        check(StatusMenu.isShortcut(event: .leftMouseDown, buttons: 1, modifiers: [.option]), "Option-click")
        let bundle = Bundle(path: CommandLine.arguments[1])!
        let panel = StatusMenu(bundle: bundle)
        let camera = CameraState(policy: .denied, activity: .unavailable)
        var actions: [MenuAction] = []
        panel.onAction = { actions.append($0) }
        panel.update(.init(camera: camera, login: .enabled, source: .owned(.current)))
        let menu = panel.menu
        check(menu.size.height < 290 && menu.size.width < 380, "compact menu")
        let button = menu.items[0].view as! NSButton
        check(
            button.accessibilityLabel()?.contains(localized("заблокирована", "blocked")) == true, "accessible summary")
        check(button.accessibilityRole() == .button, "accessible button")
        check(
            button.accessibilityLabel()?.contains(localized("Снять блокировку", "Unblock Camera")) == true,
            "unlock hint")
        check(menu.items[0].isEnabled && menu.items[0].identifier?.rawValue == "manage", "interactive header")
        check(menu.items.filter { $0.identifier?.rawValue == "manage" }.count == 1, "no duplicate action")
        check(menu.items[0].keyEquivalent.isEmpty, "no global Return binding")
        for point in [NSPoint(x: 29, y: 27), NSPoint(x: 68, y: 34), NSPoint(x: 76, y: 15)] {
            check(button.hitTest(point) === button, "icon and both labels belong to one target")
        }
        button.performClick(nil)
        check(actions == [.manage], "one click, one unlock request")
        menu.performActionForItem(at: 0)
        check(actions == [.manage, .manage], "native menu key route")
        let footer = menu.items.last!
        let labels = footer.view?.subviews.compactMap { ($0 as? NSTextField)?.stringValue }
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as! String
        check(labels == ["Created by wstrl", version], "author and version")
        check(!footer.isEnabled && footer.action == nil, "footer is not a command")
        let quit = menu.items.first { $0.identifier?.rawValue == "quit" }!
        check(quit.keyEquivalent == "q" && quit.keyEquivalentModifierMask.contains(.command), "Command-Q")
        menu.performActionForItem(at: menu.index(of: quit))
        check(actions.last == .quit, "quit route")
        panel.update(.init(camera: camera, login: .needsApproval, authorizing: true))
        check(!menu.items.contains(where: \.isEnabled), "disable commands during authentication")
        let busy = menu.items[0].view as! NSButton
        check(!busy.isEnabled, "disable header while authenticating")
        busy.performClick(nil)
        button.performClick(nil)
        check(actions.count == 3, "ignore busy and detached buttons")
        let open = CameraState(policy: .unmanaged, activity: .idle)
        panel.update(.init(camera: open, login: .off))
        check(menu.items[0].identifier?.rawValue == "block", "first activation action")
        check(!menu.items.contains { $0.identifier?.rawValue == "manage" }, "do not offer to remove missing policy")
        (menu.items[0].view as! NSButton).performClick(nil)
        check(actions.last == .block, "click the camera to block")
        panel.update(.init(camera: open, login: .off, progress: .waiting))
        check(menu.size.width < 380 && menu.size.height < 350, "pending instruction fits the menu")
        (menu.items[0].view as! NSButton).performClick(nil)
        check(actions.last == .resumeInstall, "continue after partial installation")
        for activity in [CameraActivity.idle, .unknown, .checking, .active, .unavailable] {
            let state = MenuState(
                camera: .init(policy: .denied, activity: activity), login: .enabled,
                allowsUnblock: activity != .unavailable)
            panel.update(state)
            check(!menu.items.contains { $0.identifier?.rawValue == "manage" }, "verification has no remove item")
            (menu.items[0].view as! NSButton).performClick(nil)
            check(actions.last == .verify, "top row can only retry")
            menu.performActionForItem(at: 0)
            check(actions.last == .verify, "Return can only retry")
        }
        let newer = UpdateRelease(version: ReleaseVersion("1.2.3")!, size: 12, sha256: Data())
        panel.update(.init(camera: camera, login: .enabled, source: .owned(.current), automaticUpdates: true))
        let preferences = menu.items.compactMap(\.submenu).first!
        let toggle = preferences.items.first { $0.identifier?.rawValue == "disableAutomatic" }
        check(toggle?.state == .on, "automatic updates checkmark")
        for state in [
            UpdateState.idle, .checking, .current(newer.version), .failed(.network), .available(newer),
            .downloading(98), .waiting, .installing,
        ] {
            panel.update(.init(camera: camera, login: .enabled, source: .owned(.current), update: state))
            let item = menu.items.first { $0.identifier?.rawValue == "updates" }!
            check(item.title == state.title, "update title")
            check(item.isEnabled == state.actionable, "update availability")
            check(menu.items.first?.identifier?.rawValue == "manage", "updates preserve camera controls")
            check(menu.size.width < 380, "update menu width")
        }
        let power = StatusMenu.powerImage(blocked: true)!
        let ring = StatusMenu.powerImage(blocked: false)!
        check(power.size == ring.size && power.alignmentRect == ring.alignmentRect, "stable icon position")
        for highContrast in [true, false] {
            for cameraIcons in [true, false] {
                var images = Set<Data>()
                for indicator in StatusIndicator.allCases {
                    let image = StatusMenu.statusImage(indicator, cameraIcons: cameraIcons, highContrast: highContrast)!
                    check(image.size == power.size && image.alignmentRect == power.alignmentRect, "stable status icon")
                    check(image.isTemplate || (!highContrast && !cameraIcons && indicator == .off), "adaptive contrast")
                    images.insert(image.tiffRepresentation!)
                }
                check(images.count == StatusIndicator.allCases.count, "distinct menu bar states")
            }
        }
        for blocked in [false, true] {
            let image = blocked ? power : ring
            check(image.isTemplate == blocked, "power adapts, pastel ring keeps its own color")
            let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
            check(bitmap.hasAlpha && bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 0, "transparent icon")
            if blocked { continue }
            let x = bitmap.pixelsWide / 2
            check(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.alphaComponent == 0, "ring has no power stem")
            let points = (0..<bitmap.pixelsHigh).compactMap { bitmap.colorAt(x: x, y: $0)?.usingColorSpace(.sRGB) }
            let strokes = points.filter { $0.alphaComponent > 0.8 }
            check(
                !strokes.isEmpty
                    && strokes.allSatisfy {
                        (0.75...1).contains($0.redComponent) && (0.30...0.72).contains($0.greenComponent)
                            && abs($0.blueComponent - $0.greenComponent) < 0.05
                    }, "soft red stroke")
        }
    }
}
