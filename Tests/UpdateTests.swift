import AppKit
import CryptoKit

private actor UpdateService {
    let release: UpdateRelease
    let bytes = Data("archive".utf8)
    var checks = 0
    var downloads = 0
    var installations: [Bool] = []
    private var offline = false
    private var blocked = false

    init(_ version: ReleaseVersion) {
        release = UpdateRelease(version: version, size: bytes.count, sha256: Data(SHA256.hash(data: bytes)))
    }

    func setOffline(_ value: Bool) { offline = value }
    func holdResponse(_ value: Bool) { blocked = value }

    func latest() async throws -> UpdateRelease {
        checks += 1
        while blocked { try await Task.sleep(for: .milliseconds(5)) }
        if offline { throw URLError(.notConnectedToInternet) }
        return release
    }

    func download(_ release: UpdateRelease, progress: UpdateController.Progress) async throws -> Data {
        guard release == self.release else { throw UpdateFailure.integrity }
        downloads += 1
        await progress(50)
        return bytes
    }

    func install(_ release: UpdateRelease, archive: Data, current: ReleaseVersion, automatic: Bool) async throws {
        guard release == self.release && release.version > current else { throw UpdateFailure.installation }
        try release.verifyArchive(archive)
        installations.append(automatic)
    }
}

extension TestDriver {
    func updates() async throws {
        for value in [
            "1", "1.2", "1.2.3.4", "v1.2.3", "01.2.3", "1..2", "1.0.+2", "1.-1.2", "1.2.3-rc",
            "1.2.3/", "1.2.3?token=x", "1.2.3\n", "1.2.1000000",
        ] {
            check(ReleaseVersion(value) == nil, "malformed release version")
        }
        let current = ReleaseVersion("1.9.9")!
        let newer = ReleaseVersion("1.10.0")!
        check(newer > current && newer < ReleaseVersion("2.0.0")!, "numeric version order")
        check(
            newer.archive.absoluteString
                == "https://github.com/wastrel-g/ShutterKey/releases/download/v1.10.0/ShutterKey.zip",
            "fixed archive path")
        check(UpdateCheck.allowed(UpdateCheck.endpoint) && UpdateCheck.allowed(newer.archive), "official update paths")
        check(UpdateCheck.allowed(URL(string: "https://release-assets.githubusercontent.com/download")!), "asset host")
        for value in [
            "http://github.com/", "https://example.org/", "https://github.com/other/releases/download/v1",
            "https://github.com.attacker.invalid/", "https://objects.githubusercontent.com:81/content",
            "https://user@release-assets.githubusercontent.com/",
        ] {
            check(!UpdateCheck.allowed(URL(string: value)!), "reject untrusted redirects")
        }
        let request = UpdateCheck.request(for: UpdateCheck.endpoint)
        check(request.value(forHTTPHeaderField: "Cache-Control") == "no-cache", "refresh release data")
        check(request.cachePolicy == .reloadIgnoringLocalAndRemoteCacheData, "no stale local release response")
        try signatures(version: newer)
        await updateMenu(current: current, newer: newer)
        await autoUpdates(current: current, newer: newer)
        try await updateTransitions()
    }

    private func signatures(version: ReleaseVersion) throws {
        let bundle = Bundle(path: CommandLine.arguments[1])!
        check(
            bundle.object(forInfoDictionaryKey: "LSMultipleInstancesProhibited") as? Bool != true,
            "the new process can start before the old one exits")
        let publicKey = bundle.object(forInfoDictionaryKey: UpdateRelease.publicKeyField) as? String
        check(publicKey.flatMap { Data(base64Encoded: $0) }?.count == 32, "pinned update key")
        let bytes = Data("archive".utf8)
        let release = UpdateRelease(version: version, size: bytes.count, sha256: Data(SHA256.hash(data: bytes)))
        let key = Curve25519.Signing.PrivateKey()
        let publicBytes = key.publicKey.rawRepresentation
        let signature = try key.signature(for: release.signingData)
        func manifest(
            _ text: String = version.description, size: Int = bytes.count, hash: Data = release.sha256
        ) throws -> Data {
            try JSONEncoder().encode(
                UpdateRelease.Manifest(version: text, size: size, sha256: hash, signature: signature))
        }
        let valid = try manifest()
        check(try UpdateRelease.verified(valid, publicKey: publicBytes) == release, "authentic update")
        try release.verifyArchive(bytes)
        for data in try [
            manifest("1.10.1"), manifest("1.10.0/extra"), manifest(size: bytes.count + 1),
            manifest(size: 0), manifest(size: UpdateRelease.maximumArchiveSize + 1),
            manifest(hash: Data(repeating: 0, count: 32)), Data(), Data(count: UpdateRelease.maximumManifestSize + 1),
        ] {
            check((try? UpdateRelease.verified(data, publicKey: publicBytes)) == nil, "reject a changed manifest")
        }
        check(
            (try? UpdateRelease.verified(valid, publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation))
                == nil, "wrong publisher")
        for data in [bytes + Data([1]), Data(bytes.dropFirst()), Data(repeating: 0, count: bytes.count)] {
            check((try? release.verifyArchive(data)) == nil, "do not extract an invalid archive")
        }
    }

