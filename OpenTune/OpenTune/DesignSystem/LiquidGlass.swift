import CoreImage
import OpenTuneCore
import SwiftUI
import UIKit

enum AppSpacing {
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let sm: CGFloat = 12
    static let md: CGFloat = 16
    static let lg: CGFloat = 24
    static let xl: CGFloat = 32
    static let xxl: CGFloat = 48
}

enum AppRadius {
    static let xs: CGFloat = 4
    static let sm: CGFloat = 8
    static let md: CGFloat = 12
    static let lg: CGFloat = 16
    static let xl: CGFloat = 24
    static let pill: CGFloat = 999
}

@Observable
final class AccentStore: @unchecked Sendable {
    static let shared = AccentStore()

    private(set) var preset: AppTheme.AccentPreset

    private init() {
        let raw = UserDefaults.standard.string(forKey: AppTheme.accentStorageKey)
        preset = raw.flatMap(AppTheme.AccentPreset.init(rawValue:)) ?? .crimson
    }

    @MainActor
    func select(_ preset: AppTheme.AccentPreset) {
        guard self.preset != preset else { return }
        self.preset = preset
        UserDefaults.standard.set(preset.rawValue, forKey: AppTheme.accentStorageKey)
        NotificationCenter.default.post(name: .openTuneAccentChanged, object: nil)
    }
}

extension Notification.Name {
    static let openTuneAccentChanged = Notification.Name("openTuneAccentChanged")
}

enum AppTheme {
    enum AccentPreset: String, CaseIterable, Identifiable, Codable, Sendable {
        case crimson
        case rose
        case coral
        case orange
        case amber
        case gold
        case lime
        case emerald
        case mint
        case teal
        case cyan
        case sky
        case blue
        case indigo
        case violet
        case purple
        case magenta
        case graphite

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .crimson: return String(localized: "Crimson")
            case .rose: return String(localized: "Rose")
            case .coral: return String(localized: "Coral")
            case .orange: return String(localized: "Orange")
            case .amber: return String(localized: "Amber")
            case .gold: return String(localized: "Gold")
            case .lime: return String(localized: "Lime")
            case .emerald: return String(localized: "Emerald")
            case .mint: return String(localized: "Mint")
            case .teal: return String(localized: "Teal")
            case .cyan: return String(localized: "Cyan")
            case .sky: return String(localized: "Sky")
            case .blue: return String(localized: "Blue")
            case .indigo: return String(localized: "Indigo")
            case .violet: return String(localized: "Violet")
            case .purple: return String(localized: "Purple")
            case .magenta: return String(localized: "Magenta")
            case .graphite: return String(localized: "Graphite")
            }
        }

        private var rgb: (red: CGFloat, green: CGFloat, blue: CGFloat) {
            switch self {
            case .crimson: return (1.0, 0.353, 0.396)
            case .rose: return (0.957, 0.247, 0.369)
            case .coral: return (1.0, 0.478, 0.380)
            case .orange: return (0.976, 0.451, 0.086)
            case .amber: return (0.961, 0.620, 0.043)
            case .gold: return (0.918, 0.702, 0.031)
            case .lime: return (0.518, 0.800, 0.086)
            case .emerald: return (0.133, 0.773, 0.490)
            case .mint: return (0.204, 0.827, 0.651)
            case .teal: return (0.078, 0.722, 0.651)
            case .cyan: return (0.024, 0.714, 0.831)
            case .sky: return (0.220, 0.741, 0.973)
            case .blue: return (0.231, 0.510, 0.965)
            case .indigo: return (0.388, 0.400, 0.945)
            case .violet: return (0.659, 0.333, 0.969)
            case .purple: return (0.576, 0.200, 0.918)
            case .magenta: return (0.851, 0.275, 0.937)
            case .graphite: return (0.557, 0.584, 0.627)
            }
        }

        var color: Color {
            Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
        }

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

    static var currentPreset: AccentPreset {
        AccentStore.shared.preset
    }

    static var accent: Color {
        currentPreset.color
    }

    static var textAccent: Color {
        currentPreset.textColor
    }

    static let intelligenceColors: [Color] = [
        Color(red: 0.98, green: 0.58, blue: 0.24),
        Color(red: 0.94, green: 0.33, blue: 0.53),
        Color(red: 0.58, green: 0.42, blue: 0.96),
        Color(red: 0.26, green: 0.62, blue: 0.98),
    ]

    static var intelligenceGradient: LinearGradient {
        LinearGradient(colors: intelligenceColors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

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
            let unreadable = isDark ? luminance < 0.10 : luminance > 0.55
            guard unreadable else { return resolved }
            return UIColor(textAccent).resolvedColor(with: traits)
        })
    }
}

enum AppType {
    static let pageTitle = Font.largeTitle.weight(.bold)
    static let sectionHeading = Font.headline
    static let songTitle = Font.subheadline.weight(.semibold)
    static let artist = Font.caption
    static let metadata = Font.caption2
}

@MainActor
enum Haptics {
    static let enabledKey = "appearance.hapticsEnabled"
    private static let lightImpact = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyImpact = UIImpactFeedbackGenerator(style: .heavy)
    private static let selectionGen = UISelectionFeedbackGenerator()
    private static let notificationGen = UINotificationFeedbackGenerator()

