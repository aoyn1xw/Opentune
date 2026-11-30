#if canImport(SwiftUI)
import CoreGraphics
import Foundation
import ImageIO
import OpenShareCore
import SwiftUI
import UniformTypeIdentifiers

/** Decoding and preparing images with ImageIO: no UIKit or AppKit, so it runs on every Apple platform. */
enum OSImageProcessing {
    /**
     * A square, centre-cropped JPEG no larger than [maxDimension] on a side, decoded at reduced size
     * straight from the file so a large photo is never fully loaded. Nil when [data] isn't an image.
     */
    static func playlistCover(from data: Data, maxDimension: Int = OpenShareLimits.maxArtworkDimension) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        // The thumbnail limit applies to the longer edge; size it so the shorter edge ends at maxDimension.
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

    /** A SwiftUI image for encoded image data, decoded at no more than [maxPixelSize]. */
    static func image(from data: Data, maxPixelSize: Int = 600) -> Image? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return Image(decorative: cgImage, scale: 1)
    }
}

/**
 * Square artwork: picked image data first, then a remote cover (loaded lazily, cached by the
 * shared URL cache), then an SDK-drawn symbol. Decorative: the adjacent text names the item.
 */
struct OSArtworkView: View {
    var imageData: Data?
    var url: URL?
    var size: CGFloat
    var symbol = "music.note"

    @State private var decoded: Image?
    /** Scales the placeholder symbol with Dynamic Type, so it grows with the user's text size. */
    @ScaledMetric(relativeTo: .body) private var symbolScale: CGFloat = 1

    private var cornerRadius: CGFloat { max(6, size * 0.16) }

    var body: some View {
        ZStack {
            if let decoded {
                decoded.resizable().scaledToFill()
            } else if let url, url.scheme == "https" {
                AsyncImage(url: url, transaction: Transaction(animation: nil)) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        .accessibilityHidden(true)
        .task(id: imageData) {
            guard let imageData else {
                decoded = nil
                return
            }
            let pixels = Int(size * 3)
            decoded = await Task.detached(priority: .userInitiated) {
                OSImageProcessing.image(from: imageData, maxPixelSize: pixels)
            }.value
        }
    }

    /**
     * Neutral, like the host app's artwork placeholder (flat card color, tertiary symbol):
     * a track with no artwork should not look branded just for missing its cover.
     */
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
