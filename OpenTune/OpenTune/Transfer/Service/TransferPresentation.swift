import Foundation
import OpenTuneCore

/** What the app should show for OpenTune Transfer, set by entry points and deep links. */
enum TransferPresentation: Identifiable, Equatable {
    case hub
    case center
    case unmatched
    case wizard(TransferWizardSeed)

    var id: String {
        switch self {
        case .hub: return "hub"
        case .center: return "center"
        case .unmatched: return "unmatched"
        case .wizard(let seed): return "wizard-" + seed.id.uuidString
        }
    }
}

/** How a wizard starts: nothing chosen, a provider picked, a file already parsed, a link, or a merge target. */
struct TransferWizardSeed: Equatable {
    let id = UUID()
    var providerID: TransferProviderID?
    /** A file already copied into OpenTune's Transfers folder (Open in…, Share); the wizard parses it. */
    var incomingFile: IncomingTransferFile?
    /** A playlist link handed in (Share, paste, `https://…`). */
    var link: String?
    /** Pasted text handed in from the share extension. */
    var text: String?
    /** "Import into this playlist…": merge every imported playlist into this one. */
    var mergeIntoPlaylistID: String?

    init(
        providerID: TransferProviderID? = nil, incomingFile: IncomingTransferFile? = nil, link: String? = nil,
        text: String? = nil, mergeIntoPlaylistID: String? = nil
    ) {
        self.providerID = providerID
        self.incomingFile = incomingFile
        self.link = link
        self.text = text
        self.mergeIntoPlaylistID = mergeIntoPlaylistID
    }

    static func == (lhs: TransferWizardSeed, rhs: TransferWizardSeed) -> Bool { lhs.id == rhs.id }
}

/** A picked or shared playlist file, copied into the app's own storage, and what was parsed from it. */
struct ImportedTransferFile: Equatable, Sendable {
    /** The copy inside Application Support/OpenTune/Transfers/Incoming (kept so CSV can be re-mapped). */
    var localURL: URL
    var displayName: String
    var parsed: ParsedImport

    /** A Spotify account-data export is its own provider so the UI can say where it came from. */
    var providerID: TransferProviderID {
        parsed.format == .spotifyExport ? .spotifyExport : .file
    }
}

/** A file handed to OpenTune and copied into its storage, not parsed yet. */
struct IncomingTransferFile: Equatable, Sendable {
    var localURL: URL
    var displayName: String
}
