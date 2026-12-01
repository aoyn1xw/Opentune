import Foundation

public enum OpenShareError: Error, Hashable, Sendable, LocalizedError {
    case invalidURL(reason: String)
    case unsupportedProvider(host: String)
    case notAPlaylist(reason: String)
    case authorizationRequired(provider: OpenShareProviderID)
    case authorizationDenied(provider: OpenShareProviderID)
    case authorizationCancelled
    case providerUnavailable(provider: OpenShareProviderID, reason: String)
    case rateLimited(retryAfterSeconds: Int?)
    case network(String)
    case notFound(String)
    case privateOrInaccessible(String)
    case unsupportedFormat(String)
    case malformedFile(String)
    case fileTooLarge(limitBytes: Int64)
    case validationFailed([String])
    case destination(String)
    case storage(String)
    case transferNotFound(id: String)
    case invalidState(String)
    case cancelled
    case unsupportedOperation(String)
    case exportFailed(String)
    case syncLinkNotFound(id: String)
    case syncConflictsUnresolved(count: Int)
    case syncFailed(String)
    case destinationPlaylistMissing(name: String)
    case mergeFailed(String)
    case nothingToMerge

    public var userMessage: String {
        switch self {
        case let .invalidURL(reason): return reason
        case let .unsupportedProvider(host): return "Links from \(host) aren't supported."
        case let .notAPlaylist(reason): return reason
        case let .authorizationRequired(provider): return "Connect \(provider.displayName) to continue."
        case let .authorizationDenied(provider): return "\(provider.displayName) access was denied."
        case .authorizationCancelled: return "Sign-in was cancelled."
        case let .providerUnavailable(_, reason): return reason
        case let .rateLimited(seconds):
            return seconds.map { "The service asked to slow down. Try again in \($0) seconds." } ?? "The service is limiting requests. Try again shortly."
        case let .network(detail): return detail.isEmpty ? "A network error occurred." : detail
        case let .notFound(what): return "\(what) couldn't be found."
        case let .privateOrInaccessible(what): return "\(what) is private or not available to this account."
        case let .unsupportedFormat(detail): return detail
        case let .malformedFile(detail): return "The file couldn't be read: \(detail)"
        case let .fileTooLarge(limit): return "The file is larger than the \(limit / (1024 * 1024)) MB limit."
        case let .validationFailed(issues): return issues.isEmpty ? "The playlist document isn't valid." : issues.joined(separator: " ")
        case let .destination(detail): return detail
        case let .storage(detail): return "Couldn't save the transfer: \(detail)"
        case .transferNotFound: return "That transfer no longer exists."
        case let .invalidState(detail): return detail
        case .cancelled: return "The transfer was cancelled."
        case let .unsupportedOperation(detail): return detail
        case let .exportFailed(detail): return "The playlist couldn't be exported. \(detail)"
        case .syncLinkNotFound: return "That playlist is no longer linked to its source."
        case let .syncConflictsUnresolved(count):
            return count == 1 ? "Choose how to resolve 1 conflict before syncing." : "Choose how to resolve \(count) conflicts before syncing."
        case let .syncFailed(detail): return "The playlist wasn't changed. \(detail)"
        case let .destinationPlaylistMissing(name): return "“\(name)” is no longer in your library."
        case let .mergeFailed(detail): return "The merged playlist wasn't saved. \(detail)"
        case .nothingToMerge: return "Choose at least two playlists, or one playlist and a link, to merge."
        }
    }

    public var errorDescription: String? { userMessage }

    public static func wrap(
        _ error: any Error, fallback: (String) -> OpenShareError = { .network($0) }, includeUnderlyingDetail: Bool = false
    ) -> OpenShareError {
        if let error = error as? OpenShareError { return error }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return .cancelled
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
                return .network("You're offline. Connect to the internet and try again.")
            case .timedOut: return .network("The service took too long to answer. Try again.")
            default: return .network("Couldn't reach the service. Try again.")
            }
        }
        let detail = includeUnderlyingDetail
            ? OpenShareLogRedactor.redact((error as? LocalizedError)?.errorDescription ?? String(describing: error))
            : "The operation couldn't be completed."
        return fallback(detail)
    }
}

public enum OpenShareLimits {
    public static let maxFileBytes: Int64 = 50 * 1024 * 1024
    public static let maxTracksPerPlaylist = 20_000
    public static let maxPlaylistsPerFile = 5_000
    public static let maxURLLength = 2_048
    public static let maxRedirects = 5
    public static let maxArtworkDimension = 1_024
    public static let maxCustomArtworkBytes: Int64 = 60 * 1024 * 1024
    public static let maxNestingDepth = 64
    public static let maxHistoryEntries = 200
    public static let maxStoredTerminalSessions = 50
    public static let maxSyncHistoryEntries = 200
    public static let maxSyncLinks = 500
    public static let maxMergeSources = 20
}
