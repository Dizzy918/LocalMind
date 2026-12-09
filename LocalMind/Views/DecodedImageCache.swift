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

    /// A message's image: keyed by the message and the data's size, so a
    /// message whose image changes doesn't show the old one.
    func image(for data: Data, messageID: UUID) -> NSImage? {
        image(forKey: "\(messageID.uuidString)-\(data.count)") { NSImage(data: data) }
    }
}
