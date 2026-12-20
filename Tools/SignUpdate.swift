import CryptoKit
import Foundation
import Security

@main
struct SignUpdate {
    typealias Key = Curve25519.Signing.PrivateKey
    private enum Failure: Error {
        case keychain(OSStatus)
        case missingKey, wrongKey, invalidArguments, invalidVersion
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

    private static func sign(archive: URL, version: ReleaseVersion, key: Key) throws {
        let bytes = try Data(contentsOf: archive)
        let release = UpdateRelease(version: version, size: bytes.count, sha256: Data(SHA256.hash(data: bytes)))
        let manifest = UpdateRelease.Manifest(
            version: version.description, size: release.size, sha256: release.sha256,
            signature: try key.signature(for: release.signingData))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(manifest)
        let checked = try UpdateRelease.verified(data, publicKey: key.publicKey.rawRepresentation)
        try checked.verifyArchive(bytes)
        let destination = archive.deletingLastPathComponent().appendingPathComponent("ShutterKey.update.json")
        try data.write(to: destination, options: .atomic)
        print("Signed ShutterKey \(version) (\(release.size) bytes)")
    }

    private static func run() throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["create-key"] {
            try createKey()
        } else if args == ["show-public-key"] {
            print(try readKey().publicKey.rawRepresentation.base64EncodedString())
        } else if args.count == 4 && args.first == "sign" {
            guard let version = ReleaseVersion(args[1]) else { throw Failure.invalidVersion }
            let key = try readKey()
            guard key.publicKey.rawRepresentation.base64EncodedString() == args[2] else { throw Failure.wrongKey }
            try sign(archive: URL(fileURLWithPath: args[3]), version: version, key: key)
        } else {
            throw Failure.invalidArguments
        }
    }

    static func main() {
        do { try run() } catch {
            print("Signing failed (\(error))")
            exit(1)
        }
    }
}
