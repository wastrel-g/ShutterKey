import Foundation

@MainActor
final class ProfileSession {
    enum Progress: Equatable {
        case idle, waiting, expired, removing, delayed
    }

    private let preferences: UserDefaults
    private let now: () -> Date
    let inspect: @MainActor () async -> ProfileSource
    private var inspection: Task<Void, Never>?
    private var timer: Task<Void, Never>?
    private var lastInspection: Date?
    private var policy: CameraPolicy = .unverified
    private var waitingUntil: Date? {
        didSet { preferences.set(waitingUntil, forKey: "profileDeadline") }
    }
    private var removingSince: Date? {
        didSet { preferences.set(removingSince, forKey: "profileRemoval") }
    }
    private(set) var source: ProfileSource = .checking
    var onChange: (() -> Void)?
    var refreshCamera: (() -> Void)?

    init(
        preferences: UserDefaults, now: @escaping () -> Date = Date.init,
        inspect: @escaping @MainActor () async -> ProfileSource = CameraProfile.installed
    ) {
        self.preferences = preferences
        self.now = now
        self.inspect = inspect
        waitingUntil = preferences.object(forKey: "profileDeadline") as? Date
        removingSince = preferences.object(forKey: "profileRemoval") as? Date
    }

    var expectsRestriction: Bool {
        get { preferences.bool(forKey: "expectsRestriction") }
        set {
            if newValue != expectsRestriction { preferences.set(newValue, forKey: "expectsRestriction") }
        }
    }

    var progress: Progress {
        if let removingSince { return now().timeIntervalSince(removingSince) < 15 ? .removing : .delayed }
        if let waitingUntil { return waitingUntil > now() ? .waiting : .expired }
        return .idle
    }

    func waitForInstallation() {
        guard policy != .denied else { return }
        waitingUntil = now().addingTimeInterval(8 * 60)
        schedule()
        onChange?()
    }

    func cancelWaiting() {
        if progress == .delayed { removingSince = nil }
        waitingUntil = nil
        schedule()
        onChange?()
    }

    func removalSubmitted(current: CameraPolicy) {
        removingSince = now()
        receive(current, force: true)
    }

    func receive(_ value: CameraPolicy, force: Bool = false) {
        let changed = value != policy
        policy = value
        if policy == .unmanaged, removingSince != nil {
            expectsRestriction = false
            removingSince = nil
        }
        if policy != .denied {
            inspection?.cancel()
            inspection = nil
            lastInspection = nil
            source = .checking
        } else if changed || force || lastInspection == nil {
            refreshSource(force: force || changed)
        }
        schedule()
        onChange?()
    }

    func refreshSource(force: Bool = false) {
        guard policy == .denied else { return }
        if !force {
            if inspection != nil { return }
            if let lastInspection, now().timeIntervalSince(lastInspection) < 120 { return }
        }
        inspection?.cancel()
        source = .checking
        lastInspection = nil
        inspection = Task { [weak self, inspect] in
            guard !Task.isCancelled else { return }
            let result = await inspect()
            guard !Task.isCancelled, let self, self.policy == .denied else { return }
            self.inspection = nil
            self.source = result
            self.lastInspection = self.now()
            if result.owned != nil {
                self.expectsRestriction = true
                self.waitingUntil = nil
            } else if result == .external || result == .managed {
                if self.removingSince == nil || self.progress == .delayed {
                    self.expectsRestriction = false
                    self.removingSince = nil
                }
            }
            self.schedule()
            self.onChange?()
        }
        onChange?()
    }

    func stop() {
        timer?.cancel()
        timer = nil
        inspection?.cancel()
        inspection = nil
    }

    // A deadline changes the instructions. Only a verified installation or an explicit
    // decision to stop waiting can allow a pending restart.
    private func schedule() {
        timer?.cancel()
        timer = nil
        let interval: TimeInterval
        switch progress {
        case .waiting: interval = min(480, max(0.01, waitingUntil?.timeIntervalSince(now()) ?? 0))
        case .removing:
            let elapsed = now().timeIntervalSince(removingSince ?? now())
            interval = max(0.05, min(elapsed < 2 ? 0.5 : 2, 15 - elapsed))
        case .idle, .expired, .delayed: return
        }
        timer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard let self else { return }
            self.refreshCamera?()
            if self.progress == .expired || self.progress == .delayed { self.refreshSource(force: true) }
            self.schedule()
            self.onChange?()
        }
    }
}
