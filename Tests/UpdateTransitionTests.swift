import AppKit
import CryptoKit

private struct SampleBytes: AsyncSequence, AsyncIteratorProtocol {
    var remaining: Int
    func makeAsyncIterator() -> Self { self }
    mutating func next() async -> UInt8? {
        guard remaining > 0 else { return nil }
        remaining -= 1
        return 42
    }
}

private actor Transfer {
    var values = [Int]()
    var selected: UpdateRelease
    var checks = 0
    var downloads = 0
    var installs = 0
    var hold = false
    var pauseDownload = false

    init(_ selected: UpdateRelease) { self.selected = selected }
    func record(_ percent: Int) { values.append(percent) }
    func offer(_ value: UpdateRelease) { selected = value }
    func blockInstall(_ value: Bool) { hold = value }
    func blockDownload(_ value: Bool) { pauseDownload = value }
    func latest() async throws -> UpdateRelease {
        checks += 1
        return selected
    }
    func download(_ release: UpdateRelease, progress: UpdateController.Progress) async throws -> Data {
        guard release == selected else { throw UpdateFailure.integrity }
        downloads += 1
        await progress(40)
        while pauseDownload { try await Task.sleep(for: .milliseconds(5)) }
        await progress(100)
        return Data([42])
    }
    func install(_ release: UpdateRelease, archive: Data, current: ReleaseVersion, automatic: Bool) async throws {
        installs += 1
        while hold { try await Task.sleep(for: .milliseconds(5)) }
        throw UpdateFailure.location
    }
}

extension TestDriver {
    func updateTransitions() async throws {
        let version = ReleaseVersion("1.0.0")!
        func offer(_ text: String) -> UpdateRelease {
            UpdateRelease(version: ReleaseVersion(text)!, size: 1, sha256: Data(SHA256.hash(data: Data([42]))))
        }
        let first = offer("1.1.0")
        let second = offer("1.2.0")
        do {
            try await UpdateInstaller.install(
                first, archive: Data([42]), current: version,
                automatic: false, timeout: .zero)
            check(false, "expired installer deadline")
        } catch UpdateFailure.timeout { check(true, "deadline applies before reading the destination") }
        for size in [1, 16_383, 16_384, 1_189_843] {
            let capture = Transfer(first)
            let bytes = try await UpdateCheck.read(SampleBytes(remaining: size), limit: size, exact: true) {
                await capture.record($0)
            }
            let values = await capture.values
            check(bytes.count == size && values.last == 100, "complete progress for \(size) bytes")
            check(values.sorted() == values && Set(values).count == values.count, "monotonic progress")
        }
        let partial = Transfer(first)
        let bounded = try await UpdateCheck.read(SampleBytes(remaining: 251), limit: 4096, exact: false) { _ in }
        check(bounded.count == 251, "checksum files and manifests have a ceiling, not a fixed length")
        do {
            _ = try await UpdateCheck.read(SampleBytes(remaining: 16_384), limit: 16_385, exact: true) {
                await partial.record($0)
            }
            check(false, "truncated archive must fail")
        } catch UpdateFailure.network {
            check(await partial.values.last != 100, "truncated transfer never reaches 100")
        }
        let domain = "ShutterKeyTests." + UUID().uuidString
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let service = Transfer(first)
        var clock = ContinuousClock.now
        let controller = UpdateController(
            preferences: preferences, version: version, minimumCheckTime: .zero, now: { clock },
            check: service.latest, download: service.download, install: service.install)
        let panel = StatusMenu()
        let camera = CameraMonitor(readPolicy: { .unmanaged }, activity: { .idle })
        let delegate = AppDelegate(
            camera: camera, controls: panel, preferences: preferences,
            updates: controller, login: FakeLogin())
        camera.start()
        defer {
            controller.stop()
            camera.stop()
        }
        var events = [UpdateState]()
        let redraw = controller.onChange
        controller.onChange = {
            events.append($0)
            redraw?($0)
        }
        func wait(_ expected: UpdateState, line: Int = #line) async throws {
            for _ in 0..<600 {
                if controller.state == expected { return }
                try await Task.sleep(for: .milliseconds(5))
            }
            check(false, "expected \(expected), received \(controller.state)", line: line)
        }
        let menu = panel.menu
        delegate.menuNeedsUpdate(menu)
        delegate.menuWillOpen(menu)
        controller.activate()
        try await wait(.available(first))
        delegate.menuDidClose(menu)
        await service.offer(second)
        delegate.menuNeedsUpdate(menu)
        delegate.menuWillOpen(menu)
        controller.activate()
        try await wait(.available(second))
        check(await service.downloads == 0, "fresh choice required after a release changes")
        await service.offer(offer("1.0.0"))
        clock += .seconds(301)
        controller.activate()
        try await wait(.current(version))
        check(await service.downloads == 0, "withdrawn release is never downloaded")
        await service.offer(second)
        controller.refreshOffer()
        try await wait(.available(second))
        await service.blockDownload(true)
        controller.activate()
        try await wait(.downloading(40))
        controller.activate()
        await service.blockDownload(false)
        try await wait(.idle)
        check(await service.installs == 0, "cancel before installation")
        controller.activate()
        try await wait(.available(second))
        controller.canInstall = { false }
        controller.activate()
        try await wait(.waiting)
        check(events.contains(.downloading(100)) && events.contains(.verifying), "show final download and verification")
        controller.activate()
        try await wait(.idle)
        controller.canInstall = { true }
        check(await service.installs == 0, "postponement prevents restart")
        for reopen in [false, true] {
            await service.blockInstall(true)
            controller.activate()
            try await wait(.available(second))
            controller.activate()
            try await wait(.installing)
            if reopen {
                delegate.menuDidClose(menu)
                delegate.menuNeedsUpdate(menu)
                delegate.menuWillOpen(menu)
            }
            let camera = menu.items[0].view as! CameraButton
            let login = menu.items.first { $0.identifier?.rawValue == "enableLogin" }!
            let quit = menu.items.first { $0.identifier?.rawValue == "quit" }!
            check(!camera.isEnabled && !login.isEnabled && !quit.isEnabled, "disable all commands while installing")
            controller.activate()
            check(controller.installing, "cannot cancel the swap")
            await service.blockInstall(false)
            try await wait(.failed(.location))
            check(camera.isEnabled && login.isEnabled && quit.isEnabled, "restore all commands on failure")
            check(camera === menu.items[0].view, "preserve camera view across progress")
        }
        check(await service.installs == 2, "one install per confirmed action")
        delegate.menuDidClose(menu)
    }
}
