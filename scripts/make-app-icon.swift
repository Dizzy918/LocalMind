#!/usr/bin/env swift

// Renders LocalMind's app icon into LocalMind/Assets.xcassets/AppIcon.appiconset.
//
//     swift scripts/make-app-icon.swift
//
// The mark is the SF Symbol the app has always used, brain.head.profile, in
// black on a light tile: the same look as the landing page's icon tile
// (site/index.html, .icon-tile). Rendered here as a real macOS icon, with
// Apple's margins, continuous corners and drop shadow, instead of a bare
// glyph on a white square.

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let symbolName = "brain.head.profile"

/// The macOS tile: 824 × 824 centred in 1024, per Apple's icon grid.
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)
/// How much of the tile the glyph's longer side fills, and how heavy its
/// strokes are, by output size: small sizes get a bigger, bolder glyph, as
/// Apple's own icons do, or the thin strokes blur into grey.
func glyphStyle(for px: Int) -> (fraction: CGFloat, weight: NSFont.Weight) {
    switch px {
    case ...32: return (0.74, .bold)
    case ...64: return (0.68, .semibold)
    default: return (0.62, .regular)
    }
}

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Apple's continuous-corner tile, as a superellipse.
func squircle(in r: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = r.width / 2, b = r.height / 2
    for i in 0...720 {
        let t = CGFloat(i) / 720 * 2 * .pi
        let c = cos(t), s = sin(t)
        let p = CGPoint(x: r.midX + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n),
                        y: r.midY + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n))
        i == 0 ? path.move(to: p) : path.addLine(to: p)
    }
    path.closeSubpath()
    return path
}

/// The symbol, drawn at high resolution in one colour.
func glyph(color: NSColor, weight: NSFont.Weight) -> CGImage {
    let config = NSImage.SymbolConfiguration(pointSize: 600, weight: weight)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
        .withSymbolConfiguration(config) else { fatalError("no symbol \(symbolName)") }
    var rect = CGRect(origin: .zero, size: symbol.size)
    guard let image = symbol.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
        fatalError("couldn't rasterize \(symbolName)")
    }
    return image
}

enum Style { case mac, fullBleed, dark, tinted }

func render(size: Int, style: Style) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    ctx.scaleBy(x: scale, y: scale)          // 1024 design space, y up
    ctx.interpolationQuality = .high

    let tile: CGPath
    if style == .mac {
        tile = squircle(in: tileRect)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: rgb(0x000000, 0.32))
        ctx.addPath(tile); ctx.setFillColor(rgb(0xECECF0)); ctx.fillPath()
        ctx.restoreGState()
    } else {
        // iOS / visionOS mask the icon themselves and want it opaque, edge to edge.
        tile = CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil)
    }

    // Tile: the landing page's gradient (white → #ececf0 → #c9c9d2), lit from the top left.
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let colors: [CGColor]
    switch style {
    case .mac, .fullBleed: colors = [rgb(0xFFFFFF), rgb(0xECECF0), rgb(0xC9C9D2)]
    case .dark: colors = [rgb(0x3A3A40), rgb(0x1E1E22), rgb(0x0E0E11)]
    case .tinted: colors = [rgb(0x000000), rgb(0x000000), rgb(0x000000)]
    }
    let gradient = CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: [0, 0.55, 1])!
    let box = style == .mac ? tileRect : CGRect(x: 0, y: 0, width: 1024, height: 1024)
    ctx.drawLinearGradient(gradient, start: CGPoint(x: box.minX, y: box.maxY), end: CGPoint(x: box.maxX, y: box.minY), options: [])
    ctx.restoreGState()

    if style == .mac {
        // A hairline rim so the light tile holds its edge on a light Dock.
        ctx.saveGState()
        ctx.addPath(tile); ctx.clip()
        ctx.addPath(tile); ctx.setStrokeColor(rgb(0x000000, 0.10)); ctx.setLineWidth(5); ctx.strokePath()
        ctx.restoreGState()
    }

    // The glyph, centred, with a soft shadow beneath it.
    let ink: NSColor = (style == .dark || style == .tinted) ? .white : NSColor(srgbRed: 0.09, green: 0.09, blue: 0.11, alpha: 1)
    let (fraction, weight) = glyphStyle(for: size)
    let mark = glyph(color: ink, weight: weight)
    let aspect = CGFloat(mark.width) / CGFloat(mark.height)
    let side = box.width * fraction
    let w = aspect >= 1 ? side : side * aspect
    let h = aspect >= 1 ? side / aspect : side
    let glyphRect = CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    ctx.saveGState()
    if style != .tinted {
        ctx.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: rgb(0x000000, 0.22))
    }
    ctx.draw(mark, in: glyphRect)
    ctx.restoreGState()

    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("couldn't write \(url.path)") }
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("LocalMind/Assets.xcassets/AppIcon.appiconset")

for px in [16, 32, 64, 128, 256, 512, 1024] {
    write(render(size: px, style: .mac), to: iconset.appendingPathComponent("unknown_mac_\(px)x\(px).png"))
}
write(render(size: 1024, style: .fullBleed), to: iconset.appendingPathComponent("ios_universal_1024x1024.png"))
write(render(size: 1024, style: .dark), to: iconset.appendingPathComponent("ios_universal_1024x1024_dark.png"))
write(render(size: 1024, style: .tinted), to: iconset.appendingPathComponent("ios_universal_1024x1024_tinted.png"))
print("Wrote the app icon set")
