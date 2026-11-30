import OpenShareCore

// The `OpenShare` module is what applications import. It re-exports the platform-independent
// core and, where SwiftUI is available, adds the official transfer interface:
// `OpenShareTransferView`.
//
// The re-export is selective, not whole-module: only the types an adopting application
// genuinely needs are visible here. Everything else in `OpenShareCore` stays in-package —
// the SwiftUI target, the test support target and the tests use it through `package`
// access, but applications importing `OpenShare` never see it. Do not add
// `@_exported import OpenShareCore` back: that was the leak (the whole implementation
// became public API). When an application needs a new `OpenShareCore` type, add one
// `public typealias` here, in the group it belongs to.

// MARK: - Client

/** The SDK's programmatic entry point: resolving links, reading and writing playlist files, converting formats, matching, and running transfers without a user interface. */
public typealias OpenShareClient = OpenShareCore.OpenShareClient
/** A running (or finished) headless transfer. */
public typealias OpenShareTransferHandle = OpenShareCore.OpenShareTransferHandle

// MARK: - Providers

/** A source of playlists. Applications pass the built-in providers in `OpenShareConfiguration.providers` or implement their own. */
public typealias OpenShareProvider = OpenShareCore.OpenShareProvider
/** What a provider can supply. Only advertise what the implementation really returns. */
public typealias OpenShareProviderCapabilities = OpenShareCore.OpenShareProviderCapabilities
/** Whether the user must sign in before a provider can return playlists. */
public typealias OpenShareAuthorizationRequirement = OpenShareCore.OpenShareAuthorizationRequirement
/** The current authorization status of a provider. */
public typealias OpenShareAuthorizationStatus = OpenShareCore.OpenShareAuthorizationStatus
/** How long generated documents holding a provider's metadata may be kept. */
public typealias OpenShareMetadataRetention = OpenShareCore.OpenShareMetadataRetention
/** A URL shape a provider recognizes, for documentation and "supported links" UI. */
public typealias OpenShareURLPattern = OpenShareCore.OpenShareURLPattern
/** A playlist link, understood: which provider, what kind of collection, and its identifier. */
public typealias OpenSharePlaylistReference = OpenShareCore.OpenSharePlaylistReference
/** What a provider makes of an input string without touching the network. */
public typealias OpenShareLinkRecognition = OpenShareCore.OpenShareLinkRecognition
/** Progress of a tracklist download, reported from real page loads. */
public typealias OpenShareRetrievalProgress = OpenShareCore.OpenShareRetrievalProgress
/** Presents a provider's web sign-in. Headless callers supply their own. */
public typealias OpenShareAuthorizationContext = OpenShareCore.OpenShareAuthorizationContext
/** Signs a user in to a provider and keeps the resulting credentials. */
public typealias OpenShareAuthenticationProvider = OpenShareCore.OpenShareAuthenticationProvider
/** Identifies a provider (`.spotify`, `.appleMusic`, …). */
public typealias OpenShareProviderID = OpenShareCore.OpenShareProviderID
/** Spotify playlists from their public embed page — no client id, no sign-in, no token. */
public typealias SpotifyEmbedProvider = OpenShareCore.SpotifyEmbedProvider
/** Apple Music playlists from their public page — no developer token, no MusicKit App Service, no user permission, no sign-in. */
public typealias AppleMusicPageProvider = OpenShareCore.AppleMusicPageProvider
/** Detects playlist links and resolves them to a provider and a reference. */
public typealias OpenSharePlaylistResolver = OpenShareCore.OpenSharePlaylistResolver

// MARK: - Destination (what an application implements)

/** The application's catalog search, playlist creation and library persistence. */
public typealias OpenShareDestination = OpenShareCore.OpenShareDestination
/** Which application a transfer belongs to. */
public typealias OpenShareDestinationIdentity = OpenShareCore.OpenShareDestinationIdentity
/** What a destination can do (search, create, insert, artwork, …). */
public typealias OpenShareDestinationCapabilities = OpenShareCore.OpenShareDestinationCapabilities
/** A catalog search request, in the form the matching engine issues it. */
public typealias OpenShareCatalogQuery = OpenShareCore.OpenShareCatalogQuery
/** One catalog track a destination can insert. */
public typealias OpenShareCatalogTrack = OpenShareCore.OpenShareCatalogTrack
/** A playlist in the destination, as the adapter reports it. */
public typealias OpenShareDestinationPlaylist = OpenShareCore.OpenShareDestinationPlaylist
/** Ask the destination to create a playlist. */
public typealias OpenSharePlaylistCreationRequest = OpenShareCore.OpenSharePlaylistCreationRequest
/** Title/artist splitting and normalization shared by adapters. */
public typealias OpenShareTrackNormalizer = OpenShareCore.OpenShareTrackNormalizer
/** Recording-version verification verdict returned by destination adapters. */
public typealias OpenShareRecordingVerification = OpenShareCore.OpenShareRecordingVerification

// MARK: - Documents, errors, transfers

