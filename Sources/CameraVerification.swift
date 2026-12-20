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
        let inventory = CameraInventory.read()
        guard CameraPolicy.read() == .denied else { return .inconclusive }
        return classify(inventory)
    }

    static func classify(_ inventory: CameraInventory?) -> Self {
        guard let inventory else { return .inconclusive }
        if !inventory.inputs.isEmpty { return .visible }
        return inventory.unknown ? .inconclusive : .hidden
    }

    static func check() async -> Self {
        await check(bundle: .main)
    }

    static func check(bundle: Bundle) async -> Self {
        guard bundle.bundleIdentifier == "app.shutterkey.mac", let executable = bundle.executableURL,
            let result = try? await BoundedProcess.run(executable, [argument], until: .now + .seconds(4)),
            !Task.isCancelled
        else { return .inconclusive }
        return Self(rawValue: result.status) ?? .inconclusive
    }
}
