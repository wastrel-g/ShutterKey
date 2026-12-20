import AppKit
import Darwin
import Security

enum UpdateInstaller {
    enum Recovery: Equatable {
        case available, conflict
    }

    private static func run(_ path: String, _ arguments: [String], until deadline: ContinuousClock.Instant) async throws
    {
        do {
            let result = try await BoundedProcess.run(URL(fileURLWithPath: path), arguments, until: deadline)
            guard result.status == 0 else { throw UpdateFailure.integrity }
        } catch BoundedProcess.Failure.timeout {
            throw UpdateFailure.timeout
        } catch is CancellationError {
            throw CancellationError()
        } catch { throw UpdateFailure.integrity }
    }

    private static func verify(_ bundle: URL, until deadline: ContinuousClock.Instant) async throws {
        try await run(
            "/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", bundle.path], until: deadline)
    }

    private static func team(_ bundle: URL) throws -> String? {
        var code: SecStaticCode?
        var attributes: CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &code) == errSecSuccess, let code,
            SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &attributes)
                == errSecSuccess,
            let values = attributes as? [String: Any]
        else { throw UpdateFailure.integrity }
        return values[kSecCodeInfoTeamIdentifier as String] as? String
    }

    static func install(
        _ release: UpdateRelease, archive: Data, current: ReleaseVersion, automatic: Bool,
        at target: URL = Bundle.main.bundleURL, timeout: Duration = .seconds(45),
        launchTimeout: Duration = .seconds(15)
    ) async throws {
        let deadline = ContinuousClock.now + timeout
        try Task.checkCancellation()
        guard deadline > .now else { throw UpdateFailure.timeout }
        try release.verifyArchive(archive)
        let fm = FileManager.default
        guard target.pathExtension == "app", !target.pathComponents.contains("AppTranslocation"),
            fm.isWritableFile(atPath: target.deletingLastPathComponent().path)
        else { throw UpdateFailure.location }
        let lock = try InstallationLock(target)
        defer { withExtendedLifetime(lock) {} }
        let files = UpdateFiles(target)
        guard !files.hasJournal else { throw UpdateFailure.recovery }
        let original = try ReleaseApp(target)
        guard release.version > current, original.version == current,
            original.identity.identifier == Bundle.main.bundleIdentifier
        else { throw UpdateFailure.integrity }
        try await verify(target, until: deadline)
        let token = UUID()
        try files.create(token)
        defer { files.discardUncommitted(token) }
        let stage = files.directory(token)
        let candidate = files.candidate(token)
        let zip = stage.appendingPathComponent("ShutterKey.zip")
        try archive.write(to: zip, options: .withoutOverwriting)
        try await run("/usr/bin/ditto", ["-x", "-k", zip.path, stage.path], until: deadline)
        try fm.removeItem(at: zip)
        guard try fm.contentsOfDirectory(atPath: stage.path) == ["ShutterKey.app"] else {
            throw UpdateFailure.integrity
        }
        let next = try ReleaseApp(candidate)
        guard next.identity.identifier == original.identity.identifier, next.version == release.version,
            next.identity.build > original.identity.build
        else { throw UpdateFailure.integrity }
        try await verify(candidate, until: deadline)
        if let team = try team(target), try self.team(candidate) != team { throw UpdateFailure.integrity }
        try Task.checkCancellation()
        guard ContinuousClock.now < deadline else { throw UpdateFailure.timeout }
        let value = UpdateTransaction(token: token, original: original.identity, replacement: next.identity)
        try files.record(value)
        do {
            try files.swap(value, exchanged: false)
        } catch {
            if files.matches(value, exchanged: false) { try files.finish(value, exchanged: false) }
            throw error
        }

        let attempt = await MainActor.run { LaunchAttempt() }
        do {
            try await verify(target, until: deadline)
            try await attempt.launch(
                files, token: token, automatic: automatic,
                until: min(deadline, .now + launchTimeout))
            try files.finish(value, exchanged: true)
        } catch {
            try? Data().write(to: files.aborted(token), options: .atomic)
            await attempt.abandon()
            // An external install, failed exchange or incomplete rollback must preserve the backup.
            do {
                guard files.matches(value, exchanged: true) else { throw UpdateFailure.recovery }
                try await verify(candidate, until: .now + .seconds(3))
                try files.swap(value, exchanged: true)
                try files.finish(value, exchanged: false)
            } catch { throw UpdateFailure.recovery }
            throw error as? UpdateFailure ?? .relaunch
        }
    }

    static func recovery(at target: URL = Bundle.main.bundleURL) async -> Recovery? {
        let files = UpdateFiles(target)
        guard files.hasJournal else { return nil }
        do {
            let lock = try InstallationLock(target)
            defer { withExtendedLifetime(lock) {} }
            let value = try files.transaction()
            guard value.original.identifier == Bundle.main.bundleIdentifier else { return .conflict }
            if files.matches(value, exchanged: false) {
                // Interrupted before the swap, or the restored version has started successfully.
                guard
                    value.original.version == Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
                        as? String
                else {
                    return .conflict
                }
                try await verify(target, until: .now + .seconds(5))
                try files.finish(value, exchanged: false)
                return nil
            }
            return files.matches(value, exchanged: true) ? .available : .conflict
        } catch { return .conflict }
    }

    static func backup(at target: URL = Bundle.main.bundleURL) -> URL {
        let files = UpdateFiles(target)
        guard let value = try? files.transaction(),
            (try? ReleaseApp(files.candidate(value.token)).identity) == value.original
        else { return files.root }
        return files.candidate(value.token)
    }

    static func restore(at target: URL = Bundle.main.bundleURL) async throws {
        let lock = try InstallationLock(target)
        defer { withExtendedLifetime(lock) {} }
        let files = UpdateFiles(target)
        let value = try files.transaction()
        let previous = files.candidate(value.token)
        guard files.matches(value, exchanged: true), value.original.identifier == Bundle.main.bundleIdentifier
        else { throw UpdateFailure.recovery }
        let deadline = ContinuousClock.now + .seconds(10)
        try await verify(target, until: deadline)
        try await verify(previous, until: deadline)
        if let team = try team(target), try self.team(previous) != team { throw UpdateFailure.recovery }
        try Task.checkCancellation()
        try files.swap(value, exchanged: true)
        guard files.matches(value, exchanged: false) else { throw UpdateFailure.recovery }
        // Keep the journal and the other copy until the restored app has launched.
    }
}
