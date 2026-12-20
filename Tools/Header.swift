import AppKit

@main
@MainActor
struct Header {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        guard let icon = NSImage(contentsOfFile: CommandLine.arguments[2]) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for dark in [false, true] {
            let name = dark ? "header-dark.png" : "header-light.png"
            try banner(icon: icon, dark: dark).write(to: directory.appendingPathComponent(name))
        }
    }

    private static func banner(icon: NSImage, dark: Bool) throws -> Data {
        let width = 864
        let height = 184
        guard
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 2 * width, pixelsHigh: 2 * height,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: bitmap)
        else {
            throw CocoaError(.fileWriteUnknown)
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = graphics
        let context = graphics.cgContext
        context.scaleBy(x: 2, y: 2)
        graphics.imageInterpolation = .high
        let bounds = NSRect(x: 0, y: 0, width: width, height: height)
        let background = NSBezierPath(roundedRect: bounds, xRadius: 22, yRadius: 22)
        background.addClip()
        let colors = dark ? [0x0F1E33, 0x152D4C] : [0xF9FBFF, 0xE9F3FF]
        NSGradient(colors: colors.map(Theme.color))?.draw(in: bounds, angle: -88)
        for flipped in [false, true] {
            context.saveGState()
            if flipped {
                context.translateBy(x: bounds.width, y: bounds.height)
                context.scaleBy(x: -1, y: -1)
            }
            context.translateBy(x: 0, y: -15)
            context.scaleBy(x: 0.65, y: 0.65)
            if dark { context.setBlendMode(.screen) }
            Theme.wave(context)
            context.restoreGState()
        }
        let title = NSAttributedString(
            string: "ShutterKey",
            attributes: [
                .font: NSFont.systemFont(ofSize: 55, weight: .semibold),
                .foregroundColor: Theme.color(dark ? 0xF5FAFF : 0x102640),
                .kern: -1.35,
            ])
        let side: CGFloat = 110
        let text = title.size()
        let x = round((bounds.width - text.width - side - 9) / 2)
        icon.draw(in: NSRect(x: x, y: bounds.midY - side / 2, width: side, height: side))
        title.draw(at: NSPoint(x: x + side + 9, y: round(bounds.midY - text.height / 2 + 3)))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return data
    }
}
