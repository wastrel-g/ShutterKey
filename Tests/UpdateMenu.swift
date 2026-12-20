import AppKit

// Run on an idle desktop. Events are local to this process. No system actions are connected.
@main
struct UpdateMenuTest {
    @MainActor static func main() {
        let app = MenuApplication.shared
        let driver = MenuDriver()
        app.delegate = driver
        app.setActivationPolicy(.accessory)
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
            print("Timed out in \(CommandLine.arguments[2]).")
            exit(1)
        }
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
private final class MenuDriver: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let panel = StatusMenu(bundle: Bundle(path: CommandLine.arguments[1])!)
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let scenario = CommandLine.arguments[2]
    private let updates = UpdateController(
        preferences: UserDefaults(suiteName: "ShutterKeyTests." + UUID().uuidString)!,
        version: ReleaseVersion("1.0.0"), minimumCheckTime: .milliseconds(500),
        check: {
            try await Task.sleep(for: .milliseconds(200))
            return UpdateRelease(version: ReleaseVersion("999999.999999.999999")!, size: 12, sha256: Data())
        })
    private weak var initialButton: UpdateButton?
    private weak var initialCamera: CameraButton?
    private var initialWindow: Int?
    private var initialSize = NSSize.zero
    private var initialPosition = NSPoint.zero
    private var angles = Set<Int>()
    private var steps = 0
    private var finished = false
    private var actions = [MenuAction]()
    private var submitted = false
    private var repeated = false
    private var menuState = MenuState(
        camera: .init(policy: .denied, activity: .unavailable),
        login: .enabled, source: .owned(.current))

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel.attach(to: item)
        item.button?.image = StatusMenu.powerImage(blocked: true)
        panel.menu.delegate = self
        if scenario == "confirm" {
            menuState.camera.activity = .checking
            menuState.allowsUnblock = false
        }
        panel.update(menuState)
        updates.onChange = { [weak self] value in
            self?.menuState.update = value
            self?.panel.displayUpdate(value, enabled: true)
        }
        panel.onAction = { [weak self] action in
            self?.actions.append(action)
            if action == .updates, self?.updates.state == .idle { self?.updates.activate() }
        }
        let timer = Timer(timeInterval: 0.075, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        RunLoop.main.add(timer, forMode: .common)
        if scenario == "plain" {
            // Opening from a dispatch callback must not starve the main queue.
            DispatchQueue.main.async { self.panel.show() }
        } else {
            // Keep the pointer outside the test menu so hover cannot override arrow selection.
            RunLoop.main.perform(inModes: [.default]) {
                MainActor.assumeIsolated {
                    guard let frame = NSScreen.main?.visibleFrame else { self.fail("No display") }
                    let width = self.panel.menu.size.width
                    let x = NSEvent.mouseLocation.x < frame.midX ? frame.maxX - width - 32 : frame.minX + 32
                    self.panel.menu.popUp(positioning: nil, at: .init(x: x, y: frame.maxY - 36), in: nil)
                }
            }
        }
    }

