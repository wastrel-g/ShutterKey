import Foundation

@main
struct ReleaseCheck {
    static func main() async {
        guard CommandLine.arguments.count == 3, let current = ReleaseVersion(CommandLine.arguments[1]),
            let key = Data(base64Encoded: CommandLine.arguments[2])
        else { exit(64) }
        do {
            let release = try await UpdateCheck.latest(publicKey: key)
            guard release.version == current else {
                print("Published version \(release.version) differs from this checkout (\(current)).")
                exit(1)
            }
            let data = try await UpdateCheck.archive(release) { _ in }
            print("Verified the signed manifest and \(data.count) archive bytes for ShutterKey \(current).")
        } catch {
            print("Could not verify the published update.")
            exit(1)
        }
    }
}
