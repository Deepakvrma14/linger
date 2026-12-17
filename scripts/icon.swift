// Draws Resources/AppIcon.icns: a cursor at dusk that stays lit, with the places it has been still glowing behind it.
// Run it again after a change: swift scripts/icon.swift
import AppKit
import SwiftUI

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: alpha)
}
func gradient(_ stops: [(CGFloat, CGColor)]) -> CGGradient { CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map(\.1) as CFArray, locations: stops.map(\.0))! }

/// Everything is measured on Apple's grid of 1024 points, where the body of an icon is 824 wide.
func draw(_ g: CGContext, pixels: Int) {
    let body = CGRect(x: 100, y: 100, width: 824, height: 824)
    let outline = RoundedRectangle(cornerRadius: 185.4, style: .continuous).path(in: body).cgPath
    let isSmall = pixels <= 32

    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -10 * CGFloat(pixels) / 1024), blur: 24 * CGFloat(pixels) / 1024, color: color(0, 0.35))
    g.addPath(outline); g.setFillColor(color(0x20242C)); g.fillPath()
    g.restoreGState()

    g.saveGState()
    g.addPath(outline); g.clip()
    // Night above, the last light below.
    g.drawLinearGradient(gradient([(0, color(0x171A21)), (0.5, color(0x222733)), (0.82, color(0x354056)), (1, color(0x4A5670))]), start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])

    // The prompt, then the places where the cursor was, then the cursor.
    let width: CGFloat = isSmall ? 132 : 102, height: CGFloat = isSmall ? 310 : 232, gap: CGFloat = isSmall ? 46 : 34, sign: CGFloat = isSmall ? 112 : 92
    let trail: [CGFloat] = isSmall ? [0.34] : [0.16, 0.36], bars = trail.count + 1
    var x = 520 - (sign + gap * 1.5 + CGFloat(bars) * width + CGFloat(bars - 1) * gap) / 2

    g.setStrokeColor(color(0xD9DCE3)); g.setLineWidth(isSmall ? 66 : 46); g.setLineCap(.round); g.setLineJoin(.round)
    let half: CGFloat = isSmall ? 108 : 84
    g.move(to: CGPoint(x: x, y: 512 + half)); g.addLine(to: CGPoint(x: x + sign - 10, y: 512)); g.addLine(to: CGPoint(x: x, y: 512 - half)); g.strokePath()
    x += sign + gap * 1.5

    for i in 0 ..< bars {
        let bar = CGRect(x: x, y: 512 - height / 2, width: width, height: height), path = CGPath(roundedRect: bar, cornerWidth: 22, cornerHeight: 22, transform: nil)
        if i < trail.count {
            g.addPath(path); g.setFillColor(color(0xC9D6EC, trail[i])); g.fillPath()
        } else {
            // The light it throws on what is around it.
            let middle = CGPoint(x: bar.midX, y: bar.midY)
            g.drawRadialGradient(gradient([(0, color(0xF2B84B, 0.42)), (0.45, color(0xF2B84B, 0.12)), (1, color(0xF2B84B, 0))]), startCenter: middle, startRadius: 0, endCenter: middle, endRadius: 330, options: [])
            g.saveGState(); g.addPath(path); g.clip()
            g.drawLinearGradient(gradient([(0, color(0xFFD27A)), (1, color(0xEFAE38))]), start: CGPoint(x: 0, y: bar.maxY), end: CGPoint(x: 0, y: bar.minY), options: [])
            g.restoreGState()
        }
        x += width + gap
    }
    g.restoreGState()
}

func picture(_ pixels: Int) -> Data {
    let g = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    g.scaleBy(x: CGFloat(pixels) / 1024, y: CGFloat(pixels) / 1024)
    draw(g, pixels: pixels)
    return NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!
}

let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let set = FileManager.default.temporaryDirectory.appending(path: "AppIcon-\(ProcessInfo.processInfo.processIdentifier).iconset")
try! FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try! picture(size).write(to: set.appending(path: "icon_\(size)x\(size).png"))
    try! picture(size * 2).write(to: set.appending(path: "icon_\(size)x\(size)@2x.png"))
}
let icon = Process()
icon.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
icon.arguments = ["-c", "icns", set.path, "-o", project.appending(path: "Resources/AppIcon.icns").path]
try! icon.run(); icon.waitUntilExit()
try? FileManager.default.removeItem(at: set)
print(icon.terminationStatus == 0 ? "Made Resources/AppIcon.icns" : "iconutil failed")
