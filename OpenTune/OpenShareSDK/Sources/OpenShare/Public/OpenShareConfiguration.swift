import Foundation
import OpenShareCore

#if canImport(SwiftUI)
import SwiftUI
#endif

/** Optional parts of the official transfer experience an application can switch off. */
public struct OpenShareTransferCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /** Let the user pick a playlist cover from Photos or Files. Needs a destination that stores artwork. */
    public static let customArtwork = OpenShareTransferCapabilities(rawValue: 1 << 0)
    /** Offer "Export Open Share File" (Open Share, XML, CSV, JSON, Property List) on the results screen. */
    public static let documentExport = OpenShareTransferCapabilities(rawValue: 1 << 1)
    /** Let the user pick an alternative catalog track for songs that weren't matched automatically. */
    public static let manualReview = OpenShareTransferCapabilities(rawValue: 1 << 2)
    /** Offer "Share Transfer Report" on the results screen. */
    public static let transferReport = OpenShareTransferCapabilities(rawValue: 1 << 3)
    /** Show interrupted transfers on the first screen so they can be resumed. */
    public static let resumeInterrupted = OpenShareTransferCapabilities(rawValue: 1 << 4)

    public static let all: OpenShareTransferCapabilities = [.customArtwork, .documentExport, .manualReview, .transferReport, .resumeInterrupted]
}

/**
 * Everything an application supplies to use OpenShare: its destination adapter, the source
 * providers it is authorized to use, and callbacks for the result.
 *
 * The transfer screens themselves are not configurable: the SDK owns the interface.
 */
public struct OpenShareConfiguration: Sendable {
    /** The application's catalog search, playlist creation and library persistence. Its `identity` names the application in the UI. */
    public var destination: any OpenShareDestination
    /** Authorized source providers, e.g. `SpotifyEmbedProvider()` and `AppleMusicPageProvider()`. */
    public var providers: [any OpenShareProvider]
    public var options: OpenShareTransferOptions
    public var capabilities: OpenShareTransferCapabilities
    #if canImport(SwiftUI)
    /**
     * The host application's accent tint for the transfer interface. Nil keeps Open Share's
     * own indigo, so the SDK works standalone with no host styling. A host that passes its
     * accent makes the sheet match the rest of its app; it cannot break the SDK by doing so —
     * the value is only ever used as a tint.
     */
    public var accent: Color?
    #endif
    /** Where the SDK keeps documents, checkpoints and history. */
    public var storage: OpenShareStorage
    /**
     * Called exactly once per transfer, on the main actor, when it first reaches a terminal state
     * (completed, completed with errors, failed or cancelled). Refresh your library here.
     */
    public var onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)?
    /**
     * Called on the main actor each time a retry or a manual match changes an already-delivered
     * result. `result.revision` increases with every update. Never called for the first completion.
     */
    public var onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)?
    /**
     * Called on the main actor when the user chooses "Open Playlist", with the destination playlist's
     * identifier as returned by `OpenShareDestination.createPlaylist`. The SDK dismisses its interface first.
     * When nil, the action isn't shown.
     */
    public var onOpenPlaylist: (@MainActor @Sendable (_ playlistID: String) -> Void)?

    #if canImport(SwiftUI)
    public init(
        destination: any OpenShareDestination,
        providers: [any OpenShareProvider],
        options: OpenShareTransferOptions = .automatic,
        capabilities: OpenShareTransferCapabilities = .all,
        accent: Color? = nil,
        storage: OpenShareStorage = .applicationSupport,
        onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil,
        onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil,
        onOpenPlaylist: (@MainActor @Sendable (_ playlistID: String) -> Void)? = nil
    ) {
        self.destination = destination
        self.providers = providers
        self.options = options
        self.capabilities = capabilities
        self.accent = accent
        self.storage = storage
        self.onCompletion = onCompletion
        self.onResultUpdated = onResultUpdated
        self.onOpenPlaylist = onOpenPlaylist
    }
    #else
    public init(
        destination: any OpenShareDestination,
        providers: [any OpenShareProvider],
        options: OpenShareTransferOptions = .automatic,
        capabilities: OpenShareTransferCapabilities = .all,
        storage: OpenShareStorage = .applicationSupport,
        onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil,
        onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil,
        onOpenPlaylist: (@MainActor @Sendable (_ playlistID: String) -> Void)? = nil
    ) {
        self.destination = destination
        self.providers = providers
        self.options = options
        self.capabilities = capabilities
        self.storage = storage
        self.onCompletion = onCompletion
        self.onResultUpdated = onResultUpdated
        self.onOpenPlaylist = onOpenPlaylist
    }
    #endif

    /**
     * The client behind the official interface for this configuration's storage: one per storage
     * location, shared by every `OpenShareTransferView`, so a transfer has a single owner.
     * Use it for history (`history()`, `resumableTransfers()`, `deleteTransfer(id:)`) and file work.
     */
    public var client: OpenShareClient {
        OpenShareClientPool.shared.client(for: self)
    }
}

/** One `OpenShareClient` per storage root, with the configuration's providers registered. */
final class OpenShareClientPool: @unchecked Sendable {
    static let shared = OpenShareClientPool()
    private let lock = NSLock()
    private var clients: [URL: OpenShareClient] = [:]

    func client(for configuration: OpenShareConfiguration) -> OpenShareClient {
        lock.lock()
        defer { lock.unlock() }
        let key = configuration.storage.rootDirectory.standardizedFileURL
        if let existing = clients[key] {
            for provider in configuration.providers { existing.register(provider) }
            return existing
        }
        let client = OpenShareClient(providers: configuration.providers, storage: configuration.storage)
        clients[key] = client
        return client
    }
}

/** What an `OpenShareTransferView` starts with. */
public enum OpenShareTransferSource: Hashable, Sendable {
    /** The empty first screen. */
    case none
    /** The first screen with this link already entered (e.g. from a share extension or the clipboard). */
    case link(String)
    /** A playlist file (`.openshare`, CSV, XML, JSON, property list, M3U…) to transfer. */
    case file(URL)
    /** An existing transfer: resumes it when interrupted, shows its results when finished. */
    case transfer(id: String)
}
