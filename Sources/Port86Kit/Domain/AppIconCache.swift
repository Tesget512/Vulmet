import AppKit
import Foundation
import ImageIO

private struct DecodedIconBox: @unchecked Sendable {
    let image: NSImage
    let cost: Int
}

public final class AppIconCache: @unchecked Sendable {
    public static let shared = AppIconCache()

    private struct CacheToken: Equatable {
        let global: UInt64
        let key: UInt64
    }

    private let cache: NSCache<NSString, NSImage>
    private let lock = NSLock()
    private var inFlight: [String: (token: CacheToken, task: Task<DecodedIconBox?, Never>)] = [:]
    private var globalGeneration: UInt64 = 0
    private var keyGenerations: [String: UInt64] = [:]

    public init(countLimit: Int = 256, totalCostLimit: Int = 64 * 1024 * 1024) {
        let storage = NSCache<NSString, NSImage>()
        storage.countLimit = countLimit
        storage.totalCostLimit = totalCostLimit
        self.cache = storage
    }

    public func cachedImage(forPath path: String) -> NSImage? {
        guard let key = Self.normalizedKey(for: path) else { return nil }
        return cache.object(forKey: key as NSString)
    }

    public func loadImage(forPath path: String) async -> NSImage? {
        guard let key = Self.normalizedKey(for: path) else { return nil }
        if let hit = cache.object(forKey: key as NSString) {
            return hit
        }

        let (task, taskToken): (Task<DecodedIconBox?, Never>, CacheToken) = lock.withLock {
            if let existing = inFlight[key] {
                return (existing.task, existing.token)
            }
            let currentToken = CacheToken(global: globalGeneration, key: keyGenerations[key] ?? 0)
            let task = Task.detached(priority: .utility) {
                Self.decodeImageFromDisk(path: key)
            }
            inFlight[key] = (token: currentToken, task: task)
            return (task, currentToken)
        }

        let decoded = await task.value

        lock.withLock {
            if let existing = inFlight[key], existing.token == taskToken {
                inFlight.removeValue(forKey: key)
            }
            let latestToken = CacheToken(global: globalGeneration, key: keyGenerations[key] ?? 0)
            if let decoded, latestToken == taskToken {
                cache.setObject(decoded.image, forKey: key as NSString, cost: decoded.cost)
            }
        }

        return decoded?.image
    }

    public func invalidate(path: String) {
        guard let key = Self.normalizedKey(for: path) else { return }
        lock.withLock {
            keyGenerations[key, default: 0] &+= 1
            cache.removeObject(forKey: key as NSString)
            if let existing = inFlight.removeValue(forKey: key) {
                existing.task.cancel()
            }
        }
    }

    public func removeAll() {
        lock.withLock {
            globalGeneration &+= 1
            keyGenerations.removeAll()
            cache.removeAllObjects()
            for entry in inFlight.values {
                entry.task.cancel()
            }
            inFlight.removeAll()
        }
    }

    private static func normalizedKey(for rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func decodeImageFromDisk(path: String) -> DecodedIconBox? {
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        let url = URL(fileURLWithPath: path)

        if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            let count = CGImageSourceGetCount(source)
            if count > 0 {
                let bestIndex = selectBestImageIndex(in: source, count: count)
                let options: [CFString: Any] = [
                    kCGImageSourceShouldCache: true,
                    kCGImageSourceShouldCacheImmediately: true
                ]
                if let cgImage = CGImageSourceCreateImageAtIndex(source, bestIndex, options as CFDictionary) {
                    let pixelWidth = max(1, cgImage.width)
                    let pixelHeight = max(1, cgImage.height)
                    let image = NSImage(
                        cgImage: cgImage,
                        size: NSSize(width: pixelWidth, height: pixelHeight)
                    )
                    let cost = pixelWidth * pixelHeight * 4
                    return DecodedIconBox(image: image, cost: cost)
                }
            }
        }

        if let fallback = NSImage(contentsOfFile: path) {
            if let cgImage = fallback.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                let pixelWidth = max(1, cgImage.width)
                let pixelHeight = max(1, cgImage.height)
                let image = NSImage(
                    cgImage: cgImage,
                    size: NSSize(width: pixelWidth, height: pixelHeight)
                )
                return DecodedIconBox(image: image, cost: pixelWidth * pixelHeight * 4)
            }
            let width = max(1, Int(fallback.size.width.rounded()))
            let height = max(1, Int(fallback.size.height.rounded()))
            return DecodedIconBox(image: fallback, cost: width * height * 4)
        }

        return nil
    }

    private static func selectBestImageIndex(in source: CGImageSource, count: Int) -> Int {
        guard count > 1 else { return 0 }
        var bestIndex = 0
        var bestArea = 0
        for index in 0..<count {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
                continue
            }
            let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
            let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
            let area = w * h
            if area > bestArea {
                bestArea = area
                bestIndex = index
            }
        }
        return bestIndex
    }
}
