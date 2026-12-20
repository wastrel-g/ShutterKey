import AppKit
import Darwin

enum UpdateInstaller {
    typealias Relaunch = @MainActor (URL, Bool) async throws -> Void

    private struct App: Equatable {
        let identifier: String
        let version: ReleaseVersion
        let build: Int

        init(_ url: URL) throws {
            let info = url.appendingPathComponent("Contents/Info.plist")
            guard let data = try? Data(contentsOf: info),
                let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let identifier = values["CFBundleIdentifier"] as? String,
                let text = values["CFBundleShortVersionString"] as? String, let version = ReleaseVersion(text),
                let number = values["CFBundleVersion"] as? String, let build = Int(number), build > 0,
                values["CFBundleExecutable"] as? String == "ShutterKey",
                values["CFBundlePackageType"] as? String == "APPL",
                values["LSUIElement"] as? Bool == true
            else { throw UpdateFailure.integrity }
            if let minimum = values["LSMinimumSystemVersion"] as? String {
                let parts = minimum.split(separator: ".", omittingEmptySubsequences: false)
                let fields = parts.compactMap { Int($0) }
                guard let major = fields.first, fields.count == parts.count, fields.count <= 3,
                    fields.allSatisfy({ $0 >= 0 })
                else { throw UpdateFailure.incompatible }
                let required = OperatingSystemVersion(
                    majorVersion: major, minorVersion: fields.dropFirst().first ?? 0,
                    patchVersion: fields.dropFirst(2).first ?? 0)
                guard ProcessInfo.processInfo.isOperatingSystemAtLeast(required) else {
                    throw UpdateFailure.incompatible
                }
            }
            self.identifier = identifier
            self.version = version
            self.build = build
        }
    }

    private static func run(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw UpdateFailure.integrity }
    }

    private static func verify(_ bundle: URL) throws {
        try run("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", bundle.path])
    }

    static func install(
        _ release: UpdateRelease, archive: Data, current: ReleaseVersion, automatic: Bool,
        at target: URL = Bundle.main.bundleURL, launch: Relaunch = relaunch
    ) async throws {
        try release.verifyArchive(archive)
        let fm = FileManager.default
        let original = try App(target)
        guard release.version > current, original.version == current else { throw UpdateFailure.integrity }
        guard target.pathExtension == "app", !target.pathComponents.contains("AppTranslocation"),
            (try target.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == false,
            fm.isWritableFile(atPath: target.deletingLastPathComponent().path),
            let folder = try? fm.url(
                for: .itemReplacementDirectory, in: .userDomainMask,
                appropriateFor: target, create: true)
        else { throw UpdateFailure.location }
        var keepBackup = false
        defer { if !keepBackup { try? fm.removeItem(at: folder) } }
        let zip = folder.appendingPathComponent("ShutterKey.zip")
        let unpacked = folder.appendingPathComponent("unpacked", isDirectory: true)
        let candidate = unpacked.appendingPathComponent("ShutterKey.app", isDirectory: true)
        try archive.write(to: zip, options: .withoutOverwriting)
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard try fm.contentsOfDirectory(atPath: unpacked.path) == ["ShutterKey.app"],
            try candidate.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false
        else { throw UpdateFailure.integrity }
        let next = try App(candidate)
        guard next.identifier == original.identifier,
            next.version == release.version, next.build > original.build
        else { throw UpdateFailure.integrity }
        try verify(candidate)
        try Task.checkCancellation()
        guard try App(target) == original else { throw UpdateFailure.installation }

        // Both bundles are on the same volume. Keep the old bundle until the new process is ready.
        guard renamex_np(target.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
            throw UpdateFailure.location
        }
        do {
            try verify(target)
            try await launch(target, automatic)
        } catch {
            guard renamex_np(target.path, candidate.path, UInt32(RENAME_SWAP)) == 0 else {
                keepBackup = true
                throw UpdateFailure.recovery
            }
            throw error as? UpdateFailure ?? .relaunch
        }
    }

    @MainActor
    private static func relaunch(_ url: URL, automatic: Bool) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = !automatic
        configuration.createsNewApplicationInstance = true
        let app = try await NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        guard app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
            app.bundleURL?.resolvingSymlinksInPath().path == url.resolvingSymlinksInPath().path
        else { throw UpdateFailure.relaunch }
        let deadline = ContinuousClock.now + .seconds(15)
        while !app.isTerminated && !app.isFinishedLaunching && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(300))
        guard !app.isTerminated && app.isFinishedLaunching else { throw UpdateFailure.relaunch }
    }
}
