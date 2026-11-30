import Foundation

/** Every error the SDK raises. `userMessage` is safe to show and never contains credentials. */
public enum OpenShareError: Error, Hashable, Sendable, LocalizedError {
    /** The input isn't a URL the SDK will open (bad scheme, credentials in the URL, too long…). */
    case invalidURL(reason: String)
    /** A well-formed URL whose host no registered provider handles. */
    case unsupportedProvider(host: String)
    /** A supported provider's URL that doesn't point to a playlist. */
    case notAPlaylist(reason: String)
    case authorizationRequired(provider: OpenShareProviderID)
    case authorizationDenied(provider: OpenShareProviderID)
    case authorizationCancelled
    /** The provider can't be used in this build or on this account (not configured, restricted app access, no subscription…). */
    case providerUnavailable(provider: OpenShareProviderID, reason: String)
    case rateLimited(retryAfterSeconds: Int?)
    case network(String)
    case notFound(String)
    case privateOrInaccessible(String)
    case unsupportedFormat(String)
    case malformedFile(String)
    case fileTooLarge(limitBytes: Int64)
    /** A document failed validation; the messages name each problem. */
    case validationFailed([String])
    /** The destination application's adapter reported a failure. */
    case destination(String)
    case storage(String)
    case transferNotFound(id: String)
    /** The operation isn't valid in the transfer's current state (e.g. retrying while it runs). */
    case invalidState(String)
    case cancelled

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
        }
    }

    public var errorDescription: String? { userMessage }

    /**
     * Maps any error to an `OpenShareError`; cancellation stays cancellation.
     *
     * The underlying error's text is never echoed by default: it can contain a request URL
     * or a callback carrying a code or token. `fallback` receives a generic message unless
     * the call site opts in with `includeUnderlyingDetail`, in which case the detail is
     * passed through `OpenShareLogRedactor` first. `OpenShareError`s and the `URLError`
     * mapping below are unaffected by the flag.
     */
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

/** Limits that protect against oversized or hostile inputs. */
public enum OpenShareLimits {
    /** Largest playlist file read into memory. */
    public static let maxFileBytes: Int64 = 50 * 1024 * 1024
    /** Most tracks in one playlist. */
    public static let maxTracksPerPlaylist = 20_000
    /** Most playlists read from one file. */
    public static let maxPlaylistsPerFile = 5_000
    /** Longest URL accepted as a playlist link. */
    public static let maxURLLength = 2_048
    /** Most redirects followed when expanding a short link. */
    public static let maxRedirects = 5
    /** Longest edge, in pixels, of custom playlist artwork handed to a destination. */
    public static let maxArtworkDimension = 1_024
    /** Largest custom artwork file accepted from the photo picker or Files, in bytes. */
    public static let maxCustomArtworkBytes: Int64 = 60 * 1024 * 1024
    /** Deepest nesting a decoded document may have (JSON objects/arrays, XML elements). Deeper input is refused before parsing. */
    public static let maxNestingDepth = 64
    /** Most finished transfers kept in history; older entries are pruned when a transfer finishes. */
    public static let maxHistoryEntries = 200
    /** Most finished (terminal) transfer sessions kept on disk; older ones are pruned when a transfer finishes. Sessions that can still resume are never pruned. */
    public static let maxStoredTerminalSessions = 50
}
