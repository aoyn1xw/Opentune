import CoreImage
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

    // MARK: Adaptive Light / Dark Colors

    static let background = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.043, green: 0.043, blue: 0.055, alpha: 1.0)
            : UIColor.systemGroupedBackground
    })

    static let secondaryBackground = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.075, green: 0.075, blue: 0.094, alpha: 1.0)
            : UIColor.secondarySystemGroupedBackground
    })

    static let card = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.11, alpha: 1.0)
            : UIColor.secondarySystemGroupedBackground
    })

    static let elevatedSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.16, alpha: 1.0)
            : UIColor.tertiarySystemGroupedBackground
    })

    static let primaryText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .white : .label
    })

    static let subtle = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.6)
            : UIColor.secondaryLabel
    })

    static let tertiaryText = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.38)
            : UIColor.tertiaryLabel
    })

    static let separator = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.12)
            : UIColor.separator
    })

    static let destructive = Color.red
    static let success = Color.green

    /// Returns a readable, vibrant tint derived from artwork, falling back to the current accent.
    static func adaptiveTint(from artworkColor: Color?, fallback: Color? = nil) -> Color {
        artworkColor ?? fallback ?? accent
    }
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

// MARK: - Native Liquid Glass (iOS 26+) with Material Fallback (iOS 16–25)

/// Applies native Liquid Glass on iOS 26+ and clean system materials on iOS 16–25,
/// automatically falling back to an opaque surface when Reduce Transparency is enabled.
struct LiquidGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    var tint: Color?
    var interactive: Bool
    var prominentFallback: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(AppTheme.elevatedSurface, in: shape)
        } else if #available(iOS 26.0, *) {
            content
                .glassEffect(resolvedGlass, in: shape)
        } else {
            content
                .background(prominentFallback ? AnyShapeStyle(.regularMaterial) : AnyShapeStyle(.ultraThinMaterial), in: shape)
        }
    }

    @available(iOS 26.0, *)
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

/// Groups multiple Liquid Glass elements on iOS 26+ so they share sampling and morphing transitions.
struct LiquidGlassContainer<Content: View>: View {
    var spacing: CGFloat = AppSpacing.sm
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
    }
}

extension View {
    /// Applies native Liquid Glass (`glassEffect`) on iOS 26+ or `.ultraThinMaterial` / `.regularMaterial` on iOS 16–25.
    func liquidGlass<S: Shape>(
        in shape: S = Capsule(),
        tint: Color? = nil,
        interactive: Bool = false,
        prominentFallback: Bool = false
    ) -> some View {
        modifier(LiquidGlassModifier(shape: shape, tint: tint, interactive: interactive, prominentFallback: prominentFallback))
    }

    /// Applies native `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)` on iOS 26+,
    /// with `.bordered` / `.borderedProminent` fallbacks on iOS 16–25.
    @ViewBuilder
    func liquidGlassButton(prominent: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26.0, *) {
            if prominent {
                self.buttonStyle(.glassProminent)
                    .tint(tint)
            } else {
                self.buttonStyle(.glass)
                    .tint(tint)
            }
        } else {
            if prominent {
                self.buttonStyle(.borderedProminent)
                    .tint(tint ?? AppTheme.accent)
            } else {
                self.buttonStyle(.bordered)
                    .tint(tint ?? AppTheme.accent)
            }
        }
    }

    /// Adds clean bottom breathing room for scrollable `Form`/`List` content above floating chrome.
    @ViewBuilder
    func bottomScrollClearance(_ amount: CGFloat = AppSpacing.lg) -> some View {
        if #available(iOS 17.0, *) {
            self.contentMargins(.bottom, amount, for: .scrollContent)
        } else {
            self.safeAreaInset(edge: .bottom, spacing: 0) {
                Color.clear
                    .frame(height: amount)
                    .allowsHitTesting(false)
            }
        }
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
