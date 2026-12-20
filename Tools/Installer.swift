import AppKit

@main
@MainActor
struct InstallerDesign {
    static let width = 496
    static let height = 304
    static let iconY = 148
    static let iconSize = 88
    static let iconX = 143
    static let caption = "Created by wstrl"
    static let heading = "ShutterKey"
    static let hint = "Перетащите в «Программы»"

    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        for scale in [1, 2] {
            guard
                let pixels = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width * scale, pixelsHigh: height * scale, bitsPerSample: 8,
                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                    bytesPerRow: 0, bitsPerPixel: 0),
                let graphics = NSGraphicsContext(bitmapImageRep: pixels)
            else { throw CocoaError(.fileWriteUnknown) }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = graphics
            graphics.cgContext.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            Theme.wave(graphics.cgContext, width: width)
            label(heading, y: 22, size: 24, weight: .semibold, ink: 0x102640)
            label(hint, y: 56, size: 13, weight: .regular, ink: 0x526479)
            label("Drag to Applications", y: 74, size: 12, weight: .regular, ink: 0x526479)
            label(caption, y: CGFloat(height - 34), size: 12, weight: .medium, ink: 0x445C78, trailing: 21)
            arrow()
            NSGraphicsContext.restoreGraphicsState()
            pixels.size = NSSize(width: width, height: height)
            guard
                let tiff = pixels.representation(
                    using: .tiff,
                    properties: [.compressionMethod: NSNumber(value: NSBitmapImageRep.TIFFCompression.lzw.rawValue)]
                )
            else { throw CocoaError(.fileWriteUnknown) }
            try tiff.write(to: directory.appendingPathComponent(scale == 1 ? "Wave.tiff" : "Wave@2x.tiff"))
        }
        let layout = ["width": width, "height": height, "iconSize": iconSize, "iconY": iconY, "iconX": iconX]
        try JSONEncoder().encode(layout).write(to: directory.appendingPathComponent("layout.json"))
    }

    static func label(
        _ text: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, ink: Int, trailing: CGFloat? = nil
    ) {
        let line = NSAttributedString(
            string: text,
            attributes: [
                .font: NSFont.systemFont(ofSize: size, weight: weight),
                .foregroundColor: Theme.color(ink),
            ])
        let measured = line.size()
        let origin = trailing.map { CGFloat(width) - $0 - measured.width } ?? (CGFloat(width) - measured.width) / 2
        line.draw(
            at: CGPoint(
                x: round(origin),
                y: CGFloat(height) - y - measured.height))
    }
    static func arrow() {
        let cx = CGFloat(width) / 2
        let cy = CGFloat(height - iconY)
        let path = NSBezierPath()
        path.lineWidth = 3.1
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        path.move(to: NSPoint(x: cx - 22, y: cy))
        path.line(to: NSPoint(x: cx + 22, y: cy))
        path.move(to: NSPoint(x: cx + 11, y: cy + 11))
        path.line(to: NSPoint(x: cx + 22, y: cy))
        path.line(to: NSPoint(x: cx + 11, y: cy - 11))
        Theme.color(0x1870CE).setStroke()
        path.stroke()
    }
}
