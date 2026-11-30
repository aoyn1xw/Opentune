#if canImport(SwiftUI)
import CoreGraphics
import Foundation
import ImageIO
import OpenShareCore
import SwiftUI
import UniformTypeIdentifiers

private actor OSArtworkLoader {
    static let shared = OSArtworkLoader()

    nonisolated(unsafe) private let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.countLimit = 200
        c.totalCostLimit = 24 * 1024 * 1024
        return c
    }()

    private var inFlight: [String: Task<CGImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 12
        config.urlCache = URLCache(memoryCapacity: 8 * 1024 * 1024, diskCapacity: 24 * 1024 * 1024)
        return URLSession(configuration: config)
    }()

    nonisolated func cached(key: String) -> CGImage? {
        cache.object(forKey: key as NSString)
    }

    func load(url: URL, maxPixelSize: Int) async -> CGImage? {
        let bucket = maxPixelSize <= 180 ? 180 : (maxPixelSize <= 480 ? 480 : 960)
        let key = "url|\(url.absoluteString)|\(bucket)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<CGImage?, Never> {
            do {
                let (data, response) = try await session.data(from: url)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    return nil
                }
                return await Task.detached(priority: .utility) {
                    OSImageProcessing.cgImage(from: data, maxPixelSize: bucket)
                }.value
            } catch {
                return nil
            }
        }
        inFlight[key] = task
        let cg = await task.value
        inFlight.removeValue(forKey: key)
        if let cg {
            cache.setObject(cg, forKey: key as NSString, cost: max(1, cg.width * cg.height * 4))
        }
        return cg
    }

    func decode(data: Data, maxPixelSize: Int) async -> CGImage? {
        let bucket = maxPixelSize <= 180 ? 180 : (maxPixelSize <= 480 ? 480 : 960)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data.prefix(256) {
            hash ^= UInt64(byte)
            hash &*= 0x1000_0000_01b3
        }
        let key = "data|\(data.count)|\(String(format: "%016llx", hash))|\(bucket)"
        if let hit = cache.object(forKey: key as NSString) { return hit }
        let cg = await Task.detached(priority: .userInitiated) {
            OSImageProcessing.cgImage(from: data, maxPixelSize: bucket)
        }.value
        if let cg {
            cache.setObject(cg, forKey: key as NSString, cost: max(1, cg.width * cg.height * 4))
        }
        return cg
    }
}

enum OSImageProcessing {
    static func playlistCover(from data: Data, maxDimension: Int = OpenShareLimits.maxArtworkDimension) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let longEdge = Double(maxDimension) * max(width, height) / min(width, height)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(min(longEdge, Double(maxDimension) * 4).rounded(.up)),
        ]
        guard let scaled = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let side = min(scaled.width, scaled.height, maxDimension)
        let crop = CGRect(x: (scaled.width - side) / 2, y: (scaled.height - side) / 2, width: side, height: side)
        guard let square = scaled.cropping(to: crop) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, square, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    static func cgImage(from data: Data, maxPixelSize: Int = 600) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(32, maxPixelSize),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    static func image(from data: Data, maxPixelSize: Int = 600) -> Image? {
        guard let cg = cgImage(from: data, maxPixelSize: maxPixelSize) else { return nil }
        return Image(decorative: cg, scale: 1)
    }
}

struct OSArtworkView: View {
    var imageData: Data?
    var url: URL?
    var size: CGFloat
    var symbol = "music.note"

    @State private var loadedCGImage: CGImage?
    @ScaledMetric(relativeTo: .body) private var symbolScale: CGFloat = 1

    private var cornerRadius: CGFloat { max(6, size * 0.16) }
    private var targetPixels: Int { max(64, Int(size * 3)) }

    private var synchronousHit: CGImage? {
        if imageData == nil, let url, url.scheme == "https" {
            let bucket = targetPixels <= 180 ? 180 : (targetPixels <= 480 ? 480 : 960)
            return OSArtworkLoader.shared.cached(key: "url|\(url.absoluteString)|\(bucket)")
        }
        return nil
    }

    var body: some View {
        let displayCG = loadedCGImage ?? synchronousHit
        ZStack {
            if let displayCG {
                Image(decorative: displayCG, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: TaskTrigger(dataCount: imageData?.count, url: url)) {
            if let imageData {
                loadedCGImage = await OSArtworkLoader.shared.decode(data: imageData, maxPixelSize: targetPixels)
            } else if let url, url.scheme == "https" {
                if let hit = synchronousHit {
                    loadedCGImage = hit
                } else {
                    loadedCGImage = await OSArtworkLoader.shared.load(url: url, maxPixelSize: targetPixels)
                }
            } else {
                loadedCGImage = nil
            }
        }
    }

    private struct TaskTrigger: Equatable {
        var dataCount: Int?
        var url: URL?
    }

    private var placeholder: some View {
        ZStack {
            OSColor.cardBackground
            Image(systemName: symbol)
                .font(.system(size: size * 0.38 * symbolScale, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
    }
}
#endif
