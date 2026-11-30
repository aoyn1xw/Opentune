import CoreImage
import OpenTuneCore
import SwiftUI
import UIKit

// MARK: - Design Tokens

/// Spacing scale following Apple Human Interface Guidelines (4pt base grid).
enum AppSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 48
}

/// Corner radius scale for cards, controls, and artwork.
enum AppRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let pill: CGFloat = 999
}

// MARK: - Theme & Accent Presets

/// Centralized adaptive visual theme for OpenTune.
enum AppTheme {
    /// Curated accent color presets selectable in Appearance settings.
    enum AccentPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case crimson
        case indigo
        case emerald
        case amber
        case violet
        case cyan

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .crimson: return "Crimson"
            case .indigo: return "Indigo"
            case .emerald: return "Emerald"
            case .amber: return "Amber"
            case .violet: return "Violet"
            case .cyan: return "Cyan"
            }
        }

        var color: Color {
            switch self {
            case .crimson: return Color(red: 1.0, green: 0.353, blue: 0.396)
            case .indigo: return Color(red: 0.388, green: 0.400, blue: 0.945)
            case .emerald: return Color(red: 0.133, green: 0.773, blue: 0.490)
            case .amber: return Color(red: 0.961, green: 0.620, blue: 0.043)
            case .violet: return Color(red: 0.659, green: 0.333, blue: 0.969)
            case .cyan: return Color(red: 0.024, green: 0.714, blue: 0.831)
            }
        }

        /// The preset's sRGB components, so the text variant can be derived without resolving a `Color`.
        private var rgb: (red: CGFloat, green: CGFloat, blue: CGFloat) {
            switch self {
            case .crimson: return (1.0, 0.353, 0.396)
            case .indigo: return (0.388, 0.400, 0.945)
            case .emerald: return (0.133, 0.773, 0.490)
            case .amber: return (0.961, 0.620, 0.043)
            case .violet: return (0.659, 0.333, 0.969)
            case .cyan: return (0.024, 0.714, 0.831)
            }
        }

        /// The same preset darkened for use as body text on light backgrounds.
        ///
        /// WCAG AA needs ≥ 4.5:1 for normal text. The vivid presets fail that on
        /// light backgrounds (Crimson 3.04:1, Emerald 2.24:1, Amber 2.15:1, Cyan
        /// 2.43:1, Violet 3.96:1 vs white; only Indigo is close at 4.47:1). A
        /// 25–30% darkening is not enough for Emerald/Amber (4.36:1 / 4.19:1 at
        /// 0.7); multiplying the sRGB components by 0.6 clears AA for all six
        /// presets on both white (worst 5.42:1, Amber) and
        /// systemGroupedBackground (worst 4.86:1, Amber). Those numbers are
        /// computed from the literal RGB values, not measured from rendered
        /// pixels — re-verify with Xcode's Accessibility Inspector after any
        /// preset change. In dark mode the vivid color already passes (worst
        /// 4.70:1, Indigo vs black), so the text color is the vivid preset
        /// there.
        var textColor: Color {
            Color(uiColor: textUIColor)
        }

        var textUIColor: UIColor {
            UIColor { [rgb] traits in
                guard traits.userInterfaceStyle != .dark else {
                    return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
                }
                let k: CGFloat = 0.6
                return UIColor(red: rgb.red * k, green: rgb.green * k, blue: rgb.blue * k, alpha: 1)
            }
        }

        var uiColor: UIColor {
            UIColor(color)
        }
    }

    static let accentStorageKey = "appearance.accentPreset"

    /// Current user-selected accent preset (defaults to Crimson).
    static var currentPreset: AccentPreset {
        let raw = UserDefaults.standard.string(forKey: accentStorageKey) ?? AccentPreset.crimson.rawValue
        return AccentPreset(rawValue: raw) ?? .crimson
    }

    static var accent: Color {
        currentPreset.color
    }

    /// Accent for body text (titles, links, badges, section accents) on light
    /// backgrounds. Use `accent` for fills, controls, tints, and large glyphs;
    /// use `textAccent` wherever the accent color is rendered as normal-size
    /// text, or it will fail WCAG AA contrast in light mode (see
    /// `AccentPreset.textColor`). In dark mode this is the vivid preset.
    /// View files still using `accent` for body text are a later slice's job;
    /// this file's own components use it where they render accent text.
    static var textAccent: Color {
        currentPreset.textColor
    }

    // MARK: Semantic Colors

    /// All colors are semantic system colors: they track light/dark appearance and
    /// system background changes instead of pinning the app to a hardcoded dark palette.
    static let background = Color(.systemGroupedBackground)
    static let secondaryBackground = Color(.secondarySystemGroupedBackground)
    static let card = Color(.secondarySystemGroupedBackground)
    static let elevatedSurface = Color(.tertiarySystemGroupedBackground)
    static let primaryText = Color(.label)
    static let subtle = Color(.secondaryLabel)
    static let tertiaryText = Color(.tertiaryLabel)
    static let separator = Color(.separator)

    static let destructive = Color.red
    static let success = Color.green

    /// Returns a readable, vibrant tint derived from artwork, falling back to the current accent.
    ///
    /// The raw artwork color is returned as-is when its relative luminance is
    /// moderate, but a pale dominant color (white / pale-yellow cover) is
    /// invisible as a glyph on a light backdrop, and a near-black one is
    /// invisible on a dark backdrop — so those extremes fall back to
    /// `textAccent`, which is guaranteed readable in both appearances. The
    /// clamp resolves per trait collection, so it follows the current
    /// appearance without the call sites needing a color-scheme parameter.
    static func adaptiveTint(from artworkColor: Color?, fallback: Color? = nil) -> Color {
        let base = artworkColor ?? fallback ?? accent
        return Color(uiColor: UIColor { traits in
            let resolved = UIColor(base).resolvedColor(with: traits)
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
            guard resolved.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
                return resolved
            }
            func linearized(_ c: CGFloat) -> CGFloat {
                c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            let luminance = 0.2126 * linearized(red) + 0.7152 * linearized(green) + 0.0722 * linearized(blue)
            let isDark = traits.userInterfaceStyle == .dark
            // Light mode: a tint lighter than ~0.55 luminance reads below 3:1
            // against a light backdrop. Dark mode: below ~0.10 it reads below
            // 3:1 against a dark backdrop.
            let unreadable = isDark ? luminance < 0.10 : luminance > 0.55
            guard unreadable else { return resolved }
            return UIColor(textAccent).resolvedColor(with: traits)
        })
    }
}

