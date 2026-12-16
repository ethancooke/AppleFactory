#!/usr/bin/env swift
// Generates a crisp 1280x640 GitHub / Discord / X social preview banner using
// native macOS SF Pro typography and the app's icon (zero third-party deps).
//
// Usage:
//   swift Scripts/social-preview.swift \
//     --title "MyApp" \
//     --subtitle "Free, open-source macOS utility" \
//     --meta "Native SwiftUI  ·  Apple Silicon  ·  Apache 2.0" \
//     --icon Resources/AppIcon.icns \
//     --out Assets/social-preview.png

import AppKit
import CoreGraphics
import Foundation

struct Options {
    var title = "MyApp"
    var subtitle = "Native macOS app for Apple Silicon"
    var meta = "Native SwiftUI  ·  Apple Silicon  ·  Apache 2.0"
    var iconPath: String?
    var outPath = "Assets/social-preview.png"
}

func parseArgs() -> Options {
    var opts = Options()
    var i = 1
    let args = CommandLine.arguments
    while i < args.count {
        switch args[i] {
        case "--title" where i + 1 < args.count:
            opts.title = args[i + 1]; i += 2
        case "--subtitle" where i + 1 < args.count:
            opts.subtitle = args[i + 1]; i += 2
        case "--meta" where i + 1 < args.count:
            opts.meta = args[i + 1]; i += 2
        case "--icon" where i + 1 < args.count:
            opts.iconPath = args[i + 1]; i += 2
        case "--out" where i + 1 < args.count:
            opts.outPath = args[i + 1]; i += 2
        case "-h", "--help":
            print("""
            Usage: swift Scripts/social-preview.swift [options]
              --title <text>     Main headline (default: MyApp)
              --subtitle <text>  Primary subtitle
              --meta <text>      Secondary pill/spec line
              --icon <path>      Optional .png or .icns app icon
              --out <path>       Output PNG path (default: Assets/social-preview.png)
            """)
            exit(0)
        default:
            i += 1
        }
    }
    return opts
}

func hexColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255.0,
        green: CGFloat((hex >> 8) & 0xFF) / 255.0,
        blue: CGFloat(hex & 0xFF) / 255.0,
        alpha: alpha
    )
}

func rainbowColor(t: CGFloat, alpha: CGFloat = 1.0) -> NSColor {
    let stops: [(CGFloat, UInt32)] = [
        (0.00, 0xFF4D5A),
        (0.18, 0xFF8C3B),
        (0.36, 0xF5C83D),
        (0.54, 0x6AD964),
        (0.72, 0x35C9D8),
        (0.86, 0x4E8BFF),
        (1.00, 0xA86BFF),
    ]
    let clamped = min(max(t, 0), 1)
    for idx in 0..<(stops.count - 1) {
        let (t0, c0) = stops[idx]
        let (t1, c1) = stops[idx + 1]
        if clamped >= t0 && clamped <= t1 {
            let f = (clamped - t0) / max(t1 - t0, 0.0001)
            let r0 = CGFloat((c0 >> 16) & 0xFF) / 255.0
            let g0 = CGFloat((c0 >> 8) & 0xFF) / 255.0
            let b0 = CGFloat(c0 & 0xFF) / 255.0
            let r1 = CGFloat((c1 >> 16) & 0xFF) / 255.0
            let g1 = CGFloat((c1 >> 8) & 0xFF) / 255.0
            let b1 = CGFloat(c1 & 0xFF) / 255.0
            return NSColor(
                srgbRed: r0 + (r1 - r0) * f,
                green: g0 + (g1 - g0) * f,
                blue: b0 + (b1 - b0) * f,
                alpha: alpha
            )
        }
    }
    return hexColor(0xA86BFF, alpha: alpha)
}

let opts = parseArgs()
let width = 1280
let height = 640
let size = CGSize(width: width, height: height)

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: width,
    pixelsHigh: height,
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
), let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
    fputs("ERROR: could not create graphics context\n", stderr)
    exit(1)
}
rep.size = size
NSGraphicsContext.current = nsCtx
let cg = nsCtx.cgContext
cg.setAllowsAntialiasing(true)
cg.setShouldAntialias(true)
cg.interpolationQuality = .high

// Dark slate backdrop with subtle top glow
hexColor(0x111216).setFill()
cg.fill(CGRect(origin: .zero, size: size))

