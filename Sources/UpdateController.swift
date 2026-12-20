import Foundation

@MainActor
final class UpdateController {
    typealias Check = @Sendable () async throws -> UpdateRelease
    typealias Progress = @Sendable (Int) async -> Void
    typealias Download = @Sendable (UpdateRelease, Progress) async throws -> Data
    typealias Install = @Sendable (UpdateRelease, Data, ReleaseVersion, Bool) async throws -> Void

    private let preferences: UserDefaults
    private let version: ReleaseVersion?
    private let check: Check
    private let download: Download
    private let install: Install
    private let minimumCheckTime: Duration
    private let now: () -> ContinuousClock.Instant
    private var checkedAt: ContinuousClock.Instant?
    private var schedule: Task<Void, Never>?
    private var operation: Task<Void, Never>?
    private var background = false
    private var menuOpen = false
    private(set) var canRestore = false
    var onChange: ((UpdateState) -> Void)?
    var onRelaunch: (() -> Void)?
    var canInstall: () -> Bool = { true }

    private(set) var state: UpdateState = .idle {
        didSet { if oldValue != state { onChange?(state) } }
    }

    var automatic: Bool { preferences.bool(forKey: "automaticUpdates") }
    var installing: Bool { state == .installing }

    init(
        preferences: UserDefaults = .standard,
        version: ReleaseVersion? = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
            .flatMap(ReleaseVersion.init),
        minimumCheckTime: Duration = .milliseconds(750), now: @escaping () -> ContinuousClock.Instant = { .now },
        check: @escaping Check = UpdateCheck.latest, download: @escaping Download = UpdateCheck.archive,
        install: @escaping Install = { release, archive, current, automatic in
            try await UpdateInstaller.install(release, archive: archive, current: current, automatic: automatic)
        }
    ) {
        self.preferences = preferences
        self.version = version
        self.minimumCheckTime = minimumCheckTime
        self.now = now
        self.check = check
        self.download = download
        self.install = install
    }

    func menuWillOpen() { menuOpen = true }

    func menuDidClose() {
        menuOpen = false
        if case .available = state { checkedAt = nil }
        if case .current = state { state = .idle }
        if state == .checking && !background {
            cancelOperation()
            scheduleNextCheck()
        }
    }

    func setAutomatic(_ enabled: Bool) {
        guard enabled != automatic, !installing else { return }
        preferences.set(enabled, forKey: "automaticUpdates")
        preferences.removeObject(forKey: "nextUpdateCheck")
        if !enabled && background { cancelOperation() }
        scheduleNextCheck()
    }

    func scheduleNextCheck() {
        schedule?.cancel()
        schedule = nil
        guard automatic, operation == nil, state != .failed(.recovery), state != .restored else { return }
        let next = preferences.object(forKey: "nextUpdateCheck") as? Date ?? .distantPast
        let delay = max(0, min(86400, next.timeIntervalSinceNow))
        schedule = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay), tolerance: .seconds(30)) } catch { return }
            }
            guard !Task.isCancelled, let self, self.automatic else { return }
            self.start(background: true)
        }
    }

    func stop() {
        schedule?.cancel()
        schedule = nil
        if !installing { cancelOperation() }
    }

    func activate() {
        guard state.actionable, state != .failed(.recovery) else { return }
        if state.cancellable {
            cancelOperation()
            if automatic { preferences.set(Date().addingTimeInterval(86400), forKey: "nextUpdateCheck") }
            scheduleNextCheck()
            return
        }
        start(background: false)
    }

    func refreshOffer() {
        guard operation == nil, !installing, state != .failed(.recovery), state != .restored else { return }
        state = .idle
        start(background: false)
    }

    func requireRecovery(_ recovery: UpdateInstaller.Recovery) {
        schedule?.cancel()
        canRestore = recovery == .available
        state = .failed(.recovery)
    }

    func restored() {
        canRestore = false
        state = .restored
    }

    private func cancelOperation() {
        operation?.cancel()
        operation = nil
        state = .idle
        background = false
    }

    private func start(background: Bool) {
        guard operation == nil, state != .failed(.recovery) else { return }
        guard let version else {
            state = .failed(.integrity)
            return
        }
        schedule?.cancel()
        schedule = nil
        self.background = background
        let selected: UpdateRelease?
        let fresh = checkedAt.map { now() < $0 + .seconds(300) } ?? false
        if !background, case .available(let release) = state {
            selected = release
            state = fresh ? .downloading(0) : .checking
        } else {
            selected = nil
            state = .checking
        }
        operation = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.operation = nil
                    self.background = false
                    if self.automatic && !self.installing {
                        let delay: TimeInterval = self.state == .failed(.network) ? 3600 : 86400
                        self.preferences.set(Date().addingTimeInterval(delay), forKey: "nextUpdateCheck")
                        self.scheduleNextCheck()
                    }
                }
            }
            do {
                if let selected, fresh {
                    try await self.apply(selected, current: version, automatic: false)
                    return
                }
                let deadline = ContinuousClock.now + self.minimumCheckTime
                let release = try await self.check()
                if !background { try await Task.sleep(until: deadline, clock: .continuous) }
                try Task.checkCancellation()
                self.checkedAt = self.now()
                guard release.version > version else {
                    self.state = self.menuOpen ? .current(version) : .idle
                    return
                }
                if (background && self.automatic) || selected == release {
                    try await self.apply(release, current: version, automatic: background)
                } else {
                    if !self.menuOpen { self.checkedAt = nil }
                    self.state = .available(release)
                }
            } catch {
                guard !Task.isCancelled else { return }
                if error as? UpdateFailure == .recovery {
                    self.requireRecovery(await UpdateInstaller.recovery() ?? .conflict)
                } else {
                    self.state = .failed(error as? UpdateFailure ?? .network)
                }
            }
        }
    }

    private func apply(_ release: UpdateRelease, current: ReleaseVersion, automatic: Bool) async throws {
        try Task.checkCancellation()
        state = .downloading(0)
        let archive = try await download(release) { [weak self] percent in
            guard !Task.isCancelled else { return }
            await self?.progress(percent)
        }
        try Task.checkCancellation()
        if state != .verifying { await progress(100) }
        try Task.checkCancellation()
        if menuOpen { try await Task.sleep(for: .milliseconds(200)) }
        // Never restart in the middle of camera setup or owner authentication.
        if !canInstall() {
            try Task.checkCancellation()
            state = .waiting
            while !canInstall() { try await Task.sleep(for: .seconds(1)) }
            if checkedAt.map({ now() >= $0 + .seconds(300) }) ?? true {
                let latest = try await check()
                try Task.checkCancellation()
                checkedAt = now()
                guard latest == release else {
                    state = latest.version > current ? .available(latest) : .idle
                    return
                }
                while !canInstall() { try await Task.sleep(for: .seconds(1)) }
            }
        }
        try Task.checkCancellation()
        state = .installing
        if self.automatic { preferences.set(Date().addingTimeInterval(86400), forKey: "nextUpdateCheck") }
        do {
            try await install(release, archive, current, automatic)
        } catch {
            throw error as? UpdateFailure ?? .installation
        }
        onRelaunch?()
    }

    private func progress(_ percent: Int) async {
        guard !Task.isCancelled, case .downloading(let previous) = state, (previous...100).contains(percent) else {
            return
        }
        state = .downloading(percent)
        if percent == 100 {
            if menuOpen { try? await Task.sleep(for: .milliseconds(100)) }
            if !Task.isCancelled { state = .verifying }
        }
    }
}
