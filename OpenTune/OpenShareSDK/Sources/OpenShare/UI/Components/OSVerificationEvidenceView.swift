#if canImport(SwiftUI)
import OpenShareCore
import SwiftUI

extension OpenShareVerificationSignal {
    var symbolName: String {
        switch self {
        case .match: return "checkmark.circle.fill"
        case .mismatch: return "xmark.circle.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    /** What the signal means to a reader: it agrees, it contradicts, or it couldn't be checked. */
    var shortLabel: String {
        switch self {
        case .match: return "Agrees"
        case .mismatch: return "Differs"
        case .unknown: return "Not checked"
        }
    }

    var color: Color {
        switch self {
        case .match: return OSColor.done
        case .mismatch: return OSColor.error
        case .unknown: return .secondary
        }
    }
}

extension OpenShareMatchClassification {
    /** One line a reader can tell apart at a glance. */
    var shortLabel: String {
        switch self {
        case .exact: return "Exact match"
        case .highConfidence: return "High confidence"
        case .ambiguous: return "Needs review"
        case .rejected: return "Rejected"
        case .unmatched: return "Not found"
        case .unavailable: return "Unavailable"
        case .unsupported: return "Can't be matched"
        }
    }

    var symbolName: String {
        switch self {
        case .exact: return "checkmark.seal.fill"
        case .highConfidence: return "checkmark.circle.fill"
        case .ambiguous: return "questionmark.circle.fill"
        case .rejected: return "xmark.circle.fill"
        case .unmatched: return "magnifyingglass"
        case .unavailable: return "slash.circle.fill"
        case .unsupported: return "exclamationmark.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .exact, .highConfidence: return OSColor.done
        case .rejected: return OSColor.error
        default: return .secondary
        }
    }
}

/**
 * The structured verification evidence for one candidate, as the matcher recorded it: one row
 * per signal, never re-derived from free-text reasons. The duration row shows the two clock
 * times and how far apart they are, or says plainly that the duration could not be verified.
 *
 * Internal to the SDK: used by the queue rows, the finished screen and the match review sheet.
 */
struct OSVerificationEvidenceView: View {
    let evidence: OpenShareVerificationEvidence

    var body: some View {
        VStack(alignment: .leading, spacing: OSMetrics.spacingXS) {
            signalRow("Title", evidence.title)
            signalRow("Artist", evidence.artist)
            signalRow("Duration", evidence.duration, detail: durationDetail)
            signalRow("ISRC", evidence.isrc)
            signalRow("Album", evidence.album)
            signalRow("Version", evidence.version)
            signalRow("Explicit", evidence.explicit)
            if evidence.discNumber != .unknown { signalRow("Disc number", evidence.discNumber) }
            if evidence.trackNumber != .unknown { signalRow("Track number", evidence.trackNumber) }
            if evidence.releaseYear != .unknown { signalRow("Release year", evidence.releaseYear) }
        }
    }

    private func signalRow(_ label: String, _ signal: OpenShareVerificationSignal, detail: String? = nil) -> some View {
        HStack(spacing: OSMetrics.spacingS) {
            Image(systemName: signal.symbolName)
                .foregroundStyle(signal.color)
                .accessibilityHidden(true)
            Text(label)
                .font(.caption)
            Spacer(minLength: 0)
            Text(detail ?? signal.shortLabel)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(label): \(detail ?? signal.shortLabel)")
    }

    /** The two durations and their difference when both are known; otherwise which side lacks one. */
    private var durationDetail: String {
        if evidence.durationVerified,
           let source = evidence.sourceDurationMs, let destination = evidence.destinationDurationMs {
            let clocks = "\(Self.clock(source)) vs \(Self.clock(destination))"
            if let difference = evidence.durationDifferenceMs, difference > 0 {
                return "\(clocks) · \(difference / 1000) s apart"
            }
            return clocks
        }
        if evidence.sourceDurationMs == nil, evidence.destinationDurationMs == nil {
            return "No duration on either side"
        }
        if evidence.sourceDurationMs == nil {
            return "Source has no duration"
        }
        return "Catalog has no duration"
    }

    static func clock(_ milliseconds: Int64) -> String {
        let seconds = Int(milliseconds / 1000)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/**
 * One review candidate with its verification evidence behind a disclosure: the catalog track,
 * the human-readable reasons, and the per-signal evidence. Used by the queue's expanded error
 * rows and the finished screen's failed rows, so both show the same details.
 */
struct OSCandidateEvidenceDisclosure: View {
    let candidate: OpenShareMatchCandidate

    var body: some View {
        if let evidence = candidate.evidence {
            DisclosureGroup {
                OSVerificationEvidenceView(evidence: evidence)
                    .padding(.top, OSMetrics.spacingXS)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(candidate.track.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(Self.subtitle(candidate.track))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if !candidate.reasons.isEmpty {
                        Text(candidate.reasons.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .font(.caption)
        } else {
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.track.title)
                    .font(.caption.weight(.semibold))
                Text(Self.subtitle(candidate.track))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                if !candidate.reasons.isEmpty {
                    Text(candidate.reasons.joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private static func subtitle(_ track: OpenShareCatalogTrack) -> String {
        var parts: [String] = []
        if !track.artistText.isEmpty { parts.append(track.artistText) }
        if let album = track.album, !album.isEmpty { parts.append(album) }
        if let duration = track.durationMs { parts.append(OSVerificationEvidenceView.clock(duration)) }
        return parts.joined(separator: " · ")
    }
}
#endif
