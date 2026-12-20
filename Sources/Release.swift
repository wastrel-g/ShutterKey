import CryptoKit
import Foundation

struct ReleaseVersion: Comparable, CustomStringConvertible, Sendable {
    private let parts: [Int]

    init?(_ value: String) {
        let fields = value.split(separator: ".", omittingEmptySubsequences: false)
        guard fields.count == 3 else { return nil }
        var result: [Int] = []
        for field in fields {
            guard field.utf8.count <= 6, let part = Int(field), part >= 0, String(part) == field else {
                return nil
            }
            result.append(part)
        }
        parts = result
    }

    var description: String { parts.map(String.init).joined(separator: ".") }

    static func < (lhs: Self, rhs: Self) -> Bool {
        lhs.parts.lexicographicallyPrecedes(rhs.parts)
    }

    var nextPatch: Self? { Self("\(parts[0]).\(parts[1]).\(parts[2] + 1)") }

    var archive: URL {
        URL(string: "https://github.com/wastrel-g/ShutterKey/releases/download/v\(self)/ShutterKey.zip")!
    }
}

struct UpdateRelease: Equatable, Sendable {
    static let maximumArchiveSize = 24 * 1024 * 1024
    static let maximumManifestSize = 8192
    static let publicKeyField = "ShutterKeyUpdatePublicKey"

    struct Manifest: Codable {
        let version: String
        let size: Int
        let sha256: Data
        let signature: Data
    }

    let version: ReleaseVersion
    let size: Int
    let sha256: Data

    // Keep the signed bytes independent of JSON formatting and key order.
    var signingData: Data {
        Data("app.shutterkey.mac\nShutterKey.zip\n\(version)\n\(size)\n\(sha256.base64EncodedString())\n".utf8)
    }

    static func verified(_ data: Data, publicKey: Data) throws -> Self {
        guard data.count <= maximumManifestSize,
            let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
            let version = ReleaseVersion(manifest.version),
            (1...maximumArchiveSize).contains(manifest.size),
            manifest.sha256.count == SHA256.byteCount,
            let key = try? Curve25519.Signing.PublicKey(rawRepresentation: publicKey)
        else { throw UpdateFailure.integrity }
        let release = Self(version: version, size: manifest.size, sha256: manifest.sha256)
        guard key.isValidSignature(manifest.signature, for: release.signingData) else {
            throw UpdateFailure.integrity
        }
        return release
    }

    func verifyArchive(_ data: Data) throws {
        guard data.count == size, Data(SHA256.hash(data: data)) == sha256 else {
            throw UpdateFailure.integrity
        }
    }
}

enum UpdateFailure: Error, Equatable {
    case network, integrity, location, installation, incompatible, relaunch, recovery, timeout, busy
}