let glow = CGGradient(
    colorsSpace: CGColorSpaceCreateDeviceRGB(),
    colors: [hexColor(0x232938, alpha: 0.45).cgColor, hexColor(0x111216, alpha: 0.0).cgColor] as CFArray,
    locations: [0.0, 1.0]
)!
cg.drawRadialGradient(
    glow,
    startCenter: CGPoint(x: 640, y: CGFloat(height) - 140),
    startRadius: 0,
    endCenter: CGPoint(x: 640, y: CGFloat(height) - 140),
    endRadius: 380,
    options: [.drawsAfterEndLocation]
)

let hasIcon: Bool
if let iconPath = opts.iconPath, let iconImg = NSImage(contentsOfFile: iconPath) {
    let iconSize: CGFloat = 104
    let iconRect = CGRect(x: 640 - iconSize / 2, y: CGFloat(height) - 72 - iconSize, width: iconSize, height: iconSize)
    cg.saveGState()
    cg.setShadow(offset: CGSize(width: 0, height: -8), blur: 24, color: NSColor.black.withAlphaComponent(0.55).cgColor)
    iconImg.draw(in: iconRect)
    cg.restoreGState()
    hasIcon = true
} else {
    hasIcon = false
}

func drawCentered(_ text: String, yTop: CGFloat, font: NSFont, color: NSColor, kern: CGFloat = 0) {
    let str = NSAttributedString(string: text, attributes: [
        .font: font,
        .foregroundColor: color,
        .kern: kern,
    ])
    let sz = str.size()
    str.draw(at: NSPoint(x: 640 - sz.width / 2, y: CGFloat(height) - yTop - sz.height))
}

let titleY: CGFloat = hasIcon ? 194 : 152
drawCentered(opts.title, yTop: titleY, font: .systemFont(ofSize: 66, weight: .bold), color: hexColor(0xF7F8FA), kern: -1.4)
drawCentered(opts.subtitle, yTop: titleY + 86, font: .systemFont(ofSize: 25, weight: .regular), color: hexColor(0xC8CDD6), kern: -0.2)
drawCentered(opts.meta, yTop: titleY + 128, font: .systemFont(ofSize: 18, weight: .medium), color: hexColor(0x7C8391))

// Subtle accent spectrum wave along the bottom
func waveY(t: CGFloat) -> CGFloat {
    let hpf = -0.28 * exp(-pow(t / 0.14, 2))
    let lift = 0.24 * exp(-pow((t - 0.30) / 0.14, 2))
    let dip = -0.22 * exp(-pow((t - 0.56) / 0.13, 2))
    let high = 0.30 * exp(-pow((t - 0.82) / 0.14, 2))
    return hpf + lift + dip + high
}

let xStart: CGFloat = 76
let xEnd: CGFloat = 1204
let span = xEnd - xStart
let baseY: CGFloat = 132
let floorY: CGFloat = 46
let amp: CGFloat = 155

let bars = 180
for i in 0...bars {
    let t = CGFloat(i) / CGFloat(bars)
    let x = xStart + t * span
    let y = baseY + waveY(t: t) * amp
    let g = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [rainbowColor(t: t, alpha: 0.02).cgColor, rainbowColor(t: t, alpha: 0.26).cgColor] as CFArray,
        locations: [0, 1]
    )!
    cg.saveGState()
    cg.clip(to: CGRect(x: x - 1.5, y: floorY, width: 3.0, height: max(0, y - floorY)))
    cg.drawLinearGradient(g, start: CGPoint(x: x, y: floorY), end: CGPoint(x: x, y: y), options: [])
    cg.restoreGState()
}

let samples = 240
for pass in 0..<2 {
    let lw: CGFloat = pass == 0 ? 11.0 : 4.0
    let alpha: CGFloat = pass == 0 ? 0.24 : 0.96
    for i in 0..<samples {
        let t0 = CGFloat(i) / CGFloat(samples)
        let t1 = CGFloat(i + 1) / CGFloat(samples)
        let p0 = CGPoint(x: xStart + t0 * span, y: baseY + waveY(t: t0) * amp)
        let p1 = CGPoint(x: xStart + t1 * span, y: baseY + waveY(t: t1) * amp)
        cg.saveGState()
        cg.setStrokeColor(rainbowColor(t: (t0 + t1) * 0.5, alpha: alpha).cgColor)
        cg.setLineWidth(lw)
        cg.setLineCap(.round)
        cg.move(to: p0)
        cg.addLine(to: p1)
        cg.strokePath()
        cg.restoreGState()
    }
}

let outURL = URL(fileURLWithPath: opts.outPath)
try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
guard let pngData = rep.representation(using: .png, properties: [:]) else {
    fputs("ERROR: could not encode PNG\n", stderr)
    exit(1)
}
try pngData.write(to: outURL, options: .atomic)
print("Generated \(opts.outPath) (\(width)x\(height))")