/** Every failure the SDK reports, with a user-readable message. */
public typealias OpenShareError = OpenShareCore.OpenShareError
/** The SDK's fixed limits (sizes, counts, timeouts). */
public typealias OpenShareLimits = OpenShareCore.OpenShareLimits
/** A playlist as a validated, shareable document. */
public typealias OpenShareDocument = OpenShareCore.OpenShareDocument
/** Where the SDK keeps documents, checkpoints and history. */
public typealias OpenShareStorage = OpenShareCore.OpenShareStorage
/** Options for a transfer: matching policy, artwork, naming, retention. */
public typealias OpenShareTransferOptions = OpenShareCore.OpenShareTransferOptions
/** Whether a transfer's documents are kept or deleted when it finishes. */
public typealias OpenShareDocumentRetention = OpenShareCore.OpenShareDocumentRetention
/** The final, factual result of a transfer, computed from the persisted session. */
public typealias OpenShareTransferResult = OpenShareCore.OpenShareTransferResult
/** One transfer's persisted state: its queue, progress and outcome. */
public typealias OpenShareTransferSession = OpenShareCore.OpenShareTransferSession
/** One entry in a transfer's queue, with its state. */
public typealias OpenShareTransferItem = OpenShareCore.OpenShareTransferItem
/** Totals over a transfer's queue, by state. */
public typealias OpenShareTransferCounts = OpenShareCore.OpenShareTransferCounts
/** A live update from a running transfer: session, item, retrieval progress or finish. */
public typealias OpenShareTransferEvent = OpenShareCore.OpenShareTransferEvent
/** How a transfer ended: completed, completed with errors, failed or cancelled. */
public typealias OpenShareTransferOutcome = OpenShareCore.OpenShareTransferOutcome
/** One finished transfer as listed in history. */
public typealias OpenShareHistoryEntry = OpenShareCore.OpenShareHistoryEntry

// MARK: - Models (what playlists and tracks are)

/** A playlist with every accessible track, in order. */
public typealias OpenSharePlaylist = OpenShareCore.OpenSharePlaylist
/** Title, artwork and track count without the tracklist, for previews. */
public typealias OpenSharePlaylistSummary = OpenShareCore.OpenSharePlaylistSummary
/** One playlist track, as a provider states it. */
public typealias OpenShareTrack = OpenShareCore.OpenShareTrack
/** Which versions a recording is: live, remix, remaster, acoustic, and the rest. */
public typealias OpenShareRecordingVersion = OpenShareCore.OpenShareRecordingVersion
/** One artist on a track. */
public typealias OpenShareArtist = OpenShareCore.OpenShareArtist
/** The album a track belongs to, when known. */
public typealias OpenShareAlbum = OpenShareCore.OpenShareAlbum
/** Cover art for a playlist or track. */
public typealias OpenShareArtwork = OpenShareCore.OpenShareArtwork
/** Where a playlist or track came from: provider, playlist id, URL. */
public typealias OpenShareSource = OpenShareCore.OpenShareSource
/** What a pasted string is: a playlist, a short link, empty or invalid. */
public typealias OpenShareLinkDetection = OpenShareCore.OpenShareLinkDetection

// MARK: - Files (reading, writing, validating)

/** The playlists read from a file. */
public typealias OpenShareDecodedFile = OpenShareCore.OpenShareDecodedFile
/** An encoded playlist file, in memory. */
public typealias OpenShareEncodedFile = OpenShareCore.OpenShareEncodedFile
/** A playlist file format (`.openshare`, JSON, CSV, XML, property list, M3U, …). */
public typealias OpenShareFileFormat = OpenShareCore.OpenShareFileFormat
/** Options for encoders that have choices. */
public typealias OpenShareEncodingOptions = OpenShareCore.OpenShareEncodingOptions
/** The result of checking a document against the OpenShare schema rules. */
public typealias OpenShareValidationReport = OpenShareCore.OpenShareValidationReport
/** One problem a validation found, with its severity, message and path. */
public typealias OpenShareValidationIssue = OpenShareCore.OpenShareValidationIssue
/** What converting a document to a format would lose. */
public typealias OpenShareMetadataLossReport = OpenShareCore.OpenShareMetadataLossReport
/** One field a format can or cannot carry. */
public typealias OpenShareField = OpenShareCore.OpenShareField
/** The result of converting one file to another format. */
public typealias OpenShareConversionResult = OpenShareCore.OpenShareConversionResult

// MARK: - Matching (what the catalog search returns)

/** The verdict for one source track: its classification and candidates. */
public typealias OpenShareMatchResult = OpenShareCore.OpenShareMatchResult
/** One catalog track that might be the source track, with its score and reasons. */
public typealias OpenShareMatchCandidate = OpenShareCore.OpenShareMatchCandidate
/** How confident the match is: exact, high confidence, ambiguous, unmatched, rejected, … */
public typealias OpenShareMatchClassification = OpenShareCore.OpenShareMatchClassification
/** The matching policy: thresholds, tolerances and the explicit-version rule. */
public typealias OpenShareMatchingPolicy = OpenShareCore.OpenShareMatchingPolicy
/** What happens when a clean source track meets the explicit recording. */
public typealias OpenShareExplicitCompatibility = OpenShareCore.OpenShareExplicitCompatibility
/** A catalog an application searches: `searchCatalog` answers the engine's queries. */
public typealias OpenShareCatalogSearchProvider = OpenShareCore.OpenShareCatalogSearchProvider
/** One page of catalog results for a query, plus the token for the page after it. */
public typealias OpenShareCatalogPage = OpenShareCore.OpenShareCatalogPage
/** A catalog that answers one page at a time; the engine pages until a match is accepted. */
public typealias OpenSharePagedCatalogSearchProvider = OpenShareCore.OpenSharePagedCatalogSearchProvider
/** Structured per-signal verification evidence for one candidate. */
public typealias OpenShareVerificationEvidence = OpenShareCore.OpenShareVerificationEvidence
/** One verification signal's outcome: match, mismatch or unknown. */
public typealias OpenShareVerificationSignal = OpenShareCore.OpenShareVerificationSignal

// MARK: - Logging and retry

/** Redacts credentials and tokens from text before it is logged. */
public typealias OpenShareLogRedactor = OpenShareCore.OpenShareLogRedactor
/** How transient failures are retried: attempts, backoff, Retry-After cap. */
public typealias OpenShareRetryPolicy = OpenShareCore.OpenShareRetryPolicy
