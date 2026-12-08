//
//  ModelImage.swift
//  LocalMind
//
//  Images as they're sent to a vision model: one size in pixels, white
//  behind transparency, JPEG.
//
//  The chat used to draw into an 800-point NSImage. Points aren't pixels, so
//  the result was 1600 px wide on a Retina Mac and 800 on another; 800 px
//  made the text in a screenshot unreadable to the model; and transparent
//  areas came out black, so a diagram or logo with dark lines on a
//  transparent background arrived as a black square. The floating bubble
//  sent its screenshots at full size — tens of megabytes of base64 from a
//  5K display.
//

import AppKit
import CoreGraphics

nonisolated enum ModelImage {
    /// Longest side, in pixels: enough for text in a screenshot to stay
    /// legible, small enough to send and process quickly.
    static let maxPixelDimension = 1568

    static func jpegData(from image: NSImage, maxPixelDimension: Int = maxPixelDimension) -> Data? {
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        return jpegData(from: cgImage, maxPixelDimension: maxPixelDimension)
    }

    static func jpegData(from data: Data, maxPixelDimension: Int = maxPixelDimension) -> Data? {
        guard let image = NSImage(data: data) else { return nil }
        return jpegData(from: image, maxPixelDimension: maxPixelDimension)
    }

    static func jpegData(from cgImage: CGImage, maxPixelDimension: Int = maxPixelDimension) -> Data? {
        let size = scaledSize(width: cgImage.width, height: cgImage.height, maxDimension: maxPixelDimension)
        guard let context = CGContext(
            data: nil,
            width: size.width,
            height: size.height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(bounds)
        context.interpolationQuality = .high
        context.draw(cgImage, in: bounds)
        guard let scaled = context.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.8])
    }

    /// Fits `width × height` inside `maxDimension` on its longest side,
    /// keeping the aspect ratio. Smaller images keep their size.
    static func scaledSize(width: Int, height: Int, maxDimension: Int) -> (width: Int, height: Int) {
        let longest = max(width, height)
        guard longest > maxDimension else { return (max(width, 1), max(height, 1)) }
        let ratio = Double(maxDimension) / Double(longest)
        return (max(1, Int((Double(width) * ratio).rounded())),
                max(1, Int((Double(height) * ratio).rounded())))
    }
}
