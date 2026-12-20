import CoreMediaIO
import Foundation

struct CameraInventory: Equatable, Sendable {
    enum Direction { case input, output, unknown }

    static let system = CMIOObjectID(kCMIOObjectSystemObject)
    let inputs: [CMIOObjectID]
    let unknown: Bool
    let activity: [Bool?]

    static func direction(inputs: [UInt32?]?, outputs: [UInt32?]?) -> Direction {
        if inputs?.contains(1) == true || outputs?.contains(1) == true { return .input }
        guard let inputs, inputs.isEmpty, let outputs, !outputs.isEmpty,
            outputs.allSatisfy({ $0 == 0 })
        else { return .unknown }
        return .output
    }

    static func read() -> Self? {
        guard let devices = ids(system, selector: kCMIOHardwarePropertyDevices) else { return nil }
        var inputs = [CMIOObjectID]()
        var unknown = false
        for device in devices {
            func streams(_ scope: Int) -> [UInt32?]? {
                ids(device, selector: kCMIODevicePropertyStreams, scope: scope)?.map {
                    value($0, selector: kCMIOStreamPropertyDirection)
                }
            }
            switch direction(
                inputs: streams(kCMIODevicePropertyScopeInput),
                outputs: streams(kCMIODevicePropertyScopeOutput))
            {
            case .input: inputs.append(device)
            case .output: continue
            case .unknown: unknown = true
            }
        }
        let activity: [Bool?] = inputs.map {
            guard let running = value($0, selector: kCMIODevicePropertyDeviceIsRunningSomewhere), running <= 1
            else { return nil }
            return running == 1
        }
        return Self(inputs: inputs, unknown: unknown, activity: activity)
    }

    static func address(_ selector: Int, scope: Int = kCMIOObjectPropertyScopeGlobal) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(
            mSelector: UInt32(selector), mScope: UInt32(scope), mElement: UInt32(kCMIOObjectPropertyElementMain))
    }

    private static func ids(
        _ object: CMIOObjectID, selector: Int, scope: Int = kCMIOObjectPropertyScopeGlobal
    ) -> [CMIOObjectID]? {
        var property = address(selector, scope: scope)
        let stride = UInt32(MemoryLayout<CMIOObjectID>.stride)
        // Hot-plug can change the list between the size query and the read.
        for _ in 0..<2 {
            var size: UInt32 = 0
            guard CMIOObjectGetPropertyDataSize(object, &property, 0, nil, &size) == noErr,
                size.isMultiple(of: stride), size / stride <= 4096
            else { continue }
            if size == 0 { return [] }
            var ids = [CMIOObjectID](repeating: 0, count: Int(size / stride))
            var used: UInt32 = 0
            guard CMIOObjectGetPropertyData(object, &property, 0, nil, size, &used, &ids) == noErr,
                used == size, !ids.contains(0)
            else { continue }
            return ids
        }
        return nil
    }

    private static func value(_ id: CMIOObjectID, selector: Int) -> UInt32? {
        var property = address(selector)
        var used: UInt32 = 0
        var value: UInt32 = 0
        let size = UInt32(MemoryLayout.size(ofValue: value))
        guard CMIOObjectGetPropertyData(id, &property, 0, nil, size, &used, &value) == noErr, used == size
        else { return nil }
        return value
    }
}
