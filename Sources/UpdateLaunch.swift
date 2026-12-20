import AppKit

/// The only launch argument is a transaction UUID. Paths always come from this bundle.
struct UpdateLaunch: Sendable {
    static let argument = "--finish-update"
    let files: UpdateFiles
    let transaction: UpdateTransaction

    static func pending(in bundle: Bundle = .main, arguments: [String] = CommandLine.arguments) throws -> Self? {
        guard let index = arguments.firstIndex(of: argument) else { return nil }
        let files = UpdateFiles(bundle.bundleURL)
        guard index + 1 < arguments.count, let token = UUID(uuidString: arguments[index + 1]),
            let value = try? files.transaction(), value.token == token,
            value.replacement.identifier == bundle.bundleIdentifier,
            value.replacement.version == bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            !FileManager.default.fileExists(atPath: files.aborted(token).path),
            files.matches(value, exchanged: true)
        else { throw UpdateFailure.relaunch }
        return Self(files: files, transaction: value)
    }

    /// The new menu remains inactive until the installing process commits the swap.
    func signalReady() async throws {
        let token = transaction.token
        guard files.matches(transaction, exchanged: true),
            !FileManager.default.fileExists(atPath: files.aborted(token).path)
        else { throw UpdateFailure.relaunch }
        try Data(String(getpid()).utf8).write(to: files.ready(token), options: .atomic)
        let deadline = ContinuousClock.now + .seconds(20)
        while files.hasJournal {
            guard ContinuousClock.now < deadline, !FileManager.default.fileExists(atPath: files.aborted(token).path),
                (try? files.transaction()) == transaction
            else {
                if !files.hasJournal { break }
                throw UpdateFailure.relaunch
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard try ReleaseApp(files.target).identity == transaction.replacement else { throw UpdateFailure.relaunch }
    }
}

@MainActor
final class LaunchAttempt {
    private var application: NSRunningApplication?
    private var failed = false
    private var abandoned = false

    func launch(
        _ files: UpdateFiles, token: UUID, automatic: Bool, until deadline: ContinuousClock.Instant
    ) async throws {
        guard deadline > .now else { throw UpdateFailure.timeout }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        configuration.addsToRecentItems = false
        configuration.promptsUserIfNeeded = !automatic
        configuration.createsNewApplicationInstance = true
        configuration.arguments = [UpdateLaunch.argument, token.uuidString]
        // Launch Services can complete after the deadline. Keep the callback alive to reject
        // a late launch, but never block the old menu waiting for that callback.
        Task {
            guard !abandoned, ContinuousClock.now < deadline else { return }
            do {
                let app = try await NSWorkspace.shared.openApplication(at: files.target, configuration: configuration)
                guard app.processIdentifier != getpid(),
                    app.bundleURL?.resolvingSymlinksInPath().path == files.target.resolvingSymlinksInPath().path
                else {
                    failed = true
                    return
                }
                if abandoned {
                    if !app.isTerminated { app.forceTerminate() }
                } else {
                    application = app
                }
            } catch { failed = true }
        }
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard !failed else { throw UpdateFailure.relaunch }
            if let application {
                guard !application.isTerminated else { throw UpdateFailure.relaunch }
                if application.isFinishedLaunching,
                    let ready = try? Data(contentsOf: files.ready(token)),
                    ready == Data(String(application.processIdentifier).utf8),
                    !application.isTerminated
                {
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw UpdateFailure.timeout
    }

    func abandon() async {
        abandoned = true
        guard let application, !application.isTerminated else { return }
        application.forceTerminate()
        let deadline = ContinuousClock.now + .seconds(1)
        while !application.isTerminated && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }
}
