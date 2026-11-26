import CoreGraphics
import Foundation
import ImageIO

/// Decoded previews kept in memory (never on disk). `NSCache` is thread-safe and drops
/// entries under memory pressure; the cost of an entry is its pixel bytes.
///
/// The key is the file path + `maxPixelSize`, plus the file's size and modification date:
/// a working copy that was saved again (same path, new content) is decoded again instead of
/// showing the old picture.
public final class ImageCache: @unchecked Sendable {
    public static let shared = ImageCache()
    /// About 256 MB of decoded pixels.
    public static let defaultCostLimit = 256 * 1024 * 1024

    private final class Entry {
        let image: CGImage
        init(_ image: CGImage) { self.image = image }
    }

    private let cache = NSCache<NSString, Entry>()
    private let lock = NSLock()
    private var hits = 0, misses = 0

    public init(costLimit: Int = ImageCache.defaultCostLimit) {
        cache.totalCostLimit = costLimit
    }

    public var costLimit: Int { cache.totalCostLimit }

    /// (hits, misses) since creation, for tests and diagnostics.
    public var statistics: (hits: Int, misses: Int) { lock.withLock { (hits, misses) } }

    public static func cost(of image: CGImage) -> Int { image.bytesPerRow * image.height }

    /// `nil` when the file cannot be read (then nothing is cached either).
    public static func key(for url: URL, maxPixelSize: Int) -> String? {
        let path = url.standardizedFileURL.path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        let size = (attributes[.size] as? NSNumber)?.int64Value ?? -1
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        return "\(path)|\(maxPixelSize)|\(size)|\(modified)"
    }

    public func image(for url: URL, maxPixelSize: Int) -> CGImage? {
        guard let key = Self.key(for: url, maxPixelSize: maxPixelSize) else { return nil }
        let found = cache.object(forKey: key as NSString)?.image
        lock.withLock { if found == nil { misses += 1 } else { hits += 1 } }
        return found
    }

    public func store(_ image: CGImage, for url: URL, maxPixelSize: Int) {
        guard let key = Self.key(for: url, maxPixelSize: maxPixelSize) else { return }
        cache.setObject(Entry(image), forKey: key as NSString, cost: Self.cost(of: image))
    }

    public func removeAll() { cache.removeAllObjects() }
}

/// Off-main-thread decoding for list thumbnails, the large preview and the comparison.
/// Looks in `cache` first; a decoded image is stored there.
public enum ImageThumbnailer {
    public static func image(at url: URL, maxPixelSize: Int, cache: ImageCache? = .shared) -> CGImage? {
        if let cached = cache?.image(for: url, maxPixelSize: maxPixelSize) { return cached }
        guard let decoded = decode(url, maxPixelSize: maxPixelSize) else { return nil }
        cache?.store(decoded, for: url, maxPixelSize: maxPixelSize)
        return decoded
    }

    /// Cache only, no decoding: lets a view show a known image at once.
    public static func cachedImage(at url: URL, maxPixelSize: Int, cache: ImageCache = .shared) -> CGImage? {
        cache.image(for: url, maxPixelSize: maxPixelSize)
    }

    static func decode(_ url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
