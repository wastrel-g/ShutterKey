import CoreMediaIO
import Foundation

@MainActor
final class CameraMonitor: NSObject {
    private let system = CMIOObjectID(kCMIOObjectSystemObject)
    private let preferences = UserDefaults(suiteName: CameraPolicy.domain)
    private let readPolicy: () -> CameraPolicy
    private let resolveActivity: ([Bool?]?) -> CameraActivity
    private let verify: @MainActor () async -> CameraVerification
    private var observation: CameraState?
    private var verification: Task<Void, Never>?
    private var followUp: Task<Void, Never>?
    private var devices: [CMIOObjectID]?
    private var observed = Set<CMIOObjectID>()
    private var listening = false
    private var started = false
    private(set) var state = CameraState(policy: .unverified, activity: .unknown)
    var onChange: ((CameraState) -> Void)?

    init(
        readPolicy: @escaping () -> CameraPolicy = CameraPolicy.read,
        resolveActivity: @escaping ([Bool?]?) -> CameraActivity = CameraActivity.resolve,
        verify: @escaping @MainActor () async -> CameraVerification = CameraVerification.check
    ) {
        self.readPolicy = readPolicy
        self.resolveActivity = resolveActivity
        self.verify = verify
        super.init()
    }

    private lazy var listListener: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
        Task { @MainActor in self?.refreshAfterChange() }
    }
    private lazy var activityListener: CMIOObjectPropertyListenerBlock = { [weak self] _, _ in
        Task { @MainActor in self?.sample() }
    }

    func start() {
        guard !started else { return }
        started = true
        preferences?.addObserver(self, forKeyPath: CameraPolicy.key, options: [], context: nil)
        refreshAfterChange()
    }

    func stop() {
        guard started else { return }
        started = false
        verification?.cancel()
        verification = nil
        observation = nil
        followUp?.cancel()
        followUp = nil
        preferences?.removeObserver(self, forKeyPath: CameraPolicy.key)
        if listening {
            var list = address(kCMIOHardwarePropertyDevices)
            CMIOObjectRemovePropertyListenerBlock(system, &list, .main, listListener)
            listening = false
        }
        updateSubscriptions([])
        devices = nil
    }

    nonisolated override func observeValue(
        forKeyPath keyPath: String?, of object: Any?,
        change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor in self.refreshAfterChange() }
    }

    // Managed preferences and the device list can arrive in either order.
    func refreshAfterChange(delays: [Duration] = [.milliseconds(250), .milliseconds(750), .seconds(2), .seconds(4)]) {
        guard started else { return }
        followUp?.cancel()
        refresh(recheck: true)
        followUp = Task { [weak self] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, let self, self.started else { return }
                self.refresh()
            }
        }
    }

    func refresh(recheck: Bool = false) {
        guard started else { return }
        if !listening {
            var list = address(kCMIOHardwarePropertyDevices)
            listening = CMIOObjectAddPropertyListenerBlock(system, &list, .main, listListener) == noErr
        }
        let previous = devices
        devices = readDevices()
        if let devices { updateSubscriptions(Set(devices)) }
        sample(recheck: recheck, inventoryChanged: previous != devices)
    }

    func verifyRestriction() async -> Bool {
        guard started else { return false }
        refresh(recheck: true)
        await verification?.value
        return started && !Task.isCancelled && state.isBlocked && readPolicy() == .denied
    }

    private func sample(recheck: Bool = false, inventoryChanged: Bool = false) {
        guard started else { return }
        let activity = resolveActivity(devices?.map { running($0) })
        let current = CameraState(policy: readPolicy(), activity: activity)
        let changed = observation != current || inventoryChanged
        if changed {
            verification?.cancel()
            verification = nil
            observation = current
        }
        guard current.policy == .denied, activity != .active else {
            publish(current)
            return
        }
        guard verification == nil, changed || recheck || !state.isBlocked else { return }
        if changed { publish(CameraState(policy: .denied, activity: .checking)) }
        verification = Task { [weak self, verify] in
            let result = await verify()
            guard !Task.isCancelled, let self, self.started else { return }
            self.verification = nil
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
            self.publish(CameraState(policy: .denied, activity: activity))
        }
    }

    private func publish(_ next: CameraState) {
        guard next != state else { return }
        state = next
        onChange?(state)
    }

    private func address(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: UInt32(selector),
            mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
            mElement: UInt32(kCMIOObjectPropertyElementMain))
    }

    private func updateSubscriptions(_ ids: Set<CMIOObjectID>) {
        var property = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for id in observed.subtracting(ids) {
            CMIOObjectRemovePropertyListenerBlock(id, &property, .main, activityListener)
            observed.remove(id)
        }
        for id in ids.subtracting(observed) {
            if CMIOObjectAddPropertyListenerBlock(id, &property, .main, activityListener) == noErr {
                observed.insert(id)
            }
        }
    }

    private func readDevices() -> [CMIOObjectID]? {
        var property = address(kCMIOHardwarePropertyDevices)
        let stride = UInt32(MemoryLayout<CMIOObjectID>.stride)
        // Hot-plug can change the list between the size query and the read.
        for _ in 0..<2 {
            var size: UInt32 = 0
            guard CMIOObjectGetPropertyDataSize(system, &property, 0, nil, &size) == noErr,
                size.isMultiple(of: stride)
            else { continue }
            if size == 0 { return [] }
            var ids = [CMIOObjectID](repeating: 0, count: Int(size / stride))
            var used: UInt32 = 0
            guard CMIOObjectGetPropertyData(system, &property, 0, nil, size, &used, &ids) == noErr,
                used <= size, used.isMultiple(of: stride)
            else { continue }
            return Array(ids.prefix(Int(used / stride)))
        }
        return nil
    }

    private func running(_ device: CMIOObjectID) -> Bool? {
        var property = address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        var used: UInt32 = 0
        var value: UInt32 = 0
        let size = UInt32(MemoryLayout.size(ofValue: value))
        guard CMIOObjectGetPropertyData(device, &property, 0, nil, size, &used, &value) == noErr,
            used == size, value <= 1
        else { return nil }
        return value == 1
    }
}
