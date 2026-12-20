import CoreMediaIO
import Foundation

@MainActor
final class CameraMonitor: NSObject {
    private let system = CMIOObjectID(kCMIOObjectSystemObject)
    private let preferences = UserDefaults(suiteName: CameraPolicy.domain)
    private let readPolicy: () -> CameraPolicy
    private var followUp: Task<Void, Never>?
    private var devices: [CMIOObjectID]?
    private var observed = Set<CMIOObjectID>()
    private var listening = false
    private var started = false
    private(set) var state = CameraState(policy: .unverified, activity: .unknown)
    var onChange: ((CameraState) -> Void)?

    init(readPolicy: @escaping () -> CameraPolicy = CameraPolicy.read) {
        self.readPolicy = readPolicy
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
        refresh()
        followUp = Task { [weak self] in
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard !Task.isCancelled, let self, self.started else { return }
                self.refresh()
            }
        }
    }

    func refresh() {
        guard started else { return }
        if !listening {
            var list = address(kCMIOHardwarePropertyDevices)
            listening = CMIOObjectAddPropertyListenerBlock(system, &list, .main, listListener) == noErr
        }
        devices = readDevices()
        if let devices { updateSubscriptions(Set(devices)) }
        sample()
    }

    private func sample() {
        guard started else { return }
        let activity = CameraActivity.resolve(devices?.map { running($0) })
        let next = CameraState(policy: readPolicy(), activity: activity)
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
