#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

extension OpenShareTrackTransferState {
    /** The semantic color of the state. Always shown together with `symbolName` and `label`. */
    var color: Color {
        switch self {
        case .queued: return OSColor.queued
        case .inProgress: return OSColor.inProgress
        case .done: return OSColor.done
        case .error: return OSColor.error
        }
    }
}

/** A track state as symbol + label + color; the symbol animates while in progress unless Reduce Motion is on. */
struct OSStatusBadge: View {
    let state: OpenShareTrackTransferState
    var showsLabel = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: OSMetrics.spacingXS) {
            symbol
            if showsLabel {
                Text(state.label)
                    .font(.caption.weight(.semibold))
            }
        }
        .foregroundStyle(state.color)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.label)
    }

    @ViewBuilder
    private var symbol: some View {
        let image = Image(systemName: state.symbolName).font(.body.weight(.semibold)).imageScale(.medium)
        if state == .inProgress, !reduceMotion {
            if #available(iOS 18.0, macOS 15.0, visionOS 2.0, *) {
                image.symbolEffect(.rotate, options: .repeat(.continuous))
            } else if #available(iOS 17.0, macOS 14.0, *) {
                image.symbolEffect(.pulse, options: .repeating)
            } else {
                image
            }
        } else {
            image
        }
    }
}

/** The source provider as a small labelled chip. A plain card capsule, not glass: it is a label, not a control. */
struct OSProviderChip: View {
    let provider: OpenShareProviderID
    /** The provider's own display name; custom providers aren't known by their identifier. */
    let name: String

    var body: some View {
        Label(name, systemImage: Self.symbol(for: provider))
            .font(.caption.weight(.semibold))
            .padding(.horizontal, OSMetrics.spacingS)
            .padding(.vertical, 4)
            .background(OSColor.cardBackground, in: Capsule())
            .accessibilityLabel("Source: \(name)")
    }

    static func symbol(for provider: OpenShareProviderID) -> String {
        switch provider {
        case .appleMusic: return "music.note"
        case .spotify: return "dot.radiowaves.left.and.right"
        case .file: return "doc"
        default: return "music.note.list"
        }
    }
}

extension OpenShareTransferOutcome {
    var title: String { OSTransferReport.outcomeTitle(self) }

    var symbolName: String {
        switch self {
        case .completed: return "checkmark.circle.fill"
        case .completedWithErrors: return "exclamationmark.triangle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "slash.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .completed: return OSColor.done
        case .completedWithErrors: return .orange
        case .failed: return OSColor.error
        case .cancelled: return .secondary
        }
    }
}
#endif
