import AppKit

@main
struct Preview {
    @MainActor static func main() {
        let app = MenuApplication.shared
        let driver = PreviewDriver()
        app.delegate = driver
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
private final class PreviewDriver: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let bundle = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("ShutterKey.app"))!
    private lazy var panel = StatusMenu(bundle: bundle)
    private var item: NSStatusItem?
    private let mode = CommandLine.arguments.dropFirst().first ?? "locked"
    private let output = ProcessInfo.processInfo.environment["PREVIEW_OUTPUT"]
    private var exported = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        let camera: CameraState
        switch mode {
        case "free", "pending", "expired", "lost", "login", "error": camera = .init(policy: .unmanaged, activity: .idle)
        case "active": camera = .init(policy: .unmanaged, activity: .active)
        case "warning": camera = .init(policy: .denied, activity: .active)
        case "visible": camera = .init(policy: .denied, activity: .idle)
        case "unknown": camera = .init(policy: .unverified, activity: .unknown)
        case "unverified": camera = .init(policy: .denied, activity: .unknown)
        case "checking": camera = .init(policy: .denied, activity: .checking)
        default: camera = .init(policy: .denied, activity: .unavailable)
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        guard let current = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
            let version = ReleaseVersion(current)
        else { exit(2) }
        let next = ReleaseVersion("999999.999999.999999")!
        let newer = UpdateRelease(version: mode == "long" ? next : (version.nextPatch ?? next), size: 1, sha256: Data())
        let update: UpdateState
        switch mode {
        case "searching": update = .checking
        case "current": update = .current(version)
        case "available", "long": update = .available(newer)
        case "verifying": update = .verifying
        case "waiting": update = .waiting
        case "failed": update = .failed(.location)
        case "recovery": update = .failed(.recovery)
        case "downloading": update = .downloading(64)
        case "installing": update = .installing
        case "offline": update = .failed(.network)
        default: update = .idle
        }
        let source: ProfileSource =
            switch mode {
            case "managed": .managed
            case "external": .external
            case "conflict": .conflict
            case "unreadable": .unreadable
            default: .owned(.current)
            }
        let progress: ProfileSession.Progress =
            switch mode {
            case "pending": .waiting
            case "expired": .expired
            case "removing": .removing
            case "delayed": .delayed
            default: .idle
            }
        let state = MenuState(
            camera: camera, login: mode == "login" ? .needsApproval : (camera.policy == .unmanaged ? .off : .enabled),
            source: source, progress: progress, authorizing: mode == "authorizing",
            notice: mode == "error"
                ? SystemActionError.profileHandler.errorDescription
                : (mode == "locked-id" ? Approval.locked.message : nil),
            expectsRestriction: mode == "lost", update: update, automaticUpdates: mode == "downloading",
            allowsUnblock: mode != "confirmed", canRestore: mode == "recovery")
        panel.update(state)
        panel.menu.delegate = self
        status.button?.image = StatusMenu.statusImage(state.indicator)
        panel.attach(to: status)
        switch ProcessInfo.processInfo.environment["PREVIEW_THEME"] {
        case "light": panel.menu.appearance = NSAppearance(named: .aqua)
        case "dark": panel.menu.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        DispatchQueue.main.async {
            if self.output != nil, let frame = NSScreen.main?.visibleFrame {
                let width = self.panel.menu.size.width
                let x = NSEvent.mouseLocation.x < frame.midX ? frame.maxX - width - 32 : frame.minX + 32
                self.panel.menu.popUp(positioning: nil, at: .init(x: x, y: frame.maxY - 36), in: nil)
            } else {
                status.button?.performClick(nil)
            }
        }
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        panel.highlight(item)
    }

    func menuWillOpen(_ menu: NSMenu) {
        print("menu open", menu.size, menu.items.last?.title ?? "")
        fflush(nil)
        if let location = output {
            let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.export(to: location) }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func export(to location: String) {
        guard panel.menu.highlightedItem == nil, let view = panel.menu.items.first?.view?.window?.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            print("Menu was interrupted or a row was highlighted.")
            panel.menu.cancelTracking()
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        do {
            try exportMenu(rep, appearance: view.effectiveAppearance, to: URL(fileURLWithPath: location))
            exported = true
        } catch {
            print(error.localizedDescription)
            exit(1)
        }
        panel.menu.cancelTracking()
    }

    private func exportMenu(_ menu: NSBitmapImageRep, appearance: NSAppearance, to url: URL) throws {
        let frame = NSRect(origin: NSPoint(x: 22, y: 24), size: menu.size)
        let size = NSSize(width: frame.width + 44, height: frame.height + 44)
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
        else { throw CocoaError(.fileWriteUnknown) }
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        graphics.cgContext.scaleBy(x: 2, y: 2)
        let surface = NSBezierPath(roundedRect: frame, xRadius: 16, yRadius: 16)
        graphics.cgContext.saveGState()
        graphics.cgContext.setShadow(
            offset: .init(width: 0, height: -6), blur: 20,
            color: NSColor.black.withAlphaComponent(0.18).cgColor)
        NSColor(white: isDark ? 0.15 : 0.985, alpha: 1).setFill()
        surface.fill()
        graphics.cgContext.restoreGState()
        NSColor(white: isDark ? 1 : 0, alpha: 0.13).setStroke()
        surface.lineWidth = 0.6
        surface.stroke()
        menu.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        guard let result = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try result.write(to: url, options: .atomic)
    }

    func menuDidClose(_ menu: NSMenu) {
        if output != nil && !exported { exit(1) }
        item?.menu = nil
        print("menu closed")
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