// MARK: - Type Scale

/// Semantic type scale for music content. Use these instead of ad-hoc weights and sizes
/// so song rows, shelves, and headers share one hierarchy. Navigation titles stay
/// system-managed and are intentionally not part of this scale.
enum AppType {
    /// Large page titles (e.g. a playlist header rendered in content, not the nav bar).
    static let pageTitle = Font.largeTitle.weight(.bold)
    /// Section headings over shelves and lists.
    static let sectionHeading = Font.headline
    /// A song title in a row or the mini-player.
    static let songTitle = Font.subheadline.weight(.semibold)
    /// An artist line under a song title.
    static let artist = Font.caption
    /// Secondary metadata (counts, durations, dates).
    static let metadata = Font.caption2
}

// MARK: - Haptics

/// Centralized haptic feedback helper respecting the user's haptics preference.
@MainActor
enum Haptics {
    static let enabledKey = "appearance.hapticsEnabled"

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard isEnabled else { return }
        let generator = UIImpactFeedbackGenerator(style: style)
        generator.prepare()
        generator.impactOccurred()
    }

    static func selection() {
        guard isEnabled else { return }
        let generator = UISelectionFeedbackGenerator()
        generator.prepare()
        generator.selectionChanged()
    }

    static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(type)
    }
}

// MARK: - Accessibility Helpers

/// Accessibility environment values and motion-safe animation helpers.
extension View {
    /// Applies an animation only when Reduce Motion is disabled.
    @ViewBuilder
    func adaptiveAnimation<V: Equatable>(_ animation: Animation?, value: V, reduceMotion: Bool) -> some View {
        self.animation(reduceMotion ? nil : animation, value: value)
    }

    /// Reads accessibility preferences and passes them to a builder.
    func withAccessibilityTraits<Content: View>(
        @ViewBuilder content: @escaping (_ reduceMotion: Bool, _ reduceTransparency: Bool, _ highContrast: Bool) -> Content
    ) -> some View {
        AccessibilityContextReader(content: content)
    }
}

