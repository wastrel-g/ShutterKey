import CoreMediaIO
import Foundation

/// All calls into camera drivers, including subscription changes, run off the UI thread.
actor CameraDevices {
    struct Reading: Sendable {
        let inventory: CameraInventory?
        let subscribed: Bool
    }

    private var listening = false
    private var observed = Set<CMIOObjectID>()
    private let listener: CMIOObjectPropertyListenerBlock

    init(changed: @escaping @Sendable () -> Void) {
        listener = { _, _ in changed() }
    }

    func sample() -> Reading {
        if Task.isCancelled { return Reading(inventory: nil, subscribed: false) }
        if !listening {
            var list = CameraInventory.address(kCMIOHardwarePropertyDevices)
            listening = CMIOObjectAddPropertyListenerBlock(CameraInventory.system, &list, .main, listener) == noErr
        }
        let inventory = CameraInventory.read()
        if let inventory { subscribe(Set(inventory.inputs)) }
        let complete = listening && inventory?.unknown == false && observed.count == inventory?.inputs.count
        return Reading(inventory: inventory, subscribed: complete)
    }

    func stop() {
        if listening {
            var list = CameraInventory.address(kCMIOHardwarePropertyDevices)
            CMIOObjectRemovePropertyListenerBlock(CameraInventory.system, &list, .main, listener)
            listening = false
        }
        subscribe([])
    }

    private func subscribe(_ ids: Set<CMIOObjectID>) {
        var property = CameraInventory.address(kCMIODevicePropertyDeviceIsRunningSomewhere)
        for id in observed.subtracting(ids) {
            CMIOObjectRemovePropertyListenerBlock(id, &property, .main, listener)
            observed.remove(id)
        }
        for id in ids.subtracting(observed) {
            if CMIOObjectAddPropertyListenerBlock(id, &property, .main, listener) == noErr {
                observed.insert(id)
            }
        }
    }
}
