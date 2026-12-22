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
import ImageIO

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

    /// The picture at `index` the right way up. Cameras and scanners store a
    /// turned picture as the sensor saw it, with a note of how to turn it
    /// that the pixels alone don't carry: a sideways page can't be read.
    static func upright(_ source: CGImageSource, at index: Int = 0) -> CGImage? {
        guard let longest = turnedLongestSide(source, at: index) else {
            return CGImageSourceCreateImageAtIndex(source, index, nil)
        }
        return CGImageSourceCreateThumbnailAtIndex(source, index, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longest
        ] as CFDictionary)
    }

    /// The picture in a file, the right way up.
    static func picture(at url: URL) -> NSImage? {
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           turnedLongestSide(source, at: 0) != nil, let image = upright(source) {
            return NSImage(cgImage: image, size: .zero)
        }
        return NSImage(contentsOf: url)
    }

    /// The longest side in pixels of a picture that needs turning; nil for
    /// one stored the right way up.
    private static func turnedLongestSide(_ source: CGImageSource, at index: Int) -> Int? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let orientation = properties[kCGImagePropertyOrientation] as? Int, (2...8).contains(orientation),
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return max(width, height)
    }

    /// The media type of encoded image bytes, from their signature, for a
    /// `data:` URL. Images go out as JPEG, but one that couldn't be
    /// re-encoded is sent as it came — labelling every image PNG made
    /// stricter servers reject or misread it.
    static func mimeType(of data: Data) -> String {
        let bytes = [UInt8](data.prefix(12))
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if bytes.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if bytes.count >= 12, bytes.starts(with: Array("RIFF".utf8)),
           Array(bytes[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        if bytes.count >= 12, Array(bytes[4..<8]) == Array("ftyp".utf8) {
            let brand = String(decoding: bytes[8..<12], as: UTF8.self)
            if brand.hasPrefix("hei") || brand.hasPrefix("mif") { return "image/heic" }
        }
        return "image/jpeg"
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
