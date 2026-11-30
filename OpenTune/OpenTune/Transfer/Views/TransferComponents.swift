import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

// Small pieces shared by the OpenTune Transfer screens.

extension TransferAvailability {
    var badgeTitle: String {
        switch self {
        case .available: return String(localized: "Ready")
        case .requiresAuthorization: return String(localized: "Needs Access")
        case .restricted: return String(localized: "Limited")
        case .unavailable: return String(localized: "Unavailable")
        }
    }

    var badgeColor: Color {
        switch self {
        case .available: return .green
        case .requiresAuthorization: return .blue
        case .restricted: return .orange
        case .unavailable: return .secondary
        }
    }
}

/** A capsule with the provider's availability. */
struct AvailabilityBadge: View {
    let availability: TransferAvailability

    var body: some View {
        Text(availability.badgeTitle)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, AppSpacing.xs)
            .padding(.vertical, 2)
            .foregroundStyle(availability.badgeColor)
            .background(availability.badgeColor.opacity(0.15), in: Capsule())
            .accessibilityLabel(Text("Status: \(availability.badgeTitle)"))
    }
}

/** One source in the hub / wizard source picker. */
struct TransferProviderRow: View {
    let descriptor: TransferProviderDescriptor

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.sm) {
            Image(systemName: descriptor.systemImage)
                .font(.title3)
                .foregroundStyle(descriptor.availability.isUsable ? AppTheme.accent : AppTheme.subtle)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: AppSpacing.xs) {
                    Text(descriptor.displayName)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    AvailabilityBadge(availability: descriptor.availability)
                }
                Text(descriptor.summary)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                if let account = descriptor.accountName {
                    Label(account, systemImage: "person.crop.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
                if let reason = descriptor.availability.reason {
                    Text(reason)
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, AppSpacing.xxs)
        .accessibilityElement(children: .combine)
    }
}

extension MatchClassification {
    /** A plain-language tier label; never a percentage. */
    var label: String {
        switch self {
        case .exact: return String(localized: "Exact match")
        case .high: return String(localized: "Strong match")
        case .potential: return String(localized: "Possible match")
        case .ambiguous: return String(localized: "Several possible matches")
        case .unavailable: return String(localized: "Not found")
        case .unsupported: return String(localized: "Can't be matched")
        }
    }

    var systemImage: String {
        switch self {
        case .exact: return "checkmark.seal.fill"
        case .high: return "checkmark.circle.fill"
        case .potential: return "questionmark.circle.fill"
        case .ambiguous: return "arrow.triangle.branch"
        case .unavailable: return "xmark.circle"
        case .unsupported: return "nosign"
        }
    }

    var color: Color {
        switch self {
        case .exact, .high: return .green
        case .potential, .ambiguous: return .orange
        case .unavailable, .unsupported: return .secondary
        }
    }
}

struct ClassificationLabel: View {
    let classification: MatchClassification

