import CryptoKit
import Darwin
import Foundation

/// Read the files directly. Bundle caches Info.plist across a swap at the same path.
struct ReleaseApp: Sendable {
    struct Identity: Codable, Equatable, Sendable {
        let volume: Int32
        let inode: UInt64
        let identifier: String
        let version: String
        let build: Int
        let digest: Data
    }

    let identity: Identity
    let version: ReleaseVersion
    let publicKey: Data
    let architectures: [Int]

    init(_ url: URL) throws {
        var info = stat()
        guard url.pathExtension == "app", lstat(url.path, &info) == 0,
            info.st_mode & S_IFMT == S_IFDIR
        else { throw UpdateFailure.integrity }
        let contents = url.appendingPathComponent("Contents", isDirectory: true)
        let executable = contents.appendingPathComponent("MacOS/ShutterKey")
        let root = url.resolvingSymlinksInPath().path + "/Contents/"
        var hash = SHA256()

        func file(_ path: String, limit: Int) throws -> Data {
            let item = contents.appendingPathComponent(path)
            guard item.resolvingSymlinksInPath().path == root + path,
                let values = try? item.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                values.isRegularFile == true, let size = values.fileSize, (1...limit).contains(size),
                let data = try? Data(contentsOf: item, options: .mappedIfSafe), data.count == size
            else { throw UpdateFailure.integrity }
            hash.update(data: Data(SHA256.hash(data: data)))
            return data
        }

        let plist = try file("Info.plist", limit: 1_048_576)
        guard let values = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
            let identifier = values["CFBundleIdentifier"] as? String, !identifier.isEmpty,
            let text = values["CFBundleShortVersionString"] as? String, let version = ReleaseVersion(text),
            let number = values["CFBundleVersion"] as? String, let build = Int(number), build > 0,
            String(build) == number,
            values["CFBundleExecutable"] as? String == "ShutterKey",
            values["CFBundlePackageType"] as? String == "APPL",
            Self.boolean(values["LSUIElement"]) == true,
            values["LSMultipleInstancesProhibited"] as? Bool != true,
            let encoded = values[UpdateRelease.publicKeyField] as? String, let key = Data(base64Encoded: encoded),
            key.count == 32, key.contains(where: { $0 != 0 }),
            (try? Curve25519.Signing.PublicKey(rawRepresentation: key)) != nil
        else { throw UpdateFailure.integrity }
        guard let minimum = values["LSMinimumSystemVersion"] as? String, Self.supports(minimum) else {
            throw UpdateFailure.incompatible
        }
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { throw UpdateFailure.integrity }
        _ = try file("MacOS/ShutterKey", limit: 96 * 1024 * 1024)
        guard let cpus = CFBundleCopyExecutableArchitecturesForURL(executable as CFURL) as? [Int],
            Self.canRun(cpus)
        else { throw UpdateFailure.incompatible }
        _ = try file("_CodeSignature/CodeResources", limit: 2 * 1024 * 1024)
        for suffix in ["", "-en"] {
            let profile = try file("Resources/ShutterKey-Camera\(suffix).mobileconfig", limit: 262_144)
            guard Self.validProfile(profile) else { throw UpdateFailure.integrity }
        }
        self.version = version
        publicKey = key
        architectures = cpus
        identity = Identity(
            volume: info.st_dev, inode: info.st_ino, identifier: identifier, version: text,
            build: build, digest: Data(hash.finalize()))
    }

    static func canRun(_ architectures: [Int]) -> Bool {
        #if arch(arm64)
            architectures.contains(Int(kCFBundleExecutableArchitectureARM64))
        #elseif arch(x86_64)
            architectures.contains(Int(kCFBundleExecutableArchitectureX86_64))
        #else
            false
        #endif
    }

    private static func supports(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(parts.count) else { return false }
        let fields = parts.compactMap { part -> Int? in
            guard let value = Int(part), (0...9999).contains(value), String(value) == part else { return nil }
            return value
        }
        guard fields.count == parts.count, fields[0] > 0 else { return false }
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(
            .init(
                majorVersion: fields[0], minorVersion: fields.dropFirst().first ?? 0,
                patchVersion: fields.dropFirst(2).first ?? 0))
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let value, CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID() else { return nil }
        return value as? Bool
    }

    // New releases may change UUIDs, localized strings and the publisher key. The bundle
    // must still describe a Mac-wide profile whose only restriction is disabling the camera.
    static func validProfile(_ data: Data) -> Bool {
        typealias Record = [String: Any]
        guard let profile = try? PropertyListSerialization.propertyList(from: data, format: nil) as? Record,
            profile["PayloadType"] as? String == "Configuration", profile["PayloadScope"] as? String == "System",
            profile["TargetDeviceType"] as? Int == 5, boolean(profile["PayloadRemovalDisallowed"]) == true,
            let id = profile["PayloadIdentifier"] as? String, id.hasPrefix("app.shutterkey."),
            let uuid = profile["PayloadUUID"] as? String, UUID(uuidString: uuid) != nil,
            let payloads = profile["PayloadContent"] as? [Record], payloads.count == 1, let item = payloads.first,
            item["PayloadType"] as? String == "com.apple.applicationaccess",
            item["PayloadIdentifier"] as? String == id + ".restrictions",
            let restriction = item["PayloadUUID"] as? String, UUID(uuidString: restriction) != nil,
            item.keys.allSatisfy({ $0.hasPrefix("Payload") || $0 == "allowCamera" }),
            boolean(item["allowCamera"]) == false
        else { return false }
        return true
    }
}