private struct AccessibilityContextReader<Content: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @ViewBuilder let content: (_ reduceMotion: Bool, _ reduceTransparency: Bool, _ highContrast: Bool) -> Content

    var body: some View {
        content(reduceMotion, reduceTransparency, colorSchemeContrast == .increased)
    }
}

// MARK: - Native Liquid Glass (iOS 26+)

/// Applies genuine native Liquid Glass, falling back to an opaque surface only when
/// Reduce Transparency is enabled. Glass belongs on navigation and interactive controls,
/// never on content surfaces (cards, rows, result tiles) — those stay clean.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    var tint: Color?
    var interactive: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                // A tinted control keeps its tint over the opaque surface, so
                // a prominent (white-glyph) button stays legible without glass.
                .background(tint ?? .clear, in: shape)
                .background(AppTheme.elevatedSurface, in: shape)
                // Same low-opacity primary stroke as the SDK's glass fallback,
                // so reduced-transparency controls keep an edge in both modes.
                .overlay(shape.stroke(Color.primary.opacity(contrast == .increased ? 0.5 : 0.15), lineWidth: 1))
        } else {
            content
                .glassEffect(resolvedGlass, in: shape)
        }
    }

    private var resolvedGlass: Glass {
        var glass = Glass.regular
        if let tint {
            glass = glass.tint(tint)
        }
        if interactive {
            glass = glass.interactive()
        }
        return glass
    }
}

/// Groups multiple Liquid Glass elements so they share sampling and morphing transitions.
struct LiquidGlassContainer<Content: View>: View {
    var spacing: CGFloat = AppSpacing.sm
    @ViewBuilder var content: () -> Content

    var body: some View {
        GlassEffectContainer(spacing: spacing) {
            content()
        }
    }
}

extension View {
    /// Applies native Liquid Glass (`glassEffect`).
    func liquidGlass<S: Shape>(
        in shape: S = Capsule(),
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassModifier(shape: shape, tint: tint, interactive: interactive))
    }

    /// Applies the native `.glass` / `.glassProminent` button styles.
    /// The tint defaults to the app's accent via the environment (see `OpenTuneApp`).
    @ViewBuilder
    func liquidGlassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if prominent {
            self.buttonStyle(.glassProminent)
                .tint(tint)
        } else {
            self.buttonStyle(.glass)
                .tint(tint)
        }
    }

    /// Adds clean bottom breathing room for scrollable `Form`/`List` content above floating
    /// chrome (the mini-player in the tab bar accessory). Applied once per tab in `RootView`;
    /// views that also call it themselves keep their own (identical) value.
    func bottomScrollClearance(_ amount: CGFloat = AppSpacing.lg) -> some View {
        self.contentMargins(.bottom, amount, for: .scrollContent)
    }
}

// MARK: - Artwork Color Extractor

