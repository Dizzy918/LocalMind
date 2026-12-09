#!/usr/bin/env swift

// Renders LocalMind's app icon into LocalMind/Assets.xcassets/AppIcon.appiconset,
// the white menu-bar mark into MenuBarMark.imageset, and the landing page's
// site/icon.png.
//
//     swift scripts/make-app-icon.swift
//
// The mark: a speech bubble (an assistant you talk to) holding three linked
// nodes (a mind, and the agents that work together), on a graphite tile.
// Monochrome, like the app. Everything is drawn in a 1024-point space with
// the origin top-left, then scaled, so a change to the mark is a number edit.

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Geometry (1024 × 1024, y down)

struct P { let x, y: CGFloat }

/// The macOS tile: 824 × 824 centred, per Apple's icon grid.
let tileRect = CGRect(x: 100, y: 100, width: 824, height: 824)

/// Speech bubble body, its corner radius, and the tail's three points.
let bubbleRect = CGRect(x: 236, y: 268, width: 552, height: 412)
let bubbleRadius: CGFloat = 150
let tail = (P(x: 470, y: 660), P(x: 286, y: 792), P(x: 336, y: 610))

/// Three nodes of different sizes and the links between them: a small
/// constellation rather than a symmetric triangle, which read as an "A".
let nodes = [P(x: 404, y: 420), P(x: 628, y: 398), P(x: 548, y: 584)]
let nodeRadii: [CGFloat] = [48, 40, 58]
let linkWidth: CGFloat = 26

// MARK: - Colours

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let tileTop = rgb(0x3C3C42)
let tileBottom = rgb(0x0E0E11)
let bubbleTop = rgb(0xFFFFFF)
let bubbleBottom = rgb(0xDCDCE2)
let ink = rgb(0x17171B)

// MARK: - Paths

/// Apple's continuous-corner "squircle", as a superellipse.
func squircle(in r: CGRect, exponent n: CGFloat = 5) -> CGPath {
    let path = CGMutablePath()
    let a = r.width / 2, b = r.height / 2, cx = r.midX, cy = r.midY
    let steps = 720
    for i in 0...steps {
        let t = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(t), s = sin(t)
        let x = cx + a * (c < 0 ? -1 : 1) * pow(abs(c), 2 / n)
        let y = cy + b * (s < 0 ? -1 : 1) * pow(abs(s), 2 / n)
        i == 0 ? path.move(to: CGPoint(x: x, y: y)) : path.addLine(to: CGPoint(x: x, y: y))
    }
    path.closeSubpath()
    return path
}

func bubblePath() -> CGPath {
    let path = CGMutablePath()
    path.addRoundedRect(in: bubbleRect, cornerWidth: bubbleRadius, cornerHeight: bubbleRadius)
    // The tail: a wedge curving down-left from the body's lower edge. Drawn
    // as its own subpath and unioned at fill time (see `fillUnion`), so its
    // overlap with the body never cancels out into a seam.
    path.move(to: CGPoint(x: tail.0.x, y: tail.0.y))
    path.addQuadCurve(to: CGPoint(x: tail.1.x, y: tail.1.y), control: CGPoint(x: 380, y: 760))
    path.addQuadCurve(to: CGPoint(x: tail.2.x, y: tail.2.y), control: CGPoint(x: 318, y: 720))
    path.closeSubpath()
    return path
}

// MARK: - Drawing

/// Fills each subpath separately, so overlapping subpaths add up whatever
/// their winding direction.
func fillUnion(_ path: CGPath, in ctx: CGContext, color: CGColor) {
    ctx.setFillColor(color)
    for sub in subpaths(of: path) { ctx.addPath(sub); ctx.fillPath() }
}

/// Clips to the union of the subpaths: built as one path whose subpaths all
/// run the same way, so non-zero winding keeps the overlap.
func clipUnion(_ path: CGPath, in ctx: CGContext) {
    let union = CGMutablePath()
    for sub in subpaths(of: path) {
        union.addPath(sub.normalized(using: .winding))
    }
    ctx.addPath(union.normalized(using: .winding)); ctx.clip()
}

func subpaths(of path: CGPath) -> [CGPath] {
    path.componentsSeparated(using: .winding)
}

enum Style { case mac, fullBleed, tinted }