    var body: some View {
        Label(classification.label, systemImage: classification.systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(classification.color)
    }
}

extension MatchDecision {
    var label: String {
        switch self {
        case .pending: return String(localized: "Waiting")
        case .autoAccepted: return String(localized: "Matched")
        case .accepted: return String(localized: "Accepted")
        case .manual: return String(localized: "Chosen manually")
        case .rejected: return String(localized: "Rejected")
        case .skipped: return String(localized: "Skipped")
        case .failed: return String(localized: "Failed")
        }
    }
}

extension TransferStatus {
    var label: String {
        switch self {
        case .pending: return String(localized: "Pending")
        case .running: return String(localized: "Active")
        case .paused: return String(localized: "Paused")
        case .interrupted: return String(localized: "Interrupted")
        case .awaitingReview: return String(localized: "Awaiting review")
        case .completed: return String(localized: "Completed")
        case .failed: return String(localized: "Failed")
        case .cancelled: return String(localized: "Cancelled")
        }
    }
}

extension TransferConflictPolicy {
    var label: String {
        switch self {
        case .createSeparate: return String(localized: "Create a separate playlist")
        case .merge: return String(localized: "Merge into existing")
        case .replace: return String(localized: "Replace existing")
        case .skip: return String(localized: "Skip")
        case .rename: return String(localized: "Rename")
        }
    }
}

extension SourceTrack {
    var durationText: String? {
        guard let durationMs, durationMs > 0 else { return nil }
        let total = Int((Double(durationMs) / 1000).rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    /** The default catalog query for manual search. */
    var searchQuery: String {
        [title, primaryArtist].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/** The source side of a review card: exactly what the source said. */
struct SourceTrackSummary: View {
    let track: SourceTrack

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(track.title)
                .font(.body.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
            if !track.artists.isEmpty {
                Text(track.artistLine)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            }
            let details = [track.album, track.durationText, track.identifiers.isrc.map { "ISRC \($0)" }].compactMap { $0 }
            if !details.isEmpty {
                Text(details.joined(separator: " • "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.tertiaryText)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/** One catalog candidate with the matcher's reasons (no score shown). */
struct MatchCandidateCard: View {
    let candidate: MatchCandidate
    var isChosen = false
    var actionTitle: String = String(localized: "Use This")
    var action: (() -> Void)?

    var body: some View {
        HStack(alignment: .top, spacing: AppSpacing.sm) {
            Artwork(url: candidate.song.thumbnailUrl)
                .frame(width: 48, height: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(candidate.song.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Text([candidate.song.artist, candidate.song.albumName, candidate.song.durationText].compactMap { $0 }.joined(separator: " • "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                ForEach(candidate.reasons, id: \.self) { reason in
                    Text("• \(reason)")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            Spacer(minLength: 0)
            if isChosen {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityLabel("Chosen")
            } else if let action {
                Button(actionTitle, action: action)
                    .font(.caption.weight(.semibold))
                    .liquidGlassButton()
                    .accessibilityLabel(Text("\(actionTitle): \(candidate.song.title) by \(candidate.song.artist)"))
            }
        }
        .padding(.vertical, AppSpacing.xxs)
        .accessibilityElement(children: .contain)
    }
}

/** Picks the content types the file importer accepts, including by-extension ones. */
enum TransferFileTypes {
    static var importable: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .json, .plainText, .xml, .zip, .text]
        if let m3u = UTType("public.m3u-playlist") { types.append(m3u) }
        for ext in ["m3u", "m3u8", "pls", "xspf", "tsv", "txt", "csv"] {
            if let type = UTType(filenameExtension: ext), !types.contains(type) { types.append(type) }
        }
        return types
    }
}

/** Raw bytes, or a folder of named files, as a document for `fileExporter`. */
struct TransferExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.data] }
    static var writableContentTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .json, .plainText, .xml, .folder, .data]
        if let m3u = UTType("public.m3u-playlist") { types.append(m3u) }
        for ext in ["m3u8", "xspf"] { if let t = UTType(filenameExtension: ext) { types.append(t) } }
        return types
    }

    var data: Data
    /** When set, the document is a folder holding these files (name → contents). */
    var files: [(name: String, data: Data)]?

    init(data: Data) {
        self.data = data
    }

    init(files: [(name: String, data: Data)]) {
        self.data = Data()
        self.files = files
    }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        guard let files else { return FileWrapper(regularFileWithContents: data) }
        var wrappers: [String: FileWrapper] = [:]
        for file in files {
            var name = file.name
            var n = 2
            while wrappers[name] != nil {
                let base = (file.name as NSString).deletingPathExtension
                let ext = (file.name as NSString).pathExtension
                name = "\(base) (\(n)).\(ext)"
                n += 1
            }
            let wrapper = FileWrapper(regularFileWithContents: file.data)
            wrapper.preferredFilename = name
            wrappers[name] = wrapper
        }
        return FileWrapper(directoryWithFileWrappers: wrappers)
    }
}

/** A live session summary line, used in the Transfer Center and the hub. */
struct TransferSessionRow: View {
    let session: TransferSession
    let progress: TransferProgress?

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            HStack {
                Text(session.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(2)
                Spacer()
                Text(session.status.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
            }
            if session.status == .running, let progress, progress.total > 0 {
                ProgressView(value: progress.fraction)
                    .accessibilityLabel("Matching progress")
                    .accessibilityValue(Text("\(progress.processed) of \(progress.total) songs"))
            }
            Text(summary)
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
            if let message = session.errorMessage, !message.isEmpty {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(AppTheme.destructive)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var summary: String {
        let p = progress ?? session.progress
        var parts = [
            session.providerID.displayName,
            String(localized: "\(session.playlists.count) playlists"),
        ]
        if p.total > 0 { parts.append(String(localized: "\(p.processed) of \(p.total) songs")) }
        if session.pendingReviewCount > 0 { parts.append(String(localized: "\(session.pendingReviewCount) to review")) }
        parts.append(session.updatedAt.formatted(date: .abbreviated, time: .shortened))
        return parts.joined(separator: " • ")
    }
}
