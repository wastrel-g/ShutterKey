import AppKit
import CryptoKit

@main
struct UpdateIntegration {
    @MainActor static func main() {
        let url = Bundle.main.bundleURL
        let folder = url.deletingLastPathComponent()
        guard Bundle.main.bundleIdentifier?.hasPrefix("app.shutterkey.tests.") == true,
            folder.lastPathComponent.hasPrefix("ShutterKey-Update."), url.lastPathComponent == "ShutterKey.app"
        else { exit(2) }
        if CommandLine.arguments.contains(UpdateLaunch.argument),
            (try? String(contentsOf: folder.appendingPathComponent("mode"), encoding: .utf8)) == "late"
        {
            Thread.sleep(forTimeInterval: 3)
        }
        let app = MenuApplication.shared
        let driver = UpdateDriver()
        app.setActivationPolicy(.accessory)
        app.delegate = driver
        DispatchQueue.global().asyncAfter(deadline: .now() + 55) { exit(3) }
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
private final class UpdateDriver: NSObject, NSApplicationDelegate {
    private let url = Bundle.main.bundleURL
    private var folder: URL { url.deletingLastPathComponent() }
    private var mode: URL { folder.appendingPathComponent("mode") }
    private var marker: URL { folder.appendingPathComponent("started") }
    private var accepted: URL { folder.appendingPathComponent("accepted") }
    private var files: UpdateFiles { UpdateFiles(url) }
    private let current = ReleaseVersion("1.0.0")!

    func applicationDidFinishLaunching(_ notification: Notification) {
        Task {
            do {
                if let launch = try UpdateLaunch.pending() {
                    try await child(launch, notification)
                } else {
                    switch CommandLine.arguments.last {
                    case "failures": try await failures()
                    case "interrupted": try await interrupt()
                    case "recover": try await recover()
                    case "confirm":
                        guard await UpdateInstaller.recovery() == nil, !files.hasJournal else {
                            throw UpdateFailure.recovery
                        }
                        print("Restored version started and retired the journal.")
                    case "external": try await externalInstall()
                    case "manual", "automatic": try await success(automatic: CommandLine.arguments.last == "automatic")
                    default: exit(2)
                    }
                }
                NSApp.terminate(nil)
            } catch {
                print("Update fixture failed:", error)
                exit(1)
            }
        }
    }

    private func archive(_ name: String, version: String = "1.1.0") throws -> (UpdateRelease, Data) {
        let bytes = try Data(contentsOf: folder.appendingPathComponent("\(name).zip"))
        let key = Curve25519.Signing.PrivateKey()
        let release = UpdateRelease(
            version: ReleaseVersion(version)!, size: bytes.count,
            sha256: Data(SHA256.hash(data: bytes)))
        let manifest = UpdateRelease.Manifest(
            version: release.version.description, size: release.size, sha256: release.sha256,
            signature: try key.signature(for: release.signingData))
        let verified = try UpdateRelease.verified(
            JSONEncoder().encode(manifest), publicKey: key.publicKey.rawRepresentation)
        return (verified, bytes)
    }

    private func child(_ launch: UpdateLaunch, _ notification: Notification) async throws {
        let test = try String(contentsOf: mode, encoding: .utf8)
        try test.write(to: marker, atomically: true, encoding: .utf8)
        switch test {
        case "early":
            try await Task.sleep(for: .milliseconds(1100))
            exit(1)
        case "hang":
            try await Task.sleep(for: .seconds(10))
            exit(1)
        case "overlap":
            let (release, bytes) = try archive("newer", version: "1.2.0")
            do {
                try await UpdateInstaller.install(
                    release, archive: bytes, current: ReleaseVersion("1.1.0")!, automatic: false)
                exit(4)
            } catch UpdateFailure.busy {
                try test.write(to: accepted, atomically: true, encoding: .utf8)
                exit(1)
            }
        case "external":
            let newer = folder.appendingPathComponent("Newer.app")
            guard renamex_np(url.path, newer.path, UInt32(RENAME_SWAP)) == 0 else { exit(5) }
            exit(1)
        case "interrupt":
            // Keep the old bundle, but temporarily hide it so the reverse exchange cannot complete.
            try FileManager.default.moveItem(
                at: files.candidate(launch.transaction.token),
                to: folder.appendingPathComponent("Preserved.app"))
            exit(1)
        case "success":
            let suite = Bundle.main.bundleIdentifier! + ".child"
            let defaults = UserDefaults(suiteName: suite)!
            defaults.set(true, forKey: "shownMenu")
            let camera = CameraMonitor(readPolicy: { .unmanaged }, activity: { .idle })
            let controls = StatusMenu()
            let delegate = AppDelegate(
                gate: OwnerGate { _ in .cancelled }, camera: camera,
                controls: controls, preferences: defaults, launch: launch)
            delegate.applicationDidFinishLaunching(notification)
            while files.hasJournal { try await Task.sleep(for: .milliseconds(50)) }
            guard camera.hasSample, controls.menu.items.first?.view is CameraButton else { exit(6) }
            try test.write(to: accepted, atomically: true, encoding: .utf8)
            try await Task.sleep(for: .milliseconds(250))
            delegate.applicationWillTerminate(notification)
            defaults.removePersistentDomain(forName: suite)
        default: exit(7)
        }
    }

    private func expect(
        _ failure: UpdateFailure, file: String = "good", scenario: String,
        timeout: Duration = .seconds(7)
    ) async throws {
        try scenario.write(to: mode, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: marker)
        let (release, bytes) = try archive(file)
        let start = ContinuousClock.now
        do {
            try await UpdateInstaller.install(
                release, archive: bytes, current: current, automatic: false,
                launchTimeout: timeout)
            throw CocoaError(.fileWriteUnknown)
        } catch let reason as UpdateFailure {
            guard reason == failure else {
                print("\(scenario) expected \(failure) but received \(reason)")
                throw reason
            }
        }
        let elapsed = start.duration(to: .now)
        guard elapsed < timeout + .seconds(3) else { throw UpdateFailure.timeout }
        if ["early", "hang", "overlap", "interrupt", "external"].contains(scenario) {
            guard try String(contentsOf: marker, encoding: .utf8) == scenario else { throw UpdateFailure.relaunch }
        }
        if scenario == "overlap" {
            guard try String(contentsOf: accepted, encoding: .utf8) == scenario else { throw UpdateFailure.busy }
        }
        print("Rejected \(scenario) with \(failure) in \(elapsed).")
        fflush(nil)
    }

    private func failures() async throws {
        let original = try ReleaseApp(url).identity
        for file in [
            "changed", "foreign", "profile", "english", "malformed", "key", "invalid-key",
            "os-type", "os-missing", "os-new", "os-invalid", "architecture",
        ] {
            try await expect(
                file.hasPrefix("os-") || file == "architecture" ? .incompatible : .integrity,
                file: file, scenario: file)
            guard !files.hasJournal, try ReleaseApp(url).identity == original else { throw UpdateFailure.installation }
        }
        for scenario in ["early", "overlap", "hang", "late"] {
            let slow = scenario == "hang" || scenario == "late"
            try await expect(
                slow ? .timeout : .relaunch, scenario: scenario,
                timeout: slow ? .milliseconds(1400) : .seconds(6))
            guard !files.hasJournal, try ReleaseApp(url).identity == original else { throw UpdateFailure.installation }
        }
        try await Task.sleep(for: .seconds(2))
        guard !FileManager.default.fileExists(atPath: marker.path),
            try ReleaseApp(url).identity == original
        else { throw UpdateFailure.relaunch }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier!)
            .filter { !$0.isTerminated && $0.bundleURL?.path == url.path && $0.processIdentifier != getpid() }
        guard instances.isEmpty else { throw UpdateFailure.relaunch }
        print("No late instances. Original version retained.")
    }

    private func interrupt() async throws {
        try await expect(.recovery, scenario: "interrupt")
        let transaction = try files.transaction()
        try FileManager.default.moveItem(
            at: folder.appendingPathComponent("Preserved.app"),
            to: files.candidate(transaction.token))
        guard files.matches(transaction, exchanged: true) else { throw UpdateFailure.recovery }
        print("Backup retained after unsuccessful rollback. Exiting before recovery.")
    }

    private func recover() async throws {
        guard await UpdateInstaller.recovery() == .available,
            try ReleaseApp(UpdateInstaller.backup()).version == current
        else { throw UpdateFailure.recovery }
        try await UpdateInstaller.restore()
        guard try ReleaseApp(url).version == current, files.hasJournal else { throw UpdateFailure.recovery }
        print("Journal recovered in a separate process. Original version restored.")
    }

    private func externalInstall() async throws {
        try await expect(.recovery, scenario: "external")
        guard await UpdateInstaller.recovery() == .conflict else { throw UpdateFailure.recovery }
        do {
            try await UpdateInstaller.restore()
            throw UpdateFailure.installation
        } catch UpdateFailure.recovery {}
        guard try ReleaseApp(url).version == ReleaseVersion("1.2.0"),
            try ReleaseApp(UpdateInstaller.backup()).version == current
        else { throw UpdateFailure.recovery }
        print("Retained external version 1.2.0 and the original backup.")
    }

    private func success(automatic: Bool) async throws {
        try "success".write(to: mode, atomically: true, encoding: .utf8)
        let (release, archive) = try archive("good")
        let domain = Bundle.main.bundleIdentifier! + ".preferences"
        let preferences = UserDefaults(suiteName: domain)!
        defer { preferences.removePersistentDomain(forName: domain) }
        let controller = UpdateController(
            preferences: preferences, version: current, minimumCheckTime: .zero,
            check: { release },
            download: { _, progress in
                await progress(75)
                return archive
            })
        var relaunched = false
        controller.onRelaunch = { relaunched = true }
        if automatic {
            controller.setAutomatic(true)
        } else {
            controller.menuWillOpen()
            controller.activate()
        }
        while !relaunched {
            if case .failed(let reason) = controller.state { throw reason }
            if case .available = controller.state {
                guard !automatic else { throw UpdateFailure.installation }
                controller.activate()
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(550))
        guard !files.hasJournal, try String(contentsOf: accepted, encoding: .utf8) == "success",
            try ReleaseApp(url).version == release.version
        else { throw UpdateFailure.relaunch }
        print("Installed and confirmed menu and monitor readiness", automatic ? "automatically" : "from the menu")
    }
}
