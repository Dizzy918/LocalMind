//
//  ModelImageTests.swift
//  LocalMindTests
//
//  Images reach vision models at a fixed pixel size, on white.
//

import XCTest
import AppKit
import ImageIO
@testable import LocalMind

final class ModelImageTests: XCTestCase {

    func testLargeImagesShrinkToTheLimitKeepingTheirShape() {
        let size = ModelImage.scaledSize(width: 5120, height: 2880, maxDimension: 1568)
        XCTAssertEqual(size.width, 1568)
        XCTAssertEqual(size.height, 882)

        let tall = ModelImage.scaledSize(width: 1000, height: 4000, maxDimension: 1568)
        XCTAssertEqual(tall.height, 1568)
        XCTAssertEqual(tall.width, 392)
    }

    func testSmallImagesKeepTheirSize() {
        let size = ModelImage.scaledSize(width: 640, height: 480, maxDimension: 1568)
        XCTAssertEqual(size.width, 640)
        XCTAssertEqual(size.height, 480)
    }

    /// A fully transparent image: what a logo's background looks like.
    private func transparentImage(width: Int, height: Int) throws -> CGImage {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.clear(CGRect(x: 0, y: 0, width: width, height: height))
        return try XCTUnwrap(context.makeImage())
    }

    func testOutputIsAJPEGAtThePixelLimit() throws {
        let data = try XCTUnwrap(ModelImage.jpegData(from: transparentImage(width: 3000, height: 1500)))
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8], "JPEG signature")
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsWide, 1568)
        XCTAssertEqual(rep.pixelsHigh, 784)
    }

    func testTransparencyBecomesWhiteNotBlack() throws {
        let data = try XCTUnwrap(ModelImage.jpegData(from: transparentImage(width: 40, height: 40)))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let color = try XCTUnwrap(rep.colorAt(x: 20, y: 20)?.usingColorSpace(.deviceRGB))
        XCTAssertGreaterThan(color.redComponent, 0.95)
        XCTAssertGreaterThan(color.greenComponent, 0.95)
        XCTAssertGreaterThan(color.blueComponent, 0.95)
    }

    /// A phone photo held upright is stored lying down, with a note to turn it.
    func testATurnedPhotoComesOutTheRightWayUp() throws {
        // 60 × 20, red on the left; "turn clockwise" puts the red on top.
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 60, height: 20, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 60, height: 20))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 20))
        let stored = try XCTUnwrap(context.makeImage())

        for type in ["public.jpeg", "public.tiff"] {
            let data = NSMutableData()
            let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
            CGImageDestinationAddImage(destination, stored, [
                kCGImagePropertyOrientation: 6, kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFOrientation: 6]
            ] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("turned-\(UUID().uuidString)")
            try (data as Data).write(to: url)
            defer { try? FileManager.default.removeItem(at: url) }

            let picture = try XCTUnwrap(ModelImage.picture(at: url), type)
            let sent = try XCTUnwrap(ModelImage.jpegData(from: picture), type)
            let rep = try XCTUnwrap(NSBitmapImageRep(data: sent), type)
            XCTAssertEqual([rep.pixelsWide, rep.pixelsHigh], [20, 60], type)
            let top = try XCTUnwrap(rep.colorAt(x: 10, y: 8)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(top.redComponent, top.blueComponent, type)

            let page = try XCTUnwrap(OlderDocuments.pages(ofImage: data as Data).first, type)
            XCTAssertEqual([page.width, page.height], [20, 60], type)
        }
    }

    func testMimeTypeComesFromTheBytes() throws {
        let jpeg = try XCTUnwrap(ModelImage.jpegData(from: transparentImage(width: 8, height: 8)))
        XCTAssertEqual(ModelImage.mimeType(of: jpeg), "image/jpeg")
        XCTAssertEqual(ModelImage.mimeType(of: Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])), "image/png")
        XCTAssertEqual(ModelImage.mimeType(of: Data("GIF89a".utf8)), "image/gif")
        XCTAssertEqual(ModelImage.mimeType(of: Data("RIFF\0\0\0\0WEBPVP8 ".utf8)), "image/webp")
        XCTAssertEqual(ModelImage.mimeType(of: Data([0, 0, 0, 0x18] + Array("ftypheic".utf8))), "image/heic")
        XCTAssertEqual(ModelImage.mimeType(of: Data()), "image/jpeg", "unknown bytes fall back to JPEG")
    }
}

final class DecodedImageCacheTests: XCTestCase {
    func testDecodesOncePerKey() {
        let cache = DecodedImageCache(countLimit: 4)
        var decodes = 0
        let make: () -> NSImage? = { decodes += 1; return NSImage(size: NSSize(width: 2, height: 2)) }
        let first = cache.image(forKey: "a", make: make)
        let second = cache.image(forKey: "a", make: make)
        XCTAssertNotNil(first)
        XCTAssertTrue(first === second)
        XCTAssertEqual(decodes, 1)
    }

    func testUndecodableDataIsNotCached() {
        let cache = DecodedImageCache()
        XCTAssertNil(cache.image(for: Data("not an image".utf8), messageID: UUID()))
    }
}

final class ImageFingerprintTests: XCTestCase {
    func testSameStartAndSizeButDifferentEndsDiffer() {
        var a = Data(repeating: 7, count: 10_000)
        var b = a
        a[9_999] = 1
        b[9_999] = 2
        XCTAssertNotEqual(DecodedImageCache.fingerprint(of: a), DecodedImageCache.fingerprint(of: b))
        XCTAssertEqual(DecodedImageCache.fingerprint(of: a), DecodedImageCache.fingerprint(of: a))
    }
}
