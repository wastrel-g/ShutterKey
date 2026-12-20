import Foundation

@main
struct ReleaseCheck {
    static func main() async {
        guard CommandLine.arguments.count == 2, let current = ReleaseVersion(CommandLine.arguments[1]),
            let previous = ReleaseVersion("0.0.0")
        else { exit(64) }
        let response = await UpdateCheck.check(current: previous)
        guard case .available(let release) = response else {
            print("No stable release with an installer was found.")
            exit(1)
        }
        print("Latest release:", release)
        print("Installer:", release.download.absoluteString)
        guard release == current, await UpdateCheck.check(current: current) == .current else {
            print("The published version differs from this checkout.")
            exit(1)
        }
        print("Update check passed for earlier and current versions.")
    }
}
