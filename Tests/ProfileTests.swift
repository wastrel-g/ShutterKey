import AppKit
import LocalAuthentication
import ServiceManagement

@MainActor
private final class ProfileStub {
    var source = ProfileSource.external
    var approval = Approval.granted
    var afterPrompt: ProfileSource?
}

extension TestDriver {
    func removal() async {
        var requests = 0
        var inspections = 0
        var operations = 0
        var valid = true
        var policy = CameraPolicy.denied
        var result = RemovalResult.submitted
        let stub = ProfileStub()
        stub.source = .owned(.legacy)
        let gate = OwnerGate { [unowned self] action in
            check(action == .manageRestriction, "authenticate only for removal")
            requests += 1
            if let profile = stub.afterPrompt { stub.source = profile }
            return stub.approval
        }
        func attempt(_ expected: CameraProfile = .legacy) async -> RemovalResult {
            await ProfileRemoval.remove(
                expected, gate: gate, isVerified: { valid }, policy: { policy },
                inspect: {
                    inspections += 1
                    return stub.source
                },
                perform: { [unowned self] profile in
                    operations += 1
                    check(profile == expected && stub.source == .owned(profile), "verified target only")
                    return result
                })
        }
        for other in [ProfileSource.managed, .external, .conflict, .unreadable, .checking, .owned(.current)] {
            stub.source = other
            check(await attempt() == .changed(other), "reject external, ambiguous and changed profiles")
        }
        check(requests == 0 && operations == 0, "preflight before the first prompt")
        stub.source = .owned(.legacy)
        let before = inspections
        for response in [Approval.cancelled, .failed, .busy, .locked, .unavailable] {
            stub.approval = response
            let expected: RemovalResult =
                [.cancelled, .busy].contains(response) ? .cancelled : .authentication(response)
            check(await attempt() == expected && operations == 0, "no command without owner authentication")
        }
        check(inspections == before + 5, "one preflight per prompt")
        stub.approval = .granted
        stub.afterPrompt = .owned(.current)
        check(
            await attempt() == .changed(.owned(.current)) && operations == 0, "second inspection catches a replacement")
        stub.afterPrompt = nil
        stub.source = .owned(.legacy)
        for response in [RemovalResult.cancelled, .failed, .uncertain, .submitted] {
            result = response
            check(await attempt() == response, "administrator response")
        }
        stub.source = .owned(.current)
        check(await attempt(.current) == .submitted && operations == 5, "current and legacy commands")
        let prompts = requests
        valid = false
        check(await attempt(.current) == .cancelled && requests == prompts, "unknown verification cannot remove")
        valid = true
        policy = .unmanaged
        check(await attempt(.current) == .cancelled && requests == prompts, "stale button cannot remove")
        policy = .denied
        let changed = await ProfileRemoval.remove(
            .current, gate: gate, isVerified: { valid }, policy: { policy },
            inspect: {
                policy = .unmanaged
                return .owned(.current)
            },
            perform: { _ in
                operations += 1
                return .submitted
            })
        check(changed == .cancelled && operations == 5, "policy changed during preflight")
        let interrupted = Task {
            await ProfileRemoval.remove(
                .current, gate: gate, isVerified: { true }, policy: { .denied },
                inspect: {
                    withUnsafeCurrentTask { $0?.cancel() }
                    return .owned(.current)
                },
                perform: { _ in
                    operations += 1
                    return .submitted
                })
        }
        check(await interrupted.value == .cancelled && operations == 5, "cancel during inspection")
        var count = 0
        let lost = await ProfileRemoval.remove(
            .current, gate: gate, isVerified: { valid }, policy: { .denied },
            inspect: {
                count += 1
                valid = count < 2
                return .owned(.current)
            },
            perform: { _ in
                operations += 1
                return .submitted
            })
        check(lost == .cancelled && operations == 5 && count == 2, "verification lost before removal")
        check(Approval.failure(.biometryLockout) == .locked, "explain a locked sensor")
        check(Approval.failure(.biometryNotAvailable) == .unavailable, "unavailable sensor")
        check(Approval.failure(.biometryNotEnrolled) == .unavailable, "no fingerprints")
        check(Approval.failure(.userCancel).message == nil, "no error after cancellation")
        check(Approval.locked.message?.contains("Touch ID") == true, "visible recovery advice")
    }

