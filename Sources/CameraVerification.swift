import CoreMediaIO
import Foundation

// Core Media I/O can keep the pre-install inventory for the lifetime of a process.
// Only an explicit result from a fresh process can confirm the restriction.
enum CameraVerification: Int32, Sendable {
    case hidden = 20
    case visible = 21
    case inconclusive = 22

    static let argument = "--verify-camera"

    static func inspect() -> Self {
        guard CameraPolicy.read() == .denied else { return .inconclusive }
        var property = CMIOObjectPropertyAddress(
            mSelector: UInt32(kCMIOHardwarePropertyDevices),
            mScope: UInt32(kCMIOObjectPropertyScopeGlobal),
            mElement: UInt32(kCMIOObjectPropertyElementMain))
        var size: UInt32 = 0
        let result = CMIOObjectGetPropertyDataSize(
            CMIOObjectID(kCMIOObjectSystemObject), &property, 0, nil, &size)
        guard result == noErr, size.isMultiple(of: UInt32(MemoryLayout<CMIOObjectID>.stride)),
            CameraPolicy.read() == .denied
        else { return .inconclusive }
        return size == 0 ? .hidden : .visible
    }

    static func check() async -> Self {
        await check(bundle: .main)
    }

    static func check(bundle: Bundle) async -> Self {
        guard bundle.bundleIdentifier == "app.shutterkey.mac", let executable = bundle.executableURL else {
            return .inconclusive
        }
        return await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executable
            process.arguments = [argument]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return .inconclusive }
            DispatchQueue.global().asyncAfter(deadline: .now() + 4) {
                if process.isRunning { process.terminate() }
            }
            process.waitUntilExit()
            guard process.terminationReason == .exit else { return .inconclusive }
            return Self(rawValue: process.terminationStatus) ?? .inconclusive
        }.value
    }
}
