//
//  DecodedImageCache.swift
//  LocalMind
//
//  Images in messages were decoded again on every redraw of the message,
//  and hovering a message redraws it: a full-size photo was decompressed
//  each time the pointer crossed it, and a chat with a few of them
//  stuttered. Each is now decoded once and kept while there's room.
//

import AppKit

nonisolated final class DecodedImageCache: @unchecked Sendable {
    static let shared = DecodedImageCache()

    /// NSCache is safe from any thread, and lets images go under memory
    /// pressure.
    private let cache = NSCache<NSString, NSImage>()

    init(countLimit: Int = 64) {
        cache.countLimit = countLimit
    }

    /// The image cached under `key`, or the one `make` decodes, cached.
    func image(forKey key: String, make: () -> NSImage?) -> NSImage? {
        if let hit = cache.object(forKey: key as NSString) { return hit }
        guard let image = make() else { return nil }
        cache.setObject(image, forKey: key as NSString)
        return image
    }

    /// A key for image data not tied to a message (an avatar, a picture
    /// waiting in the message field). Data's own hash reads only its first
    /// bytes, and photos from one camera begin alike; this adds samples from
    /// the middle and the end.
    static func fingerprint(of data: Data) -> String {
        var hasher = Hasher()
        hasher.combine(data.count)
        // Every byte of each sample, read directly.
        for sample in [data.prefix(256), data.dropFirst(data.count / 2).prefix(1024), data.suffix(4096)] {
            sample.withUnsafeBytes { hasher.combine(bytes: $0) }
        }
        return "\(data.count)-\(hasher.finalize())"
    }

    /// One of a message's images: keyed by the message, its place in it and
    /// the data's size, so a message whose image changes doesn't show the
    /// old one.
    func image(for data: Data, messageID: UUID, index: Int = 0) -> NSImage? {
        image(forKey: "\(messageID.uuidString)-\(index)-\(data.count)") { NSImage(data: data) }
    }
}