    private func waitFor(_ condition: () async -> Bool, line: Int = #line) async {
        for _ in 0..<400 {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(5))
        }
        check(false, "update state timed out", line: line)
    }

    private func updateMenu(current: ReleaseVersion, newer: ReleaseVersion) async {
        let domain = "ShutterKeyTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let service = UpdateService(newer)
        let controller = UpdateController(
            preferences: preferences, version: current, minimumCheckTime: .zero,
            check: service.latest, download: service.download, install: service.install)
        let panel = StatusMenu(bundle: Bundle(path: CommandLine.arguments[1])!)
        let menu = panel.menu
        let delegate = AppDelegate(controls: panel, preferences: preferences, updates: controller)
        var relaunches = 0
        controller.onRelaunch = { relaunches += 1 }
        delegate.menuNeedsUpdate(menu)
        delegate.menuWillOpen(menu)
        let item = menu.items.first { $0.identifier?.rawValue == "updates" }!
        let header = menu.items.first
        let button = item.view as! UpdateButton
        let settings = menu.items.compactMap(\.submenu).first!
        let automatic = settings.items.first { $0.identifier?.rawValue == "enableAutomatic" }!
        check(automatic.state == .off && !controller.automatic, "automatic installation is opt-in")
        settings.performActionForItem(at: settings.index(of: automatic))
        check(controller.automatic, "enable automatic updates from Settings")
        settings.performActionForItem(at: settings.index(of: automatic))
        check(!controller.automatic, "disable automatic updates from Settings")
        let size = menu.size
        for state in [
            UpdateState.checking, .current(current), .available(service.release), .downloading(100), .installing,
            .failed(.network), .failed(.integrity), .failed(.location), .waiting, .idle,
        ] {
            panel.displayUpdate(state, enabled: true)
            check(menu.size == size, "update row dimensions while showing \(state.title)")
            check(button.isEnabled == state.actionable, "button state for \(state.title)")
        }
        check(button.accessibilityRole() == .button, "update row is an accessible button")
        check(button.hitTest(NSPoint(x: 21, y: 12)) === button, "clicking the icon checks for updates")
        check(button.hitTest(NSPoint(x: 82, y: 12)) === button, "clicking the title checks for updates")
        await service.setOffline(true)
        button.performClick(nil)
        check(controller.state == .checking && !button.isEnabled, "disable duplicate checks")
        button.performClick(nil)
        await waitFor { controller.state == .failed(.network) }
        check(await service.checks == 1, "one request per check")
        check(button.isEnabled && item.isEnabled, "retry after a network error")
        await service.setOffline(false)
        button.performClick(nil)
        await waitFor { controller.state == .available(service.release) }
        check(item.view === button && menu.items.first === header && item.menu === menu, "keep both rows attached")
        check(button.accessibilityLabel() == controller.state.title, "announce the update version")
        check(await service.downloads == 0, "checking alone does not download the archive")
        button.performClick(nil)
        await waitFor { relaunches == 1 }
        check(await service.downloads == 1, "one download")
        check(await service.installations == [false], "one manual installation")
        check(controller.state == .installing && !button.isEnabled, "do not repeat during restart")
        delegate.menuDidClose(menu)
        controller.stop()
    }

    private func autoUpdates(current: ReleaseVersion, newer: ReleaseVersion) async {
        let domain = "ShutterKeyTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let service = UpdateService(newer)
        func client(_ version: ReleaseVersion) -> UpdateController {
            UpdateController(
                preferences: preferences, version: version, minimumCheckTime: .zero,
                check: service.latest, download: service.download, install: service.install)
        }

        let manual = client(newer)
        manual.scheduleNextCheck()
        await Task.yield()
        check(await service.checks == 0, "no automatic requests by default")
        manual.menuWillOpen()
        manual.activate()
        await waitFor { manual.state == .current(newer) }
        check(manual.state.title.contains(newer.description), "display the installed version")
        manual.menuDidClose()
        check(manual.state == .idle, "the next menu can request fresh information")
        await service.holdResponse(true)
        manual.menuWillOpen()
        manual.activate()
        await waitFor { await service.checks == 2 }
        manual.menuDidClose()
        check(manual.state == .idle, "do not reopen a dismissed menu")
        manual.stop()

        let automatic = client(current)
        automatic.setAutomatic(true)
        await waitFor { await service.checks == 3 }
        automatic.setAutomatic(false)
        await service.holdResponse(false)
        check(!automatic.automatic && automatic.state == .idle, "opt out while a request is pending")
        var safe = false
        automatic.canInstall = { safe }
        var relaunched = false
        automatic.onRelaunch = { relaunched = true }
        automatic.setAutomatic(true)
        await waitFor { automatic.state == .waiting }
        check(await service.installations.isEmpty, "no restart during authentication")
        safe = true
        await waitFor { relaunched }
        check(await service.installations == [true], "automatic check, download, install and restart")
        let restarted = client(newer)
        check(restarted.automatic, "preference survives restart")
        restarted.scheduleNextCheck()
        await Task.yield()
        check(await service.checks == 4, "do not immediately repeat a successful update")
        restarted.setAutomatic(false)
        check(!client(newer).automatic, "remember opt out")
        restarted.stop()
        automatic.stop()
        let ahead = client(ReleaseVersion("2.0.0")!)
        ahead.menuWillOpen()
        ahead.activate()
        await waitFor { ahead.state == .current(ReleaseVersion("2.0.0")!) }
        check(await service.downloads == 1, "do not offer or download an older release")
        ahead.stop()
    }
}
