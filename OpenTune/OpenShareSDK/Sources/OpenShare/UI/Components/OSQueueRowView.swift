#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

/**
 * One song in the live queue: artwork, title, artist, album, position and its state as
 * symbol + label + color. Observes only its own row object.
 */
struct OSQueueRowView: View {
    @ObservedObject var row: OSQueueRow
    /** Offered on rows in the Error state when the transfer isn't running. */
    var onRetry: (() -> Void)?

    @State private var isExpanded = false

    private var item: OpenShareTransferItem { row.item }

    var body: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            HStack(spacing: OSMetrics.spacingM) {
                Text("\(item.position + 1)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 26, alignment: .trailing)
                    .accessibilityHidden(true)
                OSArtworkView(url: item.destinationTrack?.artworkURL ?? item.track.artwork?.url, size: OSMetrics.rowArtwork)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.track.title)
                        .font(.body)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if let detail {
                        Text(detail)
                            .font(.caption2)
                            .foregroundStyle(item.state == .error ? OSColor.error : .secondary)
                            .lineLimit(isExpanded ? nil : 1)
                    }
                }
                Spacer(minLength: OSMetrics.spacingS)
                OSStatusBadge(state: item.state)
            }
            // Only the header is one VoiceOver element: the expanded error area below
            // (including its Retry button) stays separate so it remains reachable.
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityHint(item.state == .error ? "Double tap for error details" : "")
            .accessibilityAddTraits(item.state == .error ? .isButton : [])
            if isExpanded, item.state == .error {
                expandedError
            }
        }
        .padding(.vertical, OSMetrics.spacingS)
        .contentShape(Rectangle())
        .onTapGesture {
            guard item.state == .error else { return }
            isExpanded.toggle()
        }
    }

    private var subtitle: String {
        let artist = item.track.artistText
        guard let album = item.track.album?.title, !album.isEmpty else { return artist }
        return artist.isEmpty ? album : "\(artist) · \(album)"
    }

    /** The line under the metadata: the current operation, the matched track, or the failure. */
    private var detail: String? {
        switch item.state {
        case .queued:
            return nil
        case .inProgress:
            return item.operation?.label
        case .done:
            guard let matched = item.destinationTrack else { return nil }
            let artist = matched.artistText
            return "Added: \(matched.title)\(artist.isEmpty ? "" : " – \(artist)")"
        case .error:
            return item.failure?.message
        }
    }

    private var expandedError: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            if !item.candidates.isEmpty {
                Text("\(item.candidates.count) possible \(item.candidates.count == 1 ? "match" : "matches") can be reviewed when the transfer finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let onRetry, item.failure?.isRetryable == true {
                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .osGlassButton()
                .controlSize(.small)
            }
        }
        .padding(.leading, 26 + OSMetrics.spacingM + OSMetrics.rowArtwork + OSMetrics.spacingM)
    }

    private var accessibilityLabel: String {
        var parts = ["Song \(item.position + 1)", item.track.title]
        if !subtitle.isEmpty { parts.append(subtitle) }
        parts.append(item.state.label)
        if let detail { parts.append(detail) }
        return parts.joined(separator: ", ")
    }
}
#endif
