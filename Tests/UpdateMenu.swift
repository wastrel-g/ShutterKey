import AppKit

// Run explicitly on an idle desktop. Only the update row has a handler.
@main
struct UpdateMenuTest {
    @MainActor static func main() {
        let app = NSApplication.shared
        let driver = MenuDriver()
        app.delegate = driver
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
            print("The update did not finish in the open menu.")
            exit(1)
        }
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
private final class MenuDriver: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let panel = StatusMenu(bundle: Bundle(path: CommandLine.arguments[1])!)
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let updates = UpdateController(
        preferences: UserDefaults(suiteName: "ShutterKeyTests." + UUID().uuidString)!,
        version: ReleaseVersion("1.0.0"),
        check: {
            try await Task.sleep(for: .milliseconds(200))
            return UpdateRelease(version: ReleaseVersion("1.1.0")!, size: 12, sha256: Data())
        })
    private weak var initialButton: UpdateButton?
    private var initialWindow: Int?
    private var initialSize = NSSize.zero
    private var angles = Set<Int>()
    private var finished = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel.attach(to: item)
        item.button?.image = StatusMenu.powerImage(blocked: true)
        panel.menu.delegate = self
        panel.update(.init(camera: .init(policy: .denied, activity: .unavailable), login: .enabled))
        updates.onChange = { [weak self] value in self?.panel.displayUpdate(value, enabled: true) }
        panel.onAction = { [weak self] action in
            if action == .updates, self?.updates.state == .idle { self?.updates.activate() }
        }
        let timer = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        // Also cover opening from a dispatch callback, which can starve the main queue during tracking.
        DispatchQueue.main.async { self.panel.show() }
    }

    private func sample() {
        let menu = panel.menu
        guard let item = menu.items.first(where: { $0.identifier?.rawValue == "updates" }),
            let button = item.view as? UpdateButton, let window = button.window, window.isVisible
        else { return }
        if initialWindow == nil {
            initialWindow = window.windowNumber
            initialButton = button
            initialSize = menu.size
            button.performClick(nil)
            guard updates.state == .checking, !button.isEnabled else { exit(1) }
            return
        }
        guard initialWindow == window.windowNumber, button === initialButton, menu.size == initialSize else {
            print("The menu changed size or replaced the update row.")
            exit(1)
        }
        let layer = button.layer?.sublayers?.first { $0.animation(forKey: "rotation") != nil }
        if let rotation = layer?.presentation()?.transform {
            angles.insert(Int(rotation.m11 * 100))
        }
        guard case .available = updates.state else { return }
        guard item.isEnabled, button.isEnabled, item.title == updates.state.title, layer == nil,
            angles.count > 1 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        else { exit(1) }
        finished = true
        menu.cancelTracking()
    }

    func menuWillOpen(_ menu: NSMenu) { updates.menuWillOpen() }

    func menuDidClose(_ menu: NSMenu) {
        updates.menuDidClose()
        guard finished else {
            print("The menu closed before the check completed.")
            exit(1)
        }
        print("One menu, unchanged dimensions, \(angles.count) rotation samples, update button ready.")
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
