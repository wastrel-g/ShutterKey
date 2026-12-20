import AppKit

@main
struct ShutterKeyApp {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual([CameraVerification.argument]) {
            exit(CameraVerification.inspect().rawValue)
        }
        let launch: UpdateLaunch?
        do { launch = try UpdateLaunch.pending() } catch { exit(EXIT_FAILURE) }
        let application = MenuApplication.shared
        let delegate = AppDelegate(launch: launch)
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