    func profileTransitions() async throws {
        let domain = "ShutterKeyTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        preferences.set(Date().addingTimeInterval(0.08), forKey: "profileDeadline")
        let expiring = ProfileSession(preferences: preferences, inspect: { .external })
        var expiredInMenu = false
        expiring.onChange = { [weak expiring] in
            if expiring?.progress == .expired { expiredInMenu = true }
        }
        expiring.receive(.unmanaged)
        try await Task.sleep(for: .milliseconds(200))
        check(expiredInMenu && expiring.progress == .expired, "timer redraws setup without a camera event")
        expiring.cancelWaiting()
        expiring.stop()
        var now = Date()
        let stub = ProfileStub()
        let profiles = ProfileSession(preferences: preferences, now: { now }, inspect: { stub.source })
        defer { profiles.stop() }
        profiles.receive(.denied)
        while profiles.source == .checking { await Task.yield() }
        check(!profiles.expectsRestriction && profiles.source == .external, "do not claim a foreign restriction")
        for delay in [0.0, 2.0, 10.0] {
            stub.source = .owned(.current)
            profiles.receive(.denied, force: true)
            while profiles.source == .checking { await Task.yield() }
            check(profiles.expectsRestriction, "remember an owned profile")
            profiles.removalSubmitted(current: .denied)
            now.addTimeInterval(delay)
            check(profiles.progress == .removing, "allow for delayed policy change")
            profiles.receive(.unmanaged)
            check(profiles.progress == .idle && !profiles.expectsRestriction, "successful removal after \(delay) s")
        }
        stub.source = .owned(.current)
        profiles.receive(.denied)
        while profiles.source == .checking { await Task.yield() }
        profiles.removalSubmitted(current: .denied)
        stub.source = .managed
        now.addTimeInterval(16)
        profiles.receive(.denied, force: true)
        while profiles.source == .checking { await Task.yield() }
        check(
            !profiles.expectsRestriction && profiles.source == .managed && profiles.progress == .idle,
            "external restriction remains after removal")

        var prompts = 0
        var opened = 0
        var installed = 0
        let login = FakeLogin()
        let panel = StatusMenu()
        let camera = CameraMonitor(readPolicy: { .unmanaged }, activity: { .idle }, verify: { .inconclusive })
        let updates = UpdateController(
            preferences: preferences, version: ReleaseVersion("1.0.0"),
            check: { throw UpdateFailure.network })
        let delegate = AppDelegate(
            gate: OwnerGate { _ in
                prompts += 1
                return .granted
            }, camera: camera,
            controls: panel, preferences: preferences, updates: updates, profiles: profiles, login: login,
            presentProfile: {
                installed += 1
                if installed == 1 { throw SystemActionError.damagedProfile }
            }, openPane: { _ in opened += 1 })
        camera.start()
        defer {
            camera.stop()
            updates.stop()
        }
        let menu = panel.menu
        delegate.menuNeedsUpdate(menu)
        delegate.menuWillOpen(menu)
        func select(_ action: MenuAction, in parent: NSMenu? = nil) {
            let parent = parent ?? menu
            guard let item = parent.items.first(where: { $0.identifier?.rawValue == action.rawValue }),
                !item.isHidden, item.isEnabled
            else {
                check(false, "expected action \(action)")
                return
            }
            parent.performActionForItem(at: parent.index(of: item))
        }
        select(.block)
        while installed < 1 { await Task.yield() }
        check(login.registrationCount == 0 && profiles.progress == .idle, "damaged profile leaves login untouched")
        select(.dismiss)
        select(.block)
        while installed < 2 { await Task.yield() }
        check(opened == 1 && profiles.progress == .waiting && !updates.canInstall(), "hold restart during setup")
        check(login.registrationCount == 0, "profile does not register login on success")
        select(.resumeInstall)
        check(opened == 2 && installed == 2, "resume without loading a second file")
        now.addTimeInterval(481)
        profiles.receive(.unmanaged, force: true)
        check(!updates.canInstall() && profiles.progress == .expired, "expiry is not consent to restart")
        check(menu.items[0].identifier?.rawValue == "reopenProfile", "expiry updates the open menu")
        let restarted = ProfileSession(preferences: preferences, now: { now }, inspect: { .external })
        check(restarted.progress == .expired, "unfinished setup survives restart")
        restarted.stop()
        select(.cancelWaiting)
        check(updates.canInstall() && profiles.progress == .idle, "explicitly stop waiting")
        login.status = .enabled
        select(.enableLogin)
        check(login.registrationCount == 0 && login.removalCount == 0, "stale enable never unregisters")
        login.status = .notRegistered
        select(.disableLogin)
        check(login.registrationCount == 0 && prompts == 0, "stale disable never registers")
        login.next = .notFound
        select(.enableLogin)
        check(!preferences.bool(forKey: "loginConfigured"), "failed registration is not recorded as success")
        select(.dismiss)
        login.next = .requiresApproval
        select(.enableLogin)
        check(preferences.bool(forKey: "loginRequested") && login.status == .requiresApproval, "pending consent")
        select(.disableLogin)
        while login.removalCount == 0 { await Task.yield() }
        check(prompts == 1 && !preferences.bool(forKey: "loginRequested"), "authenticate to withdraw pending login")
        let settings = menu.items.compactMap(\.submenu).first!
        preferences.set(true, forKey: "automaticUpdates")
        select(.enableAutomatic, in: settings)
        check(updates.automatic, "stale automatic enable")
        preferences.set(false, forKey: "automaticUpdates")
        select(.disableAutomatic, in: settings)
        check(!updates.automatic, "stale automatic disable")
        select(.profiles, in: settings)
        check(opened == 3 && prompts == 1, "profile management without authentication")
        for activity in [CameraActivity.active, .unknown, .idle] {
            let failed = MenuState(
                camera: .init(policy: .denied, activity: activity), login: .off,
                source: .owned(.current))
            panel.update(failed)
            check(failed.primary == .verify && failed.shortcut == nil, "no unverified removal command")
            select(.profiles, in: settings)
        }
        check(opened == 6 && prompts == 1, "all three diagnostic states offer Profiles")
        delegate.menuDidClose(menu)
    }
}
