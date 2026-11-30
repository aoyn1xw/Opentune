#if canImport(SwiftUI)
import SwiftUI

enum OSMetrics {
    static let spacingXS: CGFloat = 4
    static let spacingS: CGFloat = 8
    static let spacingM: CGFloat = 12
    static let spacingL: CGFloat = 16
    static let spacingXL: CGFloat = 24
    static let spacingXXL: CGFloat = 32

    static let radiusS: CGFloat = 8
    static let radiusM: CGFloat = 14
    static let radiusL: CGFloat = 22

    static let rowArtwork: CGFloat = 44
    static let headerArtwork: CGFloat = 72
    static let coverArtwork: CGFloat = 148
    static let bottomScrollClearance: CGFloat = 24
    static let readableWidth: CGFloat = 640
}

enum OSColor {
    static let brand = Color.indigo
    static let queued = Color.secondary
    static let inProgress = Color.blue
    static let done = Color.green
    static let error = Color.red

    static var groupedBackground: Color {
        #if os(iOS) || os(visionOS)
        Color(uiColor: .systemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color.clear
        #endif
    }

    static var cardBackground: Color {
        #if os(iOS) || os(visionOS)
        Color(uiColor: .secondarySystemGroupedBackground)
        #elseif os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color.gray.opacity(0.2)
        #endif
    }
}

struct OSGlassSurface<S: Shape>: ViewModifier {
    let shape: S
    var interactive = false
    var tint: Color?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(OSColor.cardBackground, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(contrast == .increased ? 0.5 : 0.15), lineWidth: 1))
        } else if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            content.glassEffect(glass, in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.stroke(Color.primary.opacity(contrast == .increased ? 0.4 : 0.08), lineWidth: 1))
        }
    }

    @available(iOS 26.0, macOS 26.0, visionOS 26.0, *)
    private var glass: Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return interactive ? glass.interactive() : glass
    }
}

struct OSGlassContainer<Content: View>: View {
    var spacing: CGFloat = OSMetrics.spacingM
    @ViewBuilder var content: Content

    var body: some View {
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

private struct OSGlassButtonModifier: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        if #available(iOS 26.0, macOS 26.0, visionOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else if prominent {
            content.buttonStyle(.borderedProminent)
        } else {
            content.buttonStyle(.bordered)
        }
    }
}

extension View {
    func osCardBackground(cornerRadius: CGFloat = OSMetrics.radiusM) -> some View {
        background(OSColor.cardBackground, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    func osGlassCapsule(interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(OSGlassSurface(shape: Capsule(), interactive: interactive, tint: tint))
    }

    func osGlassButton(prominent: Bool = false) -> some View {
        modifier(OSGlassButtonModifier(prominent: prominent))
    }

    func osReadableWidth() -> some View {
        frame(maxWidth: OSMetrics.readableWidth).frame(maxWidth: .infinity)
    }

    func osAnimation<V: Equatable>(_ animation: Animation = .osDefault, value: V) -> some View {
        modifier(OSMotionAwareAnimation(animation: animation, value: value))
    }
}

extension Animation {
    static var osDefault: Animation {
        if #available(iOS 17.0, macOS 14.0, visionOS 1.0, *) {
            .snappy
        } else {
            .easeInOut
        }
    }

    static var osSmooth: Animation {
        if #available(iOS 17.0, macOS 14.0, visionOS 1.0, *) {
            .smooth
        } else {
            .easeInOut
        }
    }
}

private struct OSMotionAwareAnimation<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : animation, value: value)
    }
}

private struct OSBrandAccentKey: EnvironmentKey {
    static let defaultValue: Color = OSColor.brand
}

extension EnvironmentValues {
    var osBrandAccent: Color {
        get { self[OSBrandAccentKey.self] }
        set { self[OSBrandAccentKey.self] = newValue }
    }
}

struct OSSectionHeader: View {
    let title: String
    var count: Int?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let count {
                Text("\(count)")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(count) songs")
            }
            Spacer(minLength: 0)
        }
    }
}

struct OSIdentityMark: View {
    @Environment(\.osBrandAccent) private var brandAccent

    var body: some View {
        Label {
            Text("Open Share").font(.subheadline.weight(.semibold))
        } icon: {
            Image(systemName: "arrow.left.arrow.right")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(brandAccent)
        }
        .padding(.horizontal, OSMetrics.spacingM)
        .padding(.vertical, 6)
        .background(OSColor.cardBackground, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Open Share")
    }
}
#endif
