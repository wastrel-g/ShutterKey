import CryptoKit
import Foundation

/// The signer and the post-publication check use the same artifact validation.
struct ReleaseArtifacts {
    let version: ReleaseVersion
    let publicKey: Data
    let archive: Data
    let diskImageHash: Data

    enum Failure: Error {
        case tool(String)
        case invalidInfo, wrongBuild, mismatchedProfiles, mismatchedArchives, changedArtifact
    }

    private static func run(_ tool: String, _ arguments: [String]) async throws {
        let result = try await BoundedProcess.run(
            URL(fileURLWithPath: tool), arguments, until: .now + .seconds(90))
        guard result.status == 0 else { throw Failure.tool(tool) }
    }

    static func verify(_ directory: URL, info: URL, notarized: Bool) async throws -> Self {
        let fm = FileManager.default
        let image = directory.appendingPathComponent("ShutterKey.dmg")
        let zip = directory.appendingPathComponent("ShutterKey.zip")
        let scratch = fm.temporaryDirectory.appendingPathComponent("ShutterKey-Check." + UUID().uuidString)
        let volume = scratch.appendingPathComponent("volume")
        let unpacked = scratch.appendingPathComponent("archive")
        let app = unpacked.appendingPathComponent("ShutterKey.app")
        let copy = volume.appendingPathComponent("ShutterKey.app")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var mounted = false
        defer { if !mounted { try? fm.removeItem(at: scratch) } }
        let plist = try Data(contentsOf: info)
        guard let values = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
            values["CFBundleIdentifier"] as? String == "app.shutterkey.mac",
            let text = values["CFBundleShortVersionString"] as? String, let version = ReleaseVersion(text),
            let encoded = values[UpdateRelease.publicKeyField] as? String, let key = Data(base64Encoded: encoded),
            let build = values["CFBundleVersion"] as? String
        else { throw Failure.invalidInfo }
        let bytes = try Data(contentsOf: zip)
        guard (1...UpdateRelease.maximumArchiveSize).contains(bytes.count) else { throw UpdateFailure.integrity }
        try await run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path])
        guard try fm.contentsOfDirectory(atPath: unpacked.path) == ["ShutterKey.app"] else { throw Failure.wrongBuild }
        let bundle = try ReleaseApp(app)
        guard bundle.version == version, String(bundle.identity.build) == build, bundle.publicKey == key,
            bundle.identity.identifier == "app.shutterkey.mac",
            try Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) == plist,
            bundle.architectures.contains(Int(kCFBundleExecutableArchitectureARM64)),
            bundle.architectures.contains(Int(kCFBundleExecutableArchitectureX86_64))
        else { throw Failure.wrongBuild }
        for suffix in ["", "-en"] {
            let name = "ShutterKey-Camera\(suffix).mobileconfig"
            let expected = info.deletingLastPathComponent().appendingPathComponent(name)
            let actual = app.appendingPathComponent("Contents/Resources/" + name)
            guard try Data(contentsOf: expected) == Data(contentsOf: actual) else { throw Failure.mismatchedProfiles }
        }
        try await run("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", app.path])
        let imageHash = Data(SHA256.hash(data: try Data(contentsOf: image)))
        try fm.createDirectory(at: volume, withIntermediateDirectories: false)
        try await run("/usr/bin/hdiutil", ["verify", "-quiet", image.path])
        try await run(
            "/usr/bin/hdiutil",
            [
                "attach", "-quiet", "-readonly", "-nobrowse", "-noautoopen",
                "-mountpoint", volume.path, image.path,
            ])
        mounted = true
        do {
            let installed = try ReleaseApp(copy)
            guard installed.identity.digest == bundle.identity.digest else { throw Failure.mismatchedArchives }
            try await run("/usr/bin/codesign", ["--verify", "--strict", "--all-architectures", copy.path])
            try await run("/usr/bin/diff", ["-rq", app.path, copy.path])
            if notarized {
                for file in [image, app, copy] {
                    try await run("/usr/bin/xcrun", ["stapler", "validate", file.path])
                }
                try await run(
                    "/usr/sbin/spctl",
                    ["--assess", "--type", "open", "--context", "context:primary-signature", image.path])
                for bundle in [app, copy] {
                    try await run("/usr/sbin/spctl", ["--assess", "--type", "execute", bundle.path])
                    try await run("/usr/bin/syspolicy_check", ["distribution", bundle.path])
                }
            }
        } catch {
            try await run("/usr/bin/hdiutil", ["detach", "-quiet", volume.path])
            mounted = false
            throw error
        }
        try await run("/usr/bin/hdiutil", ["detach", "-quiet", volume.path])
        mounted = false
        guard try Data(contentsOf: zip) == bytes,
            try Data(SHA256.hash(data: Data(contentsOf: image))) == imageHash
        else { throw Failure.changedArtifact }
        print("Verified matching universal ZIP and DMG for ShutterKey \(text) build \(build).")
        return Self(version: version, publicKey: key, archive: bytes, diskImageHash: imageHash)
    }

    static func validateChecksums(_ directory: URL) throws {
        let files = ["ShutterKey.dmg", "ShutterKey.zip", "ShutterKey.update.json"]
        let checksums = try String(contentsOf: directory.appendingPathComponent("SHA256SUMS"), encoding: .utf8)
        let lines = checksums.split(separator: "\n").map(String.init)
        guard lines.count == files.count else { throw UpdateFailure.integrity }
        for name in files {
            let bytes = try Data(contentsOf: directory.appendingPathComponent(name))
            let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            guard lines.contains(digest + "  " + name) else { throw UpdateFailure.integrity }
        }
    }
}
