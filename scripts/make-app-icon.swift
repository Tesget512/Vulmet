#!/usr/bin/env swift
// Generates Vulmet AppIcon (.iconset or .icns).
// Usage: swift tools/make-app-icon.swift <output_path.{iconset|icns}>
import AppKit
import Foundation

guard CommandLine.arguments.count > 1 else {
    fputs("Usage: make-app-icon.swift <out.icns | out.iconset>\n", stderr)
    exit(2)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let wantsIcns = outputURL.pathExtension.lowercased() == "icns"
let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("vulmet-icon-\(UUID().uuidString)")
let iconsetURL = wantsIcns ? tmpRoot.appendingPathComponent("AppIcon.iconset") : outputURL

defer {
    if wantsIcns {
        try? FileManager.default.removeItem(at: tmpRoot)
    }
}

try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

func renderIcon(px: Int) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let s = CGFloat(px)
    let inset = s * 0.08
    let cardRect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let radius = s * 0.21
    let squircle = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)

    // Deep graphite-indigo background gradient
    let bgGradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.19, alpha: 1.0),
        NSColor(calibratedRed: 0.04, green: 0.22, blue: 0.34, alpha: 1.0),
        NSColor(calibratedRed: 0.06, green: 0.36, blue: 0.45, alpha: 1.0)
    ])!
    bgGradient.draw(in: squircle, angle: -55)

    // Subtle metallic rim
    NSGraphicsContext.current?.saveGraphicsState()
    squircle.addClip()
    NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.95, alpha: 0.22).setStroke()
    squircle.lineWidth = max(1.0, s * 0.025)
    squircle.stroke()
    NSGraphicsContext.current?.restoreGraphicsState()

    // Outer hexagonal Metal emblem
    let center = NSPoint(x: s * 0.5, y: s * 0.55)
    let hexR = s * 0.26
    let hex = NSBezierPath()
    for i in 0..<6 {
        let angle = CGFloat(i) * (.pi / 3.0) - (.pi / 6.0)
        let pt = NSPoint(x: center.x + hexR * cos(angle), y: center.y + hexR * sin(angle))
        if i == 0 { hex.move(to: pt) } else { hex.line(to: pt) }
    }
    hex.close()

    let emblemGrad = NSGradient(colors: [
        NSColor(calibratedRed: 0.22, green: 0.88, blue: 0.96, alpha: 0.95),
        NSColor(calibratedRed: 0.16, green: 0.52, blue: 0.98, alpha: 0.95)
    ])!
    emblemGrad.draw(in: hex, angle: -45)

    NSColor.white.withAlphaComponent(0.65).setStroke()
    hex.lineWidth = max(1.0, s * 0.015)
    hex.stroke()

    // Inner stylized chevron / play-bridge arrow
    let bolt = NSBezierPath()
    bolt.move(to: NSPoint(x: s * 0.40, y: s * 0.68))
    bolt.line(to: NSPoint(x: s * 0.62, y: s * 0.55))
    bolt.line(to: NSPoint(x: s * 0.40, y: s * 0.42))
    bolt.lineWidth = max(2.0, s * 0.055)
    bolt.lineCapStyle = .round
    bolt.lineJoinStyle = .round
    NSColor.white.withAlphaComponent(0.96).setStroke()
    bolt.stroke()

    // Crisp "Vulmet" badge bar at bottom for clear utility identity
    if px >= 32 {
        let badgeW = s * 0.56
        let badgeH = s * 0.165
        let badgeRect = NSRect(x: (s - badgeW) / 2.0, y: s * 0.145, width: badgeW, height: badgeH)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: badgeH * 0.42, yRadius: badgeH * 0.42)
        NSColor(calibratedRed: 0.05, green: 0.08, blue: 0.14, alpha: 0.88).setFill()
        badgePath.fill()
        NSColor(calibratedRed: 0.35, green: 0.90, blue: 0.98, alpha: 0.70).setStroke()
        badgePath.lineWidth = max(1.0, s * 0.01)
        badgePath.stroke()

        let text = "Vulmet" as NSString
        let font = NSFont.systemFont(ofSize: s * 0.095, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor(calibratedRed: 0.88, green: 0.97, blue: 1.0, alpha: 1.0),
        ]
        let tSize = text.size(withAttributes: attrs)
        let tRect = NSRect(
            x: badgeRect.midX - tSize.width / 2.0,
            y: badgeRect.midY - tSize.height / 2.0 - s * 0.004,
            width: tSize.width,
            height: tSize.height
        )
        text.draw(in: tRect, withAttributes: attrs)
    }

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let variants: [(String, Int)] = [
    ("16x16", 16),
    ("16x16@2x", 32),
    ("32x32", 32),
    ("32x32@2x", 64),
    ("128x128", 128),
    ("128x128@2x", 256),
    ("256x256", 256),
    ("256x256@2x", 512),
    ("512x512", 512),
    ("512x512@2x", 1024),
]

for (suffix, px) in variants {
    let data = renderIcon(px: px)
    try data.write(to: iconsetURL.appendingPathComponent("icon_\(suffix).png"))
}

if wantsIcns {
    try FileManager.default.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
    proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]
    try proc.run()
    proc.waitUntilExit()
    if proc.terminationStatus != 0 {
        fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
        exit(proc.terminationStatus)
    }
}
