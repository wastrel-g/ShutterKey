import AppKit

@main
struct Preview {
    @MainActor static func main() {
        let app = NSApplication.shared
        let driver = PreviewDriver()
        app.delegate = driver
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(driver) { app.run() }
    }
}

@MainActor
private final class PreviewDriver: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let panel = StatusMenu(
        bundle: Bundle(
            url: Bundle.main.bundleURL
                .appendingPathComponent("ShutterKey.app")) ?? .main)
    private var item: NSStatusItem?
    private let mode = CommandLine.arguments.dropFirst().first ?? "locked"

    func applicationDidFinishLaunching(_ notification: Notification) {
        let camera: CameraState
        switch mode {
        case "free", "pending", "lost": camera = .init(policy: .unmanaged, activity: .idle)
        case "busy": camera = .init(policy: .unmanaged, activity: .active)
        case "unverified": camera = .init(policy: .denied, activity: .unknown)
        case "checking": camera = .init(policy: .denied, activity: .checking)
        default: camera = .init(policy: .denied, activity: .unavailable)
        }
        let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = status
        let version = ReleaseVersion("0.5.3")!
        let newer = UpdateRelease(version: ReleaseVersion("0.5.4")!, size: 1, sha256: Data())
        let update: UpdateState
        switch mode {
        case "searching": update = .checking
        case "current": update = .current(version)
        case "available": update = .available(newer)
        case "downloading": update = .downloading(64)
        case "installing": update = .installing
        case "offline": update = .failed(.network)
        default: update = .idle
        }
        panel.update(
            .init(
                camera: camera, login: ["free", "pending", "busy"].contains(mode) ? .off : .enabled,
                includeLogin: mode == "free", pending: mode == "pending", expectsRestriction: mode == "lost",
                update: update, automaticUpdates: mode == "downloading"))
        panel.menu.delegate = self
        status.button?.image = StatusMenu.powerImage(blocked: camera.isBlocked)
        panel.attach(to: status)
        switch ProcessInfo.processInfo.environment["PREVIEW_THEME"] {
        case "light": panel.menu.appearance = NSAppearance(named: .aqua)
        case "dark": panel.menu.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        DispatchQueue.main.async {
            status.button?.performClick(nil)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        print("menu open", menu.size, menu.items.last?.title ?? "")
        fflush(nil)
        if let location = ProcessInfo.processInfo.environment["PREVIEW_OUTPUT"] {
            let timer = Timer(timeInterval: 0.4, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.export(to: location) }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
    }

    private func export(to location: String) {
        guard let view = panel.menu.items.first?.view?.window?.contentView,
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else {
            print("No window for menu view")
            panel.menu.cancelTracking()
            return
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        do {
            try exportMenu(rep, appearance: view.effectiveAppearance, to: URL(fileURLWithPath: location))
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
        item?.menu = nil
        print("menu closed")
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}
