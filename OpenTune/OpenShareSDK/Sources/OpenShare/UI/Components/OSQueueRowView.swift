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
                    // Only the header text is one VoiceOver element: the expanded details below
                    // (including its Retry button) stay separate so they remain reachable.
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.track.title)
                            .font(.body)
                            .lineLimit(2)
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
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel(accessibilityLabel)
                    .accessibilityHint(expansionHint)
                    .accessibilityAddTraits(isExpandable ? .isButton : [])
                    // Expanded details live inside the text column, so they align with the
                    // title by construction instead of a hand-computed leading inset.
                    if isExpanded, isExpandable {
                        expandedDetails
                    }
                }
                Spacer(minLength: OSMetrics.spacingS)
                OSStatusBadge(state: item.state)
            }
        }
        .padding(.vertical, OSMetrics.spacingS)
        .contentShape(Rectangle())
        .onTapGesture {
            guard isExpandable else { return }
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
            return "Added as: \(matched.title)\(artist.isEmpty ? "" : " – \(artist)")"
        case .error:
            return item.failure?.message
        }
    }

    /** The evidence for the match that was accepted, found by the committed destination track. */
    private var acceptedEvidence: OpenShareVerificationEvidence? {
        guard item.state == .done, let destinationID = item.destinationTrack?.id else { return nil }
        return item.candidates.first { $0.track.id == destinationID }?.evidence
    }

    /** A row expands when there is verification detail to show: an error, or a Done row with a classification or evidence. */
    private var isExpandable: Bool {
        switch item.state {
        case .error: return true
        case .done: return acceptedEvidence != nil || item.classification != nil
        case .queued, .inProgress: return false
        }
    }

    private var expansionHint: String {
        switch item.state {
        case .error: return "Double tap for error details"
        case .done where isExpandable: return "Double tap for match details"
        default: return ""
        }
    }

    @ViewBuilder
    private var expandedDetails: some View {
        switch item.state {
        case .done:
            expandedDone
        case .error:
            expandedError
        case .queued, .inProgress:
            EmptyView()
        }
    }

    /** The accepted match's classification and per-signal evidence. The accepted candidate rides in `candidates` (it is the best one), so its evidence is found by the committed destination track. */
    private var expandedDone: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            if let classification = item.classification {
                Label(classification.shortLabel, systemImage: classification.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(classification.color)
            }
            if let evidence = acceptedEvidence {
                OSVerificationEvidenceView(evidence: evidence)
            }
        }
    }

    private var expandedError: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingS) {
            if item.classification == .rejected {
                Label("Rejected — the closest matches failed verification", systemImage: OpenShareMatchClassification.rejected.symbolName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(OSColor.error)
                    .accessibilityLabel("Rejected. The closest matches failed verification.")
            }
            if !item.candidates.isEmpty {
                Text("\(item.candidates.count) possible \(item.candidates.count == 1 ? "match" : "matches") can be reviewed when the transfer finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(item.candidates) { candidate in
                    OSCandidateEvidenceDisclosure(candidate: candidate)
                }
            }
            if !item.rejected.isEmpty {
                Text("Rejected as the wrong recording")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(OSColor.error)
                ForEach(item.rejected) { candidate in
                    OSCandidateEvidenceDisclosure(candidate: candidate)
                }
            }
            if let onRetry, item.failure?.isRetryable == true {
                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                }
                .osGlassButton()
                .controlSize(.small)
            }
        }
    }

    private var accessibilityLabel: String {
        var parts = ["Song \(item.position + 1)", item.track.title]
        if !subtitle.isEmpty { parts.append(subtitle) }
        parts.append(item.state.label)
        if item.state == .done, let classification = item.classification { parts.append(classification.shortLabel) }
        if item.classification == .rejected { parts.append("Rejected") }
        if let detail { parts.append(detail) }
        return parts.joined(separator: ", ")
    }
}
#endif
