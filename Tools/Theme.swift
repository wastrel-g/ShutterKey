import AppKit

@MainActor
enum Theme {
    static func color(_ rgb: Int) -> NSColor {
        NSColor(
            srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
    }
    static func wave(_ context: CGContext, width: Int = 496) {
        context.saveGState()
        defer { context.restoreGState() }
        let scale = Double(width) / 704
        context.scaleBy(x: scale, y: scale)
        func bell(_ x: Double, _ center: Double, _ radius: Double) -> Double {
            let t = (x - center) / radius
            return exp(-t * t)
        }
        func dot(_ x: Double, _ y: Double, _ r: Double, _ opacity: Double, _ tone: Double) {
            guard r > 0.1, x > -r, x < 704 + r, y < 432 + r else { return }
            context.setFillColor(
                red: 0.007 + 0.016 * tone, green: 0.185 + 0.29 * tone,
                blue: 0.475 + 0.30 * tone, alpha: opacity)
            context.fillEllipse(in: CGRect(x: x - r, y: 432 - y - r, width: r * 2, height: r * 2))
        }
        for j in -12...16 {
            let v = Double(j) / 14
            for i in -12...105 {
                let x = Double(i) * 8.3 + 22 * sin(v * 2.5)
                let y = 359 + 65 * sin(x / 95 - 0.6 + 1.33 * v) + 118 * v
                let r = 3.2 * bell(x, 12, 277) * bell(v, -0.02, 1.2)
                dot(x, y, r, 0.085, 0.84)
            }
        }
        for row in -13...20 {
            let v = row < 0 ? Double(row) / 13 : Double(row) / 20
            for i in -9...104 {
                let x0 = 8.42 * Double(i)
                let x = x0 - (14 + 35 * bell(x0, 265, 172)) * v + 10 * sin(x0 / 128 + 2.7 * v)
                let crest = 287 + 91 * bell(x, 211, 155) + 78 * bell(x, 568, 245)
                let fall = 140 + 16 * sin(x / 70) - 66 * bell(x, 254, 145) - 32 * bell(x, 620, 250)
                let rise = 91 * exp(-x / 336) + 12
                let y = crest + (v < 0 ? rise : fall) * v + 5.2 * sin(v * 5 + x / 104)
                let distance = max(0, 1 - max(0, x + v * 24) / 714)
                let clearance = min(1.0, max(0.0, (565 - x) / 152 + max(0.0, (369 - y) / 49)))
                let thickness = clearance * pow(distance, 1.2) * (v < 0 ? 0.72 - 0.21 * v : 1 - 0.20 * v)
                let tone = 0.33 + 0.29 * cos(v * 3.5 + x / 114) + 0.2 * sin(x / 153 + 0.1)
                dot(x, y, 3.32 * thickness, 0.97, tone)
            }
        }
    }
}
