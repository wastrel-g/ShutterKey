import AppKit

@main
struct ShutterKeyApp {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().elementsEqual([CameraVerification.argument]) {
            exit(CameraVerification.inspect().rawValue)
        }
        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.setActivationPolicy(.accessory)
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}