func render(size: Int, style: Style) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(size) / 1024
    // Flip to y-down, then scale the 1024 design space to the canvas.
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)

    let tile: CGPath
    switch style {
    case .mac:
        tile = squircle(in: tileRect)
        // The drop shadow every macOS icon carries inside its canvas.
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 30, color: rgb(0x000000, 0.38))
        ctx.addPath(tile); ctx.setFillColor(tileBottom); ctx.fillPath()
        ctx.restoreGState()
    case .fullBleed, .tinted:
        // iOS / visionOS masks the icon itself and wants it opaque, edge to edge.
        tile = CGPath(rect: CGRect(x: 0, y: 0, width: 1024, height: 1024), transform: nil)
    }

    // Tile: graphite, lighter at the top.
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    let tileColors = style == .tinted ? [rgb(0x000000), rgb(0x000000)] : [tileTop, tileBottom]
    let tileGradient = CGGradient(colorsSpace: nil, colors: tileColors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(tileGradient, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 924), options: [])
    // A faint sheen across the top third.
    if style != .tinted {
        let sheen = CGGradient(colorsSpace: nil, colors: [rgb(0xFFFFFF, 0.10), rgb(0xFFFFFF, 0)] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: 512, y: 100), end: CGPoint(x: 512, y: 470), options: [])
    }
    ctx.restoreGState()

    if style == .mac {
        // Hairline rim so the tile holds its edge on a dark Dock.
        ctx.saveGState()
        ctx.addPath(tile); ctx.clip()
        ctx.addPath(tile); ctx.setStrokeColor(rgb(0xFFFFFF, 0.14)); ctx.setLineWidth(6); ctx.strokePath()
        ctx.restoreGState()
    }

    // Bubble, with a soft shadow beneath it.
    let bubble = bubblePath()
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: rgb(0x000000, 0.45))
    fillUnion(bubble, in: ctx, color: bubbleBottom)
    ctx.restoreGState()
    ctx.saveGState()
    clipUnion(bubble, in: ctx)
    let bubbleColors = style == .tinted ? [rgb(0xFFFFFF), rgb(0xD0D0D0)] : [bubbleTop, bubbleBottom]
    let bubbleGradient = CGGradient(colorsSpace: nil, colors: bubbleColors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(bubbleGradient, start: CGPoint(x: 512, y: bubbleRect.minY), end: CGPoint(x: 512, y: tail.1.y), options: [])
    ctx.restoreGState()

    // Links, then nodes on top of them.
    ctx.setStrokeColor(ink); ctx.setLineWidth(linkWidth); ctx.setLineCap(.round)
    for (a, b) in [(0, 1), (1, 2), (2, 0)] {
        ctx.move(to: CGPoint(x: nodes[a].x, y: nodes[a].y))
        ctx.addLine(to: CGPoint(x: nodes[b].x, y: nodes[b].y))
    }
    ctx.strokePath()
    ctx.setFillColor(ink)
    for (n, r) in zip(nodes, nodeRadii) {
        ctx.fillEllipse(in: CGRect(x: n.x - r, y: n.y - r, width: r * 2, height: r * 2))
    }

    return ctx.makeImage()!
}

/// The menu-bar mark: the bubble alone, white, with the nodes and links cut
/// out of it. Strokes are heavier than the icon's so they survive 18 points.
func renderMenuBarMark(size: Int) -> CGImage {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Frame the bubble (x 236–788, y 268–792 incl. tail) in a square.
    let frame = CGRect(x: 200, y: 222, width: 620, height: 620)
    let scale = CGFloat(size) / frame.width
    ctx.translateBy(x: 0, y: CGFloat(size))
    ctx.scaleBy(x: scale, y: -scale)
    ctx.translateBy(x: -frame.minX, y: -frame.minY)
    ctx.interpolationQuality = .high

    fillUnion(bubblePath(), in: ctx, color: rgb(0xFFFFFF))

    ctx.setBlendMode(.clear)
    ctx.setStrokeColor(rgb(0x000000)); ctx.setLineWidth(46); ctx.setLineCap(.round)
    for (a, b) in [(0, 1), (1, 2), (2, 0)] {
        ctx.move(to: CGPoint(x: nodes[a].x, y: nodes[a].y))
        ctx.addLine(to: CGPoint(x: nodes[b].x, y: nodes[b].y))
    }
    ctx.strokePath()
    for (n, r) in zip(nodes, nodeRadii.map { $0 + 16 }) {
        ctx.fillEllipse(in: CGRect(x: n.x - r, y: n.y - r, width: r * 2, height: r * 2))
    }
    return ctx.makeImage()!
}

func write(_ image: CGImage, to url: URL) {
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("couldn't write \(url.path)") }
}

// MARK: - Output

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent("LocalMind/Assets.xcassets/AppIcon.appiconset")

for px in [16, 32, 64, 128, 256, 512, 1024] {
    write(render(size: px, style: .mac), to: iconset.appendingPathComponent("unknown_mac_\(px)x\(px).png"))
}
write(render(size: 1024, style: .fullBleed), to: iconset.appendingPathComponent("ios_universal_1024x1024.png"))
write(render(size: 1024, style: .fullBleed), to: iconset.appendingPathComponent("ios_universal_1024x1024_dark.png"))
write(render(size: 1024, style: .tinted), to: iconset.appendingPathComponent("ios_universal_1024x1024_tinted.png"))
write(render(size: 512, style: .mac), to: root.appendingPathComponent("site/icon.png"))

let menuBar = root.appendingPathComponent("LocalMind/Assets.xcassets/MenuBarMark.imageset")
try? FileManager.default.createDirectory(at: menuBar, withIntermediateDirectories: true)
write(renderMenuBarMark(size: 18), to: menuBar.appendingPathComponent("menubar-mark.png"))
write(renderMenuBarMark(size: 36), to: menuBar.appendingPathComponent("menubar-mark@2x.png"))
let menuBarContents = """
{
  "images" : [
    { "filename" : "menubar-mark.png", "idiom" : "mac", "scale" : "1x" },
    { "filename" : "menubar-mark@2x.png", "idiom" : "mac", "scale" : "2x" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}

"""
try! menuBarContents.write(to: menuBar.appendingPathComponent("Contents.json"), atomically: true, encoding: .utf8)
print("Wrote the app icon set, the menu-bar mark and site/icon.png")