    static var isEnabled: Bool {
        if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: enabledKey)
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard isEnabled else { return }
        switch style {
        case .light, .soft, .rigid:
            lightImpact.impactOccurred()
        case .medium:
            mediumImpact.impactOccurred()
        case .heavy:
            heavyImpact.impactOccurred()
        @unknown default:
            lightImpact.impactOccurred()
        }
    }

    static func selection() {
        guard isEnabled else { return }
        selectionGen.selectionChanged()
    }

    static func notification(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        guard isEnabled else { return }
        notificationGen.notificationOccurred(type)
    }
}

extension View {
    @ViewBuilder
    func adaptiveAnimation<V: Equatable>(_ animation: Animation?, value: V, reduceMotion: Bool) -> some View {
        self.animation(reduceMotion ? nil : animation, value: value)
    }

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

struct LiquidGlassModifier<S: Shape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    let shape: S
    var tint: Color?
    var interactive: Bool

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(tint ?? .clear, in: shape)
                .background(AppTheme.elevatedSurface, in: shape)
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
    func liquidGlass<S: Shape>(
        in shape: S = Capsule(),
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(LiquidGlassModifier(shape: shape, tint: tint, interactive: interactive))
    }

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

    func bottomScrollClearance(_ amount: CGFloat = AppSpacing.lg) -> some View {
        self.contentMargins(.bottom, amount, for: .scrollContent)
    }
}

actor ArtworkColorExtractor {
    static let shared = ArtworkColorExtractor()

    nonisolated(unsafe) private let cache: NSCache<NSString, UIColor> = {
        let c = NSCache<NSString, UIColor>()
        c.countLimit = 150
        return c
    }()

    private var inFlight: [String: Task<Color?, Never>] = [:]

    nonisolated func cachedColor(for key: String) -> Color? {
        if let hit = cache.object(forKey: key as NSString) {
            return Color(uiColor: hit)
        }
        if let persisted = ArtworkCache.shared.cachedPaletteUIColor(for: key) {
            cache.setObject(persisted, forKey: key as NSString)
            return Color(uiColor: persisted)
        }
        return nil
    }

    nonisolated func purgeMemory() {
        cache.removeAllObjects()
    }

    func dominantColor(for image: UIImage, cacheKey: String) async -> Color? {
        if let hit = cachedColor(for: cacheKey) {
            return hit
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
                await ArtworkCache.shared.storePaletteUIColor(extracted, for: cacheKey)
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

actor BlurredArtworkCache {
    static let shared = BlurredArtworkCache()

    nonisolated(unsafe) private let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 24
        return c
    }()

    private var inFlight: [String: Task<UIImage?, Never>] = [:]

    nonisolated func purgeMemory() {
        cache.removeAllObjects()
    }

    func image(for urlString: String?) async -> UIImage? {
        guard let url = urlString.artworkAt(Art.row) else { return nil }
        let key = url.absoluteString
        if let hit = cache.object(forKey: key as NSString) { return hit }
        if let existing = inFlight[key] { return await existing.value }

        let task = Task<UIImage?, Never> {
            guard let source = await ArtworkCache.shared.image(for: url, maxPixelSize: Art.row) else { return nil }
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
        let blurred = CIImage(cgImage: small)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: 12)
            .cropped(to: rect)
        guard let output = ArtworkCache.sharedCIContext.createCGImage(blurred, from: rect) else { return nil }
        return UIImage(cgImage: output)
    }
}

struct ArtworkBackdrop: View {
    let tint: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            AppTheme.background
            if let tint, !reduceTransparency {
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
    func artworkBackdrop(_ artworkURL: String?) -> some View {
        modifier(ArtworkBackdropModifier(artworkURL: artworkURL))
    }
}

extension ArtworkColorExtractor {
    func dominantColor(forArtwork urlString: String?) async -> Color? {
        guard let url = urlString.artworkAt(Art.row) else { return nil }
        if let cached = cachedColor(for: url.absoluteString) { return cached }
        guard let image = await ArtworkCache.shared.image(for: url, maxPixelSize: Art.row, priority: .visibleContent) else { return nil }
        return await dominantColor(for: image, cacheKey: url.absoluteString)
    }
}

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

struct IntelligenceSymbol: View {
    var size: CGFloat = 20

    var body: some View {
        Image(systemName: "apple.intelligence")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(AppTheme.intelligenceGradient)
            .accessibilityHidden(true)
    }
}

struct IntelligenceCardModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    var cornerRadius: CGFloat = AppRadius.xl

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .liquidGlass(in: shape)
            .overlay {
                shape
                    .strokeBorder(AppTheme.intelligenceGradient, lineWidth: 1)
                    .opacity(contrast == .increased ? 0.7 : 0.32)
                    .allowsHitTesting(false)
            }
    }
}

extension View {
    func intelligenceCard(cornerRadius: CGFloat = AppRadius.xl) -> some View {
        modifier(IntelligenceCardModifier(cornerRadius: cornerRadius))
    }
}
