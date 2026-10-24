import AppKit
import Foundation

let canvasSize = CGSize(width: 1024, height: 1024)
let image = NSImage(size: canvasSize)

image.lockFocus()
guard let context = NSGraphicsContext.current?.cgContext else {
    fatalError("Unable to create graphics context")
}

context.setAllowsAntialiasing(true)
context.setShouldAntialias(true)
context.clear(CGRect(origin: .zero, size: canvasSize))

let shellRect = CGRect(x: 66, y: 66, width: 892, height: 892)
let shellPath = NSBezierPath(roundedRect: shellRect, xRadius: 210, yRadius: 210)

context.saveGState()
context.setShadow(offset: CGSize(width: 0, height: -22), blur: 38, color: NSColor.black.withAlphaComponent(0.38).cgColor)
let shellGradient = NSGradient(colorsAndLocations:
    (NSColor(calibratedRed: 0.12, green: 0.14, blue: 0.17, alpha: 1), 0),
    (NSColor(calibratedRed: 0.035, green: 0.045, blue: 0.06, alpha: 1), 1)
)!
shellGradient.draw(in: shellPath, angle: -90)
context.restoreGState()

NSColor.white.withAlphaComponent(0.13).setStroke()
shellPath.lineWidth = 4
shellPath.stroke()

let panelRect = CGRect(x: 180, y: 225, width: 664, height: 574)
let panelPath = NSBezierPath(roundedRect: panelRect, xRadius: 78, yRadius: 78)
NSColor(calibratedRed: 0.09, green: 0.105, blue: 0.13, alpha: 1).setFill()
panelPath.fill()
NSColor.white.withAlphaComponent(0.1).setStroke()
panelPath.lineWidth = 3
panelPath.stroke()

func drawCircle(center: CGPoint, radius: CGFloat, color: NSColor) {
    color.setFill()
    NSBezierPath(ovalIn: CGRect(
        x: center.x - radius,
        y: center.y - radius,
        width: radius * 2,
        height: radius * 2
    )).fill()
}

func drawLine(from start: CGPoint, to end: CGPoint, color: NSColor, width: CGFloat) {
    let path = NSBezierPath()
    path.move(to: start)
    path.line(to: end)
    path.lineWidth = width
    path.lineCapStyle = .round
    color.setStroke()
    path.stroke()
}

let cyan = NSColor(calibratedRed: 0.16, green: 0.83, blue: 0.88, alpha: 1)
let green = NSColor(calibratedRed: 0.36, green: 0.91, blue: 0.58, alpha: 1)
let coral = NSColor(calibratedRed: 1.0, green: 0.38, blue: 0.31, alpha: 1)
let muted = NSColor.white.withAlphaComponent(0.28)

drawCircle(center: CGPoint(x: 265, y: 727), radius: 13, color: coral)
drawCircle(center: CGPoint(x: 310, y: 727), radius: 13, color: NSColor(calibratedRed: 1.0, green: 0.76, blue: 0.25, alpha: 1))
drawCircle(center: CGPoint(x: 355, y: 727), radius: 13, color: green)
let statusSlot = NSBezierPath(roundedRect: CGRect(x: 590, y: 713, width: 150, height: 28), xRadius: 14, yRadius: 14)
NSColor.white.withAlphaComponent(0.13).setFill()
statusSlot.fill()

let railX: CGFloat = 335
drawLine(from: CGPoint(x: railX, y: 332), to: CGPoint(x: railX, y: 646), color: muted, width: 18)

let rows: [(CGFloat, NSColor, CGFloat)] = [
    (620, cyan, 30),
    (488, green, 30),
    (356, coral, 30)
]

for (y, color, radius) in rows {
    drawLine(from: CGPoint(x: railX, y: y), to: CGPoint(x: 650, y: y), color: color.withAlphaComponent(0.86), width: 20)
    drawCircle(center: CGPoint(x: railX, y: y), radius: radius + 13, color: NSColor(calibratedWhite: 0.06, alpha: 1))
    drawCircle(center: CGPoint(x: railX, y: y), radius: radius, color: color)
    drawCircle(center: CGPoint(x: 650, y: y), radius: 42, color: NSColor(calibratedWhite: 0.06, alpha: 1))
    drawCircle(center: CGPoint(x: 650, y: y), radius: 29, color: color)
}

drawCircle(center: CGPoint(x: 638, y: 630), radius: 9, color: NSColor.white.withAlphaComponent(0.68))

let footerSlot = NSBezierPath(roundedRect: CGRect(x: 264, y: 275, width: 476, height: 22), xRadius: 11, yRadius: 11)
NSColor.white.withAlphaComponent(0.09).setFill()
footerSlot.fill()

image.unlockFocus()

guard let tiff = image.tiffRepresentation,
      let bitmap = NSBitmapImageRep(data: tiff),
      let png = bitmap.representation(using: .png, properties: [:]) else {
    fatalError("Unable to encode icon")
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments.dropFirst().first ?? "AppIcon.png")
try FileManager.default.createDirectory(
    at: outputURL.deletingLastPathComponent(),
    withIntermediateDirectories: true
)
try png.write(to: outputURL, options: .atomic)
