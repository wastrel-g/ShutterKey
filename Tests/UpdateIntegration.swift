import AppKit
import CryptoKit

@main
struct UpdateIntegration {
    @MainActor static func main() {
        let app = NSApplication.shared
        let driver = UpdateDriver()
        app.setActivationPolicy(.accessory)
        app.delegate = driver
        DispatchQueue.global().asyncAfter(deadline: .now() + 35) { exit(3) }
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
private final class UpdateDriver: NSObject, NSApplicationDelegate {
    private let url = Bundle.main.bundleURL
    private var folder: URL { url.deletingLastPathComponent() }
    private var marker: URL { folder.appendingPathComponent("started") }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard Bundle.main.bundleIdentifier?.hasPrefix("app.shutterkey.tests.") == true,
            folder.lastPathComponent.hasPrefix("ShutterKey-Update."),
            url.lastPathComponent == "ShutterKey.app"
        else { exit(2) }
        Task {
            do {
                if Bundle.main.infoDictionary?["CFBundleVersion"] as? String == "2" {
                    try "2".write(to: marker, atomically: true, encoding: .utf8)
                    try await Task.sleep(for: .seconds(2))
                } else {
                    try await test()
                }
                NSApp.terminate(nil)
            } catch {
                print("Update integration failed:", error)
                exit(1)
            }
        }
    }

    private func signedRelease(_ bytes: Data) throws -> UpdateRelease {
        let key = Curve25519.Signing.PrivateKey()
        let release = UpdateRelease(
            version: ReleaseVersion("1.1.0")!, size: bytes.count,
            sha256: Data(SHA256.hash(data: bytes)))
        let manifest = UpdateRelease.Manifest(
            version: release.version.description, size: release.size, sha256: release.sha256,
            signature: try key.signature(for: release.signingData))
        return try UpdateRelease.verified(JSONEncoder().encode(manifest), publicKey: key.publicKey.rawRepresentation)
    }

    private func test() async throws {
        let current = ReleaseVersion("1.0.0")!
        let source = url.appendingPathComponent("Contents/Info.plist")
        let prior = try Data(contentsOf: source)
        let archive = try Data(contentsOf: folder.appendingPathComponent("good.zip"))
        let release = try signedRelease(archive)

        for name in ["changed", "foreign", "relaunch"] {
            let bytes =
                name == "relaunch" ? archive : try Data(contentsOf: folder.appendingPathComponent("\(name).zip"))
            var launched = false
            do {
                try await UpdateInstaller.install(
                    try signedRelease(bytes), archive: bytes, current: current,
                    automatic: false, at: url
                ) { _, _ in
                    launched = true
                    throw UpdateFailure.relaunch
                }
                exit(1)
            } catch let failure as UpdateFailure {
                guard failure == (name == "relaunch" ? .relaunch : .integrity),
                    launched == (name == "relaunch"), try Data(contentsOf: source) == prior
                else { throw failure }
                print("Retained original after", name)
            }
        }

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
        let automatic = CommandLine.arguments.last == "automatic"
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
        guard try String(contentsOf: marker, encoding: .utf8) == "2",
            try Data(contentsOf: source) != prior
        else { throw UpdateFailure.relaunch }
        print("Installed and launched the new application", automatic ? "automatically" : "from the menu")
    }
}