/// Extracts and caches a vibrant dominant color from artwork once per URL.
/// Uses a bounded `NSCache` and deduplicates in-flight work so playback ticks never re-analyze images.
actor ArtworkColorExtractor {
    static let shared = ArtworkColorExtractor()

    nonisolated(unsafe) private let cache: NSCache<NSString, UIColor> = {
        let c = NSCache<NSString, UIColor>()
        c.countLimit = 150
        return c
    }()

    private var inFlight: [String: Task<Color?, Never>] = [:]

    /// Returns a cached dominant color synchronously if already extracted.
    nonisolated func cachedColor(for key: String) -> Color? {
        cache.object(forKey: key as NSString).map { Color(uiColor: $0) }
    }

    /// Extracts and caches the dominant/vibrant color for an image keyed by its artwork URL.
    func dominantColor(for image: UIImage, cacheKey: String) async -> Color? {
        if let hit = cache.object(forKey: cacheKey as NSString) {
            return Color(uiColor: hit)
        }
        if let existing = inFlight[cacheKey] {
            return await existing.value
        }

        let task = Task<Color?, Never> {
            let extracted = await Task.detached(priority: .utility) {
                Self.computeDominantUIColor(from: image)
            }.value

            if let extracted {
                cache.setObject(extracted, forKey: cacheKey as NSString)
                return Color(uiColor: extracted)
            }
            return nil
        }

        inFlight[cacheKey] = task
        let result = await task.value
        inFlight[cacheKey] = nil
        return result
    }

    private nonisolated static func computeDominantUIColor(from image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else { return nil }

        let sampleSize = 24
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: sampleSize * sampleSize * 4)

        guard let context = CGContext(
            data: &pixels,
            width: sampleSize,
            height: sampleSize,
            bitsPerComponent: 8,
            bytesPerRow: sampleSize * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        var bestScore: CGFloat = -1
        var bestColor: UIColor?
        var rSum: CGFloat = 0
        var gSum: CGFloat = 0
        var bSum: CGFloat = 0
        var count: CGFloat = 0

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = CGFloat(pixels[i + 3]) / 255.0
            guard a > 0.5 else { continue }

            let r = CGFloat(pixels[i]) / 255.0
            let g = CGFloat(pixels[i + 1]) / 255.0
            let b = CGFloat(pixels[i + 2]) / 255.0

            rSum += r
            gSum += g
            bSum += b
            count += 1

            let maxC = max(r, g, b)
            let minC = min(r, g, b)
            let saturation = maxC > 0 ? (maxC - minC) / maxC : 0
            let brightness = maxC

            // Prefer vibrant, non-muddy colors suitable for UI tinting.
            guard brightness > 0.22 && brightness < 0.95 else { continue }
            let score = saturation * 2.0 + (1.0 - abs(brightness - 0.6)) * 0.5
            if score > bestScore {
                bestScore = score
                bestColor = UIColor(red: r, green: g, blue: b, alpha: 1.0)
            }
        }

        if let bestColor, bestScore > 0.35 {
            return bestColor
        }
        guard count > 0 else { return nil }
        return UIColor(red: rSum / count, green: gSum / count, blue: bSum / count, alpha: 1.0)
    }
}

// MARK: - Blurred Artwork

/**
 * Artwork blurred once into a small bitmap, for full-screen backdrops.
 *
 * A live `.blur` on a full-screen view is recomputed whenever anything under
 * it changes — every frame, when that view is also animating. Blurring a
 * 96 px copy once and letting the GPU stretch it costs nothing per frame and
 * looks the same at backdrop sizes.
 */
actor BlurredArtworkCache {
    static let shared = BlurredArtworkCache()

    nonisolated(unsafe) private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 24
        return c
    }()

    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    /** The blurred backdrop for an artwork URL string, or nil when there is no artwork or it can't be loaded. */
    func image(for urlString: String?) async -> UIImage? {
        guard let url = urlString.artworkAt(Art.row) else { return nil }
        let key = url.absoluteString
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<UIImage?, Never> {
            guard let source = await ArtworkImageCache.shared.image(for: url, maxPixelSize: Art.row) else { return nil }
            return await Task.detached(priority: .userInitiated) { Self.blurred(source) }.value
        }
        inFlight[key] = task
        let result = await task.value
        inFlight[key] = nil
        if let result { cache.setObject(result, forKey: key as NSString) }
        return result
    }

    private nonisolated static func blurred(_ image: UIImage) -> UIImage? {
        guard let cgImage = image.cgImage else { return nil }
        let side = 96
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        let rect = CGRect(x: 0, y: 0, width: side, height: side)
        context.draw(cgImage, in: rect)
        guard let small = context.makeImage() else { return nil }
        // Clamp before blurring so the edges don't fade to transparent.
        let blurred = CIImage(cgImage: small)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 12)
            .cropped(to: rect)
        guard let output = CIContext().createCGImage(blurred, from: rect) else { return nil }
        return UIImage(cgImage: output)
    }
}

// MARK: - Artwork Backdrop

/**
 * A full-screen backdrop tinted by an artwork's dominant colour: strongest at
 * the top, settling into the app background further down, so the whole page
 * takes its colour from the cover while rows stay readable in light and dark
 * mode. Honours Settings › Appearance › artwork colours and Reduce
 * Transparency (both fall back to the plain background).
 */