    private func key(_ code: UInt16, _ characters: String, window: NSWindow, repeating: Bool = false) {
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            NSApp.postEvent(
                NSEvent.keyEvent(
                    with: type, location: .zero, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, characters: characters, charactersIgnoringModifiers: characters,
                    isARepeat: repeating, keyCode: code)!, atStart: false)
        }
    }

    private func iconPoint(_ button: MenuButton) -> NSPoint {
        button.convert(NSPoint(x: 24, y: button.bounds.midY), to: nil)
    }

    // On a dedicated virtual display AppKit also checks the pointer outside the event stream.
    private func positionTestPointer(over button: MenuButton) {
        let environment = ProcessInfo.processInfo.environment
        guard environment["GITHUB_ACTIONS"] == "true", environment["SHUTTERKEY_TEST_DISPLAY"] == "github-hosted"
        else { return }
        guard let window = button.window, let primary = NSScreen.screens.first else { fail("Detached button") }
        let point = window.convertPoint(toScreen: iconPoint(button))
        let destination = CGPoint(x: point.x, y: primary.frame.maxY - point.y)
        guard CGWarpMouseCursorPosition(destination) == .success else { fail("Cannot position the test pointer") }
    }

    private func click(_ button: MenuButton) {
        guard let window = button.window, let content = window.contentView else { fail("Detached button") }
        let point = iconPoint(button)
        let hit = content.hitTest(content.superview?.convert(point, from: nil) ?? point)
        guard hit === button else { fail("The icon did not hit its button") }
        let pointer = button.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        print("Pointer inside button: \(button.bounds.contains(pointer)), enabled: \(button.isEnabled)")
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(
                with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        }
        // Start with a move so AppKit can highlight the view before the click.
        for type in [NSEvent.EventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(event(type), atStart: false)
        }
    }

    private func sample() {
        let menu = panel.menu
        guard !finished, let update = menu.items.first(where: { $0.identifier?.rawValue == "updates" }),
            let camera = menu.items.first?.view as? CameraButton,
            let button = update.view as? UpdateButton, let window = button.window, window.isVisible
        else { return }
        if initialWindow == nil {
            initialWindow = window.windowNumber
            initialButton = button
            initialCamera = camera
            initialSize = menu.size
            initialPosition = button.convert(.zero, to: nil)
            if scenario == "mouse" { positionTestPointer(over: camera) }
            if scenario == "update-mouse" { positionTestPointer(over: button) }
            return
        }
        guard initialWindow == window.windowNumber, button === initialButton, camera === initialCamera,
            menu.size == initialSize, button.convert(NSPoint.zero, to: nil) == initialPosition
        else { fail("Menu or buttons moved") }
        steps += 1
        if scenario == "confirm" {
            if steps == 2 {
                menuState.camera.activity = .unavailable
                panel.update(menuState)
            }
            if steps < 4 {
                key(36, "\r", window: window)
                return
            }
            guard !camera.isEnabled && actions.isEmpty else { fail("Unexpected removal") }
            finished = true
            key(53, "\u{1b}", window: window)
            return
        }
        if !submitted {
            let target: NSMenuItem? =
                switch scenario {
                case "return", "space": menu.items.first
                case "login": menu.items.first { $0.identifier?.rawValue == "disableLogin" }
                case "update", "update-space": update
                default: nil
                }
            if let target, menu.highlightedItem !== target {
                guard steps <= 10 else { fail("Keyboard did not reach the requested row") }
                let current = menu.highlightedItem.map { menu.index(of: $0) } ?? -1
                let up = current > menu.index(of: target)
                key(up ? 126 : 125, up ? "\u{f700}" : "\u{f701}", window: window)
                return
            }
            submitted = true
            if scenario == "escape" {
                key(53, "\u{1b}", window: window)
                return
            }
            if scenario == "mouse" {
                click(camera)
                return
            }
            if scenario == "update-mouse" {
                click(button)
                return
            }
            if scenario == "plain" && menu.highlightedItem != nil { fail("Expected no initial selection") }
            let space = scenario.hasSuffix("space")
            key(space ? 49 : 36, space ? " " : "\r", window: window)
            if scenario != "login" { key(36, "\r", window: window, repeating: true) }
            return
        }
        guard scenario.hasPrefix("update") else { return }
        let layer = button.layer?.sublayers?.first { $0.animation(forKey: "rotation") != nil }
        if let rotation = layer?.presentation()?.transform {
            angles.insert(Int(rotation.m11 * 100))
        }
        if updates.state == .checking {
            if scenario != "update-mouse" && menu.highlightedItem !== update {
                fail("Keyboard focus moved during check")
            }
            if !repeated {
                key(36, "\r", window: window)
                repeated = true
            }
            menuState.camera.activity = steps.isMultiple(of: 2) ? .active : .checking
            panel.update(menuState)
            return
        }
        guard case .available = updates.state else { return }
        if scenario != "update-mouse" && menu.highlightedItem !== update { fail("Keyboard focus moved") }
        guard update.isEnabled, button.isEnabled, update.title == updates.state.title, layer == nil,
            angles.count > 1 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
            let label = button.subviews.compactMap({ $0 as? NSTextField }).first,
            label.stringValue == updates.state.title, label.intrinsicContentSize.width <= label.bounds.width
        else { fail("Update animation or full version unavailable") }
        finished = true
        key(53, "\u{1b}", window: window)
    }

    private func fail(_ message: String) -> Never {
        print("FAIL \(scenario): \(message), actions \(actions), step \(steps)")
        exit(1)
    }

    func menuWillOpen(_ menu: NSMenu) { updates.menuWillOpen() }
    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) { panel.highlight(item) }

    func menuDidClose(_ menu: NSMenu) {
        updates.menuDidClose()
        let expected: [MenuAction] =
            switch scenario {
            case "escape", "confirm": []
            case "login": [.disableLogin]
            case "update", "update-space", "update-mouse": [.updates]
            default: [.manage]
            }
        if (scenario.hasPrefix("update") || scenario == "confirm") && !finished { fail("Closed early") }
        finished = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard self.actions == expected else { self.fail("Expected \(expected)") }
            print("Passed \(self.scenario), \(self.actions.count) actions, \(self.angles.count) rotation samples")
            NSApp.terminate(nil)
        }
    }
}
