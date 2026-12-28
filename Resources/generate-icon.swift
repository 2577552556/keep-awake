import Cocoa

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "/tmp/keepawake-icon-1024.png"
let size: CGFloat = 1024

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(size),
    pixelsHigh: Int(size),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
)!

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let fullRect = NSRect(x: 0, y: 0, width: size, height: size)
NSColor.clear.setFill()
fullRect.fill()

// macOS squircle inset
let inset: CGFloat = 92
let cardRect = fullRect.insetBy(dx: inset, dy: inset)
let radius: CGFloat = 190
let squircle = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

// Deep emerald-midnight background gradient
let bgGradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.05, green: 0.16, blue: 0.18, alpha: 1.0),
    NSColor(calibratedRed: 0.07, green: 0.34, blue: 0.28, alpha: 1.0),
    NSColor(calibratedRed: 0.10, green: 0.52, blue: 0.38, alpha: 1.0)
])!
bgGradient.draw(in: squircle, angle: 55)

// Subtle inner rim highlight
NSColor.white.withAlphaComponent(0.18).setStroke()
squircle.lineWidth = 8
squircle.stroke()

// Center SF Symbol: bolt.shield.fill
if let baseSym = NSImage(systemSymbolName: "bolt.shield.fill", accessibilityDescription: nil) {
    let config = NSImage.SymbolConfiguration(pointSize: 470, weight: .bold)
        .applying(NSImage.SymbolConfiguration(hierarchicalColor: .white))
    if let sym = baseSym.withSymbolConfiguration(config) {
        let symSize = sym.size
        let drawRect = NSRect(
            x: (size - symSize.width) / 2.0,
            y: (size - symSize.height) / 2.0 - 6,
            width: symSize.width,
            height: symSize.height
        )
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.35)
        shadow.shadowBlurRadius = 28
        shadow.shadowOffset = NSSize(width: 0, height: -12)
        shadow.set()

        sym.draw(in: drawRect)
    }
}

NSGraphicsContext.restoreGraphicsState()

if let pngData = rep.representation(using: .png, properties: [:]) {
    try pngData.write(to: URL(fileURLWithPath: outPath))
}
