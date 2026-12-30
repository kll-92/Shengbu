import AppKit

let destination = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)

func color(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: r/255, green: g/255, blue: b/255, alpha: alpha)
}

func rounded(_ r: NSRect, _ radius: CGFloat) -> NSBezierPath {
    NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
}

for side in [16, 32, 128, 256, 512] {
    for scale in 1...2 {
        let size = side * scale
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let context = NSGraphicsContext(bitmapImageRep: rep)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
        let base = rounded(NSRect(x: 101, y: 102, width: 822, height: 822), 190)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowOffset = NSSize(width: 0, height: -13)
        shadow.shadowBlurRadius = 25
        shadow.shadowColor = color(0, 35, 45, 0.3)
        shadow.set()
        color(0, 110, 115).setFill()
        base.fill()
        NSGraphicsContext.restoreGraphicsState()
        NSGradient(colors: [color(63, 229, 197), color(4, 155, 152), color(0, 74, 100)])!
            .draw(in: base, angle: -65)
        color(255,255,255,0.27).setStroke()
        base.lineWidth = 5
        base.stroke()
        for (x, y): (CGFloat, CGFloat) in [(342, 568), (512, 402), (682, 630)] {
            color(0, 47, 68, 0.47).setFill()
            rounded(NSRect(x: x-24, y: 275, width: 48, height: 475), 24).fill()
            color(149, 255, 231).setFill()
            rounded(NSRect(x: x-24, y: 275, width: 48, height: y-275), 24).fill()
            let knob = NSBezierPath(ovalIn: NSRect(x: x-60, y: y-60, width: 120, height: 120))
            NSGraphicsContext.saveGraphicsState()
            shadow.shadowOffset = NSSize(width: 0, height: -8)
            shadow.shadowBlurRadius = 14
            shadow.set()
            NSColor.white.setFill()
            knob.fill()
            NSGraphicsContext.restoreGraphicsState()
            NSGradient(starting: .white, ending: color(218,250,246))!.draw(in: knob, angle: -90)
        }
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(side)x\(side)" + (scale == 2 ? "@2x" : "") + ".png"
        try rep.representation(using: .png, properties: [:])!.write(to: destination.appendingPathComponent(name))
    }
}
