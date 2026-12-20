import Foundation

@MainActor
final class CameraMonitor: NSObject {
    private let preferences = UserDefaults(suiteName: CameraPolicy.domain)
    private let readPolicy: () -> CameraPolicy
    private let activityOverride: (() -> CameraActivity)?
    private let verify: @MainActor () async -> CameraVerification
    private let now: () -> ContinuousClock.Instant
    private let pollInterval: Duration
    private let lifetime: Duration
    private var devices: CameraDevices?
    private var observation: CameraState?
    private var inputs: [UInt32]?
    private var reading: Task<Void, Never>?
    private var readTimeout: Task<Void, Never>?
    private var readAgain = false
    private var subscribed = false
    private var verification: Task<Void, Never>?
    private var needsCheck = false
    private var followUp: Task<Void, Never>?
    private var watchdog: Task<Void, Never>?
    private var started = false
    private(set) var hasSample = false
    private(set) var lastConfirmation: ContinuousClock.Instant?
    private(set) var state = CameraState(policy: .unverified, activity: .unknown)
    var onChange: ((CameraState) -> Void)?

    init(
        readPolicy: @escaping () -> CameraPolicy = CameraPolicy.read,
        activity: (() -> CameraActivity)? = nil,
        verify: @escaping @MainActor () async -> CameraVerification = CameraVerification.check,
        now: @escaping () -> ContinuousClock.Instant = { .now },
        pollInterval: Duration = .seconds(30), lifetime: Duration = .seconds(120)
    ) {
        self.readPolicy = readPolicy
        activityOverride = activity
        self.verify = verify
        self.now = now
        self.pollInterval = pollInterval
        self.lifetime = lifetime
        super.init()
    }

    var confirmed: Bool {
        guard started, state.isBlocked, let lastConfirmation else { return false }
        return now() < lastConfirmation + lifetime
    }

    func start() {
        guard !started else { return }
        started = true
        if activityOverride == nil {
            devices = CameraDevices { [weak self] in
                Task { @MainActor in self?.refreshAfterChange() }
            }
            preferences?.addObserver(self, forKeyPath: CameraPolicy.key, options: [], context: nil)
        }
        refreshAfterChange()
        watchdog = Task { [weak self, pollInterval] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: pollInterval) } catch { return }
                self?.checkFreshness()
            }
        }
    }

    func stop() {
        guard started else { return }
        started = false
        hasSample = false
        invalidate()
        observation = nil
        inputs = nil
        readAgain = false
        subscribed = false
        reading?.cancel()
        reading = nil
        readTimeout?.cancel()
        followUp?.cancel()
        watchdog?.cancel()
        if let devices {
            preferences?.removeObserver(self, forKeyPath: CameraPolicy.key)
            Task { await devices.stop() }
            self.devices = nil
        }
    }

    nonisolated override func observeValue(
        forKeyPath keyPath: String?, of object: Any?,
        change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in self.refreshAfterChange() }
    }

    func checkFreshness() {
        guard started else { return }
        let policy = readPolicy()
        if policy != state.policy || !subscribed || (policy == .denied && !confirmed) {
            refresh(recheck: state.isBlocked && !confirmed)
        }
    }

    // Managed preferences and the device list can arrive in either order.
    func refreshAfterChange(delays: [Duration] = [.milliseconds(250), .milliseconds(750), .seconds(2), .seconds(4)]) {
        guard started else { return }
        followUp?.cancel()
        refresh(recheck: true)
        followUp = Task { [weak self] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled else { return }
                self?.refresh()
            }
        }
    }

    func refresh(recheck: Bool = false) {
        guard started else { return }
        let policy = readPolicy()
        let stale = recheck || policy != state.policy || (state.isBlocked && !confirmed)
        if stale {
            invalidate()
            observation = nil
            publish(.init(policy: policy, activity: policy == .denied ? .checking : .unknown))
        }
        if let activityOverride {
            subscribed = true
            sample(activityOverride(), inputs: [])
            return
        }
        guard let devices else { return }
        guard reading == nil else {
            readAgain = true
            return
        }
        readTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.started else { return }
            self.subscribed = false
            self.invalidate()
            self.publish(.init(policy: self.readPolicy(), activity: .unknown))
        }
        reading = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let result = await devices.sample()
            guard !Task.isCancelled, let self, self.started else { return }
            self.readTimeout?.cancel()
            self.reading = nil
            self.subscribed = result.subscribed
            if self.readAgain {
                self.readAgain = false
                self.refresh()
                return
            }
            guard let inventory = result.inventory else {
                self.sample(.unknown, inputs: nil)
                return
            }
            let readings = inventory.activity + (inventory.unknown ? [nil] : [])
            self.sample(.resolve(readings), inputs: inventory.inputs)
        }
    }

    func verifyRestriction() async -> Bool {
        guard started else { return false }
        refresh(recheck: true)
        let deadline = ContinuousClock.now + .seconds(8)
        while reading != nil || verification != nil {
            guard started, !Task.isCancelled, ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return !Task.isCancelled && confirmed && readPolicy() == .denied
    }

    private func sample(_ activity: CameraActivity, inputs: [UInt32]?) {
        hasSample = true
        let current = CameraState(policy: readPolicy(), activity: activity)
        let changed = observation != current || self.inputs != inputs
        if changed {
            invalidate()
            observation = current
            self.inputs = inputs
        }
        guard current.policy == .denied, activity != .active, activity != .unknown else {
            publish(current)
            return
        }
        guard !confirmed, changed || verification == nil else { return }
        publish(.init(policy: .denied, activity: .checking))
        needsCheck = true
        startCheck()
    }

    private func invalidate() {
        lastConfirmation = nil
        verification?.cancel()
        needsCheck = false
    }

    private func startCheck() {
        // Keep the slot occupied until even a cancelled helper has exited.
        guard started, needsCheck, verification == nil else { return }
        needsCheck = false
        verification = Task { [weak self, verify] in
            let result = Task.isCancelled ? .inconclusive : await verify()
            guard let self else { return }
            self.verification = nil
            guard self.started else { return }
            if Task.isCancelled {
                self.startCheck()
                return
            }
            guard self.readPolicy() == .denied else {
                self.refresh()
                return
            }
            let activity: CameraActivity =
                switch result {
                case .hidden: .unavailable
                case .visible: .idle
                case .inconclusive: .unknown
                }
            self.lastConfirmation = result == .hidden ? self.now() : nil
            self.publish(.init(policy: .denied, activity: activity))
        }
    }

    private func publish(_ next: CameraState) {
        guard next != state else { return }
        state = next
        onChange?(state)
    }
}
