import AppKit

@main
struct DrawIcon {
    @MainActor static func main() throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for points in [16, 32, 128, 256, 512] {
            for scale in [1, 2] {
                let pixels = points * scale
                let bitmap = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
                draw(pixels: CGFloat(pixels))
                NSGraphicsContext.restoreGraphicsState()
                let suffix = scale == 1 ? "" : "@2x"
                let name = "icon_\(points)x\(points)\(suffix).png"
                try bitmap.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name))
            }
        }
    }

    @MainActor static func draw(pixels: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.scaleBy(x: pixels / 1024, y: pixels / 1024)
        let shell = NSBezierPath(
            roundedRect: NSRect(x: 102, y: 102, width: 820, height: 820),
            xRadius: 186, yRadius: 186)
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -19), blur: 32, color: NSColor.black.withAlphaComponent(0.23).cgColor)
        NSColor.white.setFill()
        shell.fill()
        ctx.restoreGState()
        NSGradient(colors: [
            .white, NSColor(srgbRed: 0.965, green: 0.975, blue: 1, alpha: 1),
            NSColor(srgbRed: 0.81, green: 0.85, blue: 0.92, alpha: 1),
        ])?
        .draw(in: shell, angle: -90)
        NSColor.white.withAlphaComponent(0.85).setStroke()
        shell.lineWidth = 6
        shell.stroke()
        let key = NSBezierPath(ovalIn: NSRect(x: 193, y: 193, width: 638, height: 638))
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -12), blur: 28,
            color: NSColor(srgbRed: 0.03, green: 0.22, blue: 0.56, alpha: 0.32).cgColor)
        key.fill()
        ctx.restoreGState()
        NSGradient(colors: [
            NSColor(srgbRed: 0.28, green: 0.74, blue: 1, alpha: 1),
            NSColor(srgbRed: 0.0, green: 0.49, blue: 1, alpha: 1),
            NSColor(srgbRed: 0.0, green: 0.27, blue: 0.87, alpha: 1),
        ])?
        .draw(in: key, angle: -85)
        NSColor.white.withAlphaComponent(0.60).setStroke()
        key.lineWidth = 7
        key.stroke()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -7), blur: 12, color: NSColor.black.withAlphaComponent(0.14).cgColor)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(pixels <= 32 ? 70 : 61)
        ctx.addArc(
            center: CGPoint(x: 512, y: 497), radius: 172,
            startAngle: .pi * 0.69, endAngle: .pi * 2.31, clockwise: false)
        ctx.strokePath()
        ctx.move(to: CGPoint(x: 512, y: 706))
        ctx.addLine(to: CGPoint(x: 512, y: 526))
        ctx.strokePath()
    }
}
