import CryptoKit
import Foundation
import Security

@main
struct SignUpdate {
    typealias Key = Curve25519.Signing.PrivateKey
    private enum Failure: Error {
        case keychain(OSStatus)
        case missingKey, wrongKey, invalidArguments
    }

    private static var record: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.shutterkey.mac.release",
            kSecAttrAccount as String: "Ed25519",
        ]
    }

    private static func createKey() throws {
        let key = Key()
        var item = record
        item[kSecValueData as String] = key.rawRepresentation
        item[kSecAttrLabel as String] = "ShutterKey release signing"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        print(key.publicKey.rawRepresentation.base64EncodedString())
    }

    private static func readKey() throws -> Key {
        var query = record
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = item as? Data else { throw Failure.missingKey }
        return try Key(rawRepresentation: data)
    }

    private static func sign(directory: URL, artifacts: ReleaseArtifacts, key: Key) throws {
        let version = artifacts.version
        let bytes = artifacts.archive
        guard try Data(contentsOf: directory.appendingPathComponent("ShutterKey.zip")) == bytes,
            try Data(SHA256.hash(data: Data(contentsOf: directory.appendingPathComponent("ShutterKey.dmg"))))
                == artifacts.diskImageHash
        else { throw ReleaseArtifacts.Failure.changedArtifact }
        let release = UpdateRelease(version: version, size: bytes.count, sha256: Data(SHA256.hash(data: bytes)))
        let manifest = UpdateRelease.Manifest(
            version: version.description, size: release.size, sha256: release.sha256,
            signature: try key.signature(for: release.signingData))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        let checked = try UpdateRelease.verified(data, publicKey: key.publicKey.rawRepresentation)
        try checked.verifyArchive(bytes)
        let destination = directory.appendingPathComponent("ShutterKey.update.json")
        try data.write(to: destination, options: .atomic)
        print("Signed ShutterKey \(version) (\(release.size) bytes)")
    }

    private static func run() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["create-key"] {
            try createKey()
        } else if args == ["show-public-key"] {
            print(try readKey().publicKey.rawRepresentation.base64EncodedString())
        } else if args.count == 4 && ["sign", "verify"].contains(args[0]) && ["local", "notarized"].contains(args[3]) {
            let directory = URL(fileURLWithPath: args[1], isDirectory: true)
            let artifacts = try await ReleaseArtifacts.verify(
                directory, info: URL(fileURLWithPath: args[2]), notarized: args[3] == "notarized")
            guard args[0] == "sign" else { return }
            // Never access the publisher's key until the final artifacts have passed preflight.
            let key = try readKey()
            guard key.publicKey.rawRepresentation == artifacts.publicKey else { throw Failure.wrongKey }
            try sign(directory: directory, artifacts: artifacts, key: key)
        } else {
            throw Failure.invalidArguments
        }
    }

    static func main() async {
        do { try await run() } catch {
            print("Signing failed (\(error))")
            exit(1)
        }
    }
}
