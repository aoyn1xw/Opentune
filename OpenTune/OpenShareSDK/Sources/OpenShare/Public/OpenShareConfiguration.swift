import Foundation
import OpenShareCore

#if canImport(SwiftUI)
import SwiftUI
#endif

public struct OpenShareTransferCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let customArtwork = OpenShareTransferCapabilities(rawValue: 1 << 0)
    public static let documentExport = OpenShareTransferCapabilities(rawValue: 1 << 1)
    public static let manualReview = OpenShareTransferCapabilities(rawValue: 1 << 2)
    public static let transferReport = OpenShareTransferCapabilities(rawValue: 1 << 3)
    public static let resumeInterrupted = OpenShareTransferCapabilities(rawValue: 1 << 4)

    public static let all: OpenShareTransferCapabilities = [.customArtwork, .documentExport, .manualReview, .transferReport, .resumeInterrupted]
}

public struct OpenShareConfiguration: Sendable {
    public var destination: any OpenShareDestination
    public var providers: [any OpenShareProvider]
    public var options: OpenShareTransferOptions
    public var capabilities: OpenShareTransferCapabilities
    #if canImport(SwiftUI)
    public var accent: Color?
    #endif
    public var storage: OpenShareStorage
    public var onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)?
    public var onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)?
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

    public var client: OpenShareClient {
        OpenShareClientPool.shared.client(for: self)
    }
}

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

public enum OpenShareTransferSource: Hashable, Sendable {
    case none
    case link(String)
    case file(URL)
    case transfer(id: String)
}
