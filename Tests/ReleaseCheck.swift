import Foundation

@main
struct ReleaseCheck {
    static func main() async {
        let args = CommandLine.arguments
        guard args.count == 3, ["local", "notarized"].contains(args[2]) else { exit(64) }
        let info = URL(fileURLWithPath: args[1])
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("ShutterKey-Release." + UUID().uuidString)
        var stage = "reading bundle metadata"
        do {
            try fm.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? fm.removeItem(at: folder) }
            let plist = try Data(contentsOf: info)
            guard let values = try PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
                let text = values["CFBundleShortVersionString"] as? String, let expected = ReleaseVersion(text),
                let encoded = values[UpdateRelease.publicKeyField] as? String, let key = Data(base64Encoded: encoded)
            else { throw UpdateFailure.integrity }
            stage = "checking the published manifest"
            let manifest = try await UpdateCheck.fetch(UpdateCheck.endpoint, limit: UpdateRelease.maximumManifestSize)
            let release = try UpdateRelease.verified(manifest, publicKey: key)
            guard release.version == expected else {
                print("Published version \(release.version) differs from this checkout (\(expected)).")
                throw UpdateFailure.integrity
            }
            try manifest.write(to: folder.appendingPathComponent("ShutterKey.update.json"))
            stage = "verifying ShutterKey.zip"
            let bytes = try await UpdateCheck.archive(release) { _ in }
            try bytes.write(to: folder.appendingPathComponent("ShutterKey.zip"))
            let base = expected.archive.deletingLastPathComponent()
            for (file, limit) in [("SHA256SUMS", 4096), ("ShutterKey.dmg", 48 * 1024 * 1024)] {
                stage = "fetching " + file
                let data = try await UpdateCheck.fetch(base.appendingPathComponent(file), limit: limit)
                try data.write(to: folder.appendingPathComponent(file))
            }
            stage = "matching SHA256SUMS"
            try ReleaseArtifacts.validateChecksums(folder)
            stage = "comparing the ZIP and disk image"
            _ = try await ReleaseArtifacts.verify(folder, info: info, notarized: args[2] == "notarized")
            print("Verified the signed manifest, three checksums and \(bytes.count) archive bytes.")
        } catch {
            print("Published release validation failed while \(stage).")
            exit(1)
        }
    }
}