struct ArtworkBackdrop: View {
    /** The artwork's dominant colour, or nil until it is known. */
    let tint: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            AppTheme.background
            if let tint, !reduceTransparency {
                // Lighter in light mode: a dark cover at full strength would
                // grey out the secondary text sitting on it.
                let strength = colorScheme == .dark ? 1.0 : 0.68
                LinearGradient(
                    stops: [
                        .init(color: tint.opacity(0.50 * strength), location: 0),
                        .init(color: tint.opacity(0.30 * strength), location: 0.35),
                        .init(color: tint.opacity(0.14 * strength), location: 0.7),
                        .init(color: tint.opacity(0.08 * strength), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: tint)
    }
}

private struct ArtworkBackdropModifier: ViewModifier {
    let artworkURL: String?
    @AppStorage("appearance.artworkColors") private var artworkColors = true
    @State private var tint: Color?

    func body(content: Content) -> some View {
        content
            .background { ArtworkBackdrop(tint: artworkColors ? tint : nil) }
            .task(id: artworkURL) { tint = await ArtworkColorExtractor.shared.dominantColor(forArtwork: artworkURL) }
    }
}

extension View {
    /** Paints the page with a backdrop tinted by the artwork at [artworkURL]; see `ArtworkBackdrop`. */
    func artworkBackdrop(_ artworkURL: String?) -> some View {
        modifier(ArtworkBackdropModifier(artworkURL: artworkURL))
    }
}

extension ArtworkColorExtractor {
    /** The dominant colour of the artwork at a URL string (cached), fetching a row-size copy of the image when needed. */
    func dominantColor(forArtwork urlString: String?) async -> Color? {
        guard let url = urlString.artworkAt(Art.row) else { return nil }
        if let cached = cachedColor(for: url.absoluteString) { return cached }
        guard let image = await ArtworkImageCache.shared.image(for: url, maxPixelSize: Art.row) else { return nil }
        return await dominantColor(for: image, cacheKey: url.absoluteString)
    }
}

// MARK: - Reusable State Placeholders

/// Accessible, Dynamic-Type-ready state placeholder for empty, loading, offline, and error states.
struct StatePlaceholder: View {
    let systemImage: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: AppSpacing.sm) {
            Image(systemName: systemImage)
                .font(.largeTitle)
                .foregroundStyle(AppTheme.subtle)
                .accessibilityHidden(true)

            Text(title)
                .font(.headline)
                .foregroundStyle(AppTheme.primaryText)
                .multilineTextAlignment(.center)

            if let message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.center)
            }

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .liquidGlassButton(prominent: true)
                    .padding(.top, AppSpacing.xxs)
            }
        }
        .padding(AppSpacing.xl)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// Standardized loading indicator with optional caption.
struct LoadingState: View {
    var message: String?

    var body: some View {
        VStack(spacing: AppSpacing.sm) {
            ProgressView()
                .controlSize(.large)
                .tint(AppTheme.accent)
            if let message, !message.isEmpty {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(AppSpacing.xl)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(message ?? "Loading")
    }
}

/// Standardized empty state view.
struct EmptyState: View {
    var systemImage: String = "music.note.list"
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        StatePlaceholder(
            systemImage: systemImage,
            title: title,
            message: message,
            actionTitle: actionTitle,
            action: action
        )
    }
}

/// Standardized offline state view.
struct OfflineState: View {
    var title: String = "You're offline"
    var message: String = "Check your internet connection and try again."
    var retry: (() -> Void)?

    var body: some View {
        StatePlaceholder(
            systemImage: "wifi.slash",
            title: title,
            message: message,
            actionTitle: retry != nil ? "Try again" : nil,
            action: retry
        )
    }
}

/// Standardized error state view (preserves `ErrorState(message:retry:)` call sites).
struct ErrorState: View {
    var title: String = "Couldn't load"
    let message: String
    var retry: (() -> Void)?

    init(title: String = "Couldn't load", message: String, retry: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.retry = retry
    }

    init(message: String, retry: (() -> Void)? = nil) {
        self.title = "Couldn't load"
        self.message = message
        self.retry = retry
    }

    var body: some View {
        StatePlaceholder(
            systemImage: "wifi.exclamationmark",
            title: title,
            message: message,
            actionTitle: retry != nil ? "Try again" : nil,
            action: retry
        )
    }
}
