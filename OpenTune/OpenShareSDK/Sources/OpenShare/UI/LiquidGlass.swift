#if canImport(SwiftUI)
import SwiftUI

// OpenShare's own design system. The SDK does not depend on any application's styling:
// these tokens and modifiers are everything the official transfer screens use.
//
// Liquid Glass here is the system's: `glassEffect`, `GlassEffectContainer` and the
// `.glass` / `.glassProminent` button styles on iOS 26 and macOS 26. Earlier systems get
// the native materials and bordered button styles instead; nothing imitates glass by hand.
// Reduce Transparency replaces glass and materials with opaque system backgrounds.

/** Spacing, radius and size tokens (4-point grid). */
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
    /** Bottom scroll clearance, matching the host app's mini-player clearance (24 pt). */
    static let bottomScrollClearance: CGFloat = 24
    /** Content never grows wider than this on iPad and Mac. */
    static let readableWidth: CGFloat = 640
}

/** Semantic colors. All adapt to light, dark and increased contrast. */
enum OSColor {
    /**
     * Open Share's identity tint, used when the host supplies no accent of its own
     * (`OpenShareConfiguration.accent`). Views read the effective tint from the
     * `osBrandAccent` environment value, which the transfer shell sets from the
     * configuration; this is only the standalone default.
     */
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

/** A glass surface: Liquid Glass where the system has it, a material before that, opaque when transparency is reduced. */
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

/** Groups neighbouring glass shapes so they blend and morph together (iOS 26 / macOS 26); a plain stack before that. */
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
    /** A plain card background for content surfaces: glass belongs on navigation and interactive controls, not on content. */
    func osCardBackground(cornerRadius: CGFloat = OSMetrics.radiusM) -> some View {
        background(OSColor.cardBackground, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /** A glass capsule for chips and compact controls; interactive glass responds to touch. */
    func osGlassCapsule(interactive: Bool = false, tint: Color? = nil) -> some View {
        modifier(OSGlassSurface(shape: Capsule(), interactive: interactive, tint: tint))
    }

    /** The native glass button style (`.glassProminent` / `.glass`), or the bordered styles on earlier systems. */
    func osGlassButton(prominent: Bool = false) -> some View {
        modifier(OSGlassButtonModifier(prominent: prominent))
    }

    /** Keeps content at a readable width and centred on wide screens. */
    func osReadableWidth() -> some View {
        frame(maxWidth: OSMetrics.readableWidth).frame(maxWidth: .infinity)
    }

    /** Animates [value] changes, or applies them instantly when Reduce Motion is on. */
    func osAnimation<V: Equatable>(_ animation: Animation = .osDefault, value: V) -> some View {
        modifier(OSMotionAwareAnimation(animation: animation, value: value))
    }
}

extension Animation {
    /**
     * The snappy spring on iOS 17+ / macOS 14+, a plain ease on earlier systems.
     * `Animation.snappy` doesn't exist below iOS 17, so the preset is chosen behind
     * an availability check here instead of being spelled out at a call site.
     */
    static var osDefault: Animation {
        if #available(iOS 17.0, macOS 14.0, visionOS 1.0, *) {
            .snappy
        } else {
            .easeInOut
        }
    }

    /** The smooth spring on iOS 17+ / macOS 14+, a plain ease on earlier systems. */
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

/** The accent tint for this transfer interface: the host's accent when the configuration supplies one, Open Share's indigo otherwise. The transfer shell sets it from `OpenShareConfiguration.accent`; every tinted control in the flow reads it, so a host accent recolors the whole sheet and standalone use keeps indigo. */
private struct OSBrandAccentKey: EnvironmentKey {
    static let defaultValue: Color = OSColor.brand
}

extension EnvironmentValues {
    var osBrandAccent: Color {
        get { self[OSBrandAccentKey.self] }
        set { self[OSBrandAccentKey.self] = newValue }
    }
}

/** Section heading used on every OpenShare screen. */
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

/** The Open Share mark: symbol plus wordmark. A plain card capsule, not glass: it is brand chrome, not a control. */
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
