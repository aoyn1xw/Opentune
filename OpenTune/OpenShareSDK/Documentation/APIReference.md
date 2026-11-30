# API reference

This page lists every public type, initializer, protocol, property, method, callback and error in
the three modules of OpenShareSDK: `OpenShareCore`, `OpenShare` and `OpenShareApple`.

**The Swift doc comments in the source and the DocC catalog
(`Sources/OpenShare/OpenShare.docc`) are the canonical reference.** This page is generated from
them: the list of symbols comes from the compiler's symbol graph for each module (public symbols
only), the declarations are copied from the source, and each description is the first sentence of
the symbol's doc comment, or a one-line summary where the source has none. If this page and the
source disagree, the source is right.

Conventions:

- Applications import `OpenShare`, which re-exports `OpenShareCore`. Symbols under
  "`OpenShareApple` module" need `import OpenShareApple`.
- `public package(set)` properties are readable by applications and writable only inside the SDK
  package.
- For types that conform to one of the SDK's own protocols, members that only implement a protocol
  requirement and have no documentation of their own are listed by name under "Protocol
  requirements implemented"; their signatures are the protocol's.
- Compiler-synthesized members (`Equatable`, `Hashable`, `Codable` synthesis, `CaseIterable.allCases`,
  `OptionSet` algebra) are not listed.
- Symbols with `package` or internal access are not public API and are not listed. They include the
  transfer engine (`TransferEngine`, `TransferDependencies`, `TransferSessionStore`,
  `TransferJournalEntry`), the `package` initializers of `OpenShareTransferSession`,
  `OpenShareTransferItem` and `OpenShareHistoryEntry`, the `package` members of `OpenShareClient`
  and `OpenShareStorage`, and every `OS…` view, view model and design-system type in the
  `OpenShare` module. See [Integration policy](IntegrationPolicy.md).

Guides: [Configuration](Configuration.md), [Destination adapters](DestinationAdapters.md),
[Catalog search](CatalogSearch.md), [Transfer results](TransferResults.md),
[Provider authorization](ProviderAuthorization.md), [File formats](FileFormats.md),
[Error handling](ErrorHandling.md).

## Contents

- [Official interface and configuration (OpenShare module)](#official-interface-and-configuration-openshare-module)
- [Client](#client)
- [Destination adapter](#destination-adapter)
- [Catalog search and matching](#catalog-search-and-matching)
- [Transfer options, state and results](#transfer-options-state-and-results)
- [Playlist and document models](#playlist-and-document-models)
- [Providers and authorization](#providers-and-authorization)
- [Spotify provider](#spotify-provider)
- [Apple Music (OpenShareCore helpers)](#apple-music-opensharecore-helpers)
- [Apple Music provider (OpenShareApple module)](#apple-music-provider-openshareapple-module)
- [Link resolution](#link-resolution)
- [Serialization, conversion and validation](#serialization-conversion-and-validation)
- [Format codecs](#format-codecs)
- [Networking and retry](#networking-and-retry)
- [Security](#security)
- [Errors and limits](#errors-and-limits)

## Official interface and configuration (`OpenShare` module)

### `OpenShareHistoryView`

```swift
public struct OpenShareHistoryView: View
```

OpenShare's transfer history: finished transfers and interrupted ones, with the actions that apply to each (resume, view results and retry, export or delete the generated document, remove).

| Declaration | Description |
| --- | --- |
| `public init(configuration: OpenShareConfiguration)` | Creates the history list for the configuration's storage and destination. |
| `public var body: some View` | The view's content. |

### `OpenShareTransferView`

```swift
public struct OpenShareTransferView: View
```

The official OpenShare transfer interface.

| Declaration | Description |
| --- | --- |
| `public init(configuration: OpenShareConfiguration, source: OpenShareTransferSource = .none)` | Creates the transfer interface for a configuration, starting with `source`. |
| `public var body: some View` | The view's content. |

### `OpenShareTransferCapabilities`

```swift
public struct OpenShareTransferCapabilities: OptionSet, Hashable, Sendable
```

Optional parts of the official transfer experience an application can switch off.

| Declaration | Description |
| --- | --- |
| `public let rawValue: Int` | The raw value. |
| `public init(rawValue: Int)` | Creates a value from its raw value. |
| `public static let customArtwork = OpenShareTransferCapabilities(rawValue: 1 << 0)` | Let the user pick a playlist cover from Photos or Files. |
| `public static let documentExport = OpenShareTransferCapabilities(rawValue: 1 << 1)` | Offer "Export OpenShare File" (OpenShare, XML, CSV, JSON, Property List) on the results screen. |
| `public static let manualReview = OpenShareTransferCapabilities(rawValue: 1 << 2)` | Let the user pick an alternative catalog track for songs that weren't matched automatically. |
| `public static let transferReport = OpenShareTransferCapabilities(rawValue: 1 << 3)` | Offer "Share Transfer Report" on the results screen. |
| `public static let resumeInterrupted = OpenShareTransferCapabilities(rawValue: 1 << 4)` | Show interrupted transfers on the first screen so they can be resumed. |
| `public static let all: OpenShareTransferCapabilities = [.customArtwork, .documentExport, .manualReview, .transferReport, .resumeInterrupted]` | Every optional part enabled. |

### `OpenShareConfiguration`

```swift
public struct OpenShareConfiguration: Sendable
```

Everything an application supplies to use OpenShare: its destination adapter, the source providers it is authorized to use, and callbacks for the result.

| Declaration | Description |
| --- | --- |
| `public var destination: any OpenShareDestination` | The application's catalog search, playlist creation and library persistence. |
| `public var providers: [any OpenShareProvider]` | Authorized source providers, e.g. `SpotifyProvider(configuration:)` and `AppleMusicProvider()`. |
| `public var options: OpenShareTransferOptions` | Transfer options for every transfer started from this configuration. |
| `public var capabilities: OpenShareTransferCapabilities` | Optional parts of the official interface that are enabled. |
| `public var storage: OpenShareStorage` | Where the SDK keeps documents, checkpoints and history. |
| `public var onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)?` | Called exactly once per transfer, on the main actor, when it first reaches a terminal state (completed, completed with errors, failed or cancelled). |
| `public var onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)?` | Called on the main actor each time a retry or a manual match changes an already-delivered result. |
| `public var onOpenPlaylist: (@MainActor @Sendable (_ playlistID: String) -> Void)?` | Called on the main actor when the user chooses "Open Playlist", with the destination playlist's identifier as returned by `OpenShareDestination.createPlaylist`. |
| `public init(destination: any OpenShareDestination, providers: [any OpenShareProvider], options: OpenShareTransferOptions = .automatic, capabilities: OpenShareTransferCapabilities = .all, storage: OpenShareStorage = .applicationSupport, onCompletion: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil, onResultUpdated: (@MainActor @Sendable (OpenShareTransferResult) -> Void)? = nil, onOpenPlaylist: (@MainActor @Sendable (_ playlistID: String) -> Void)? = nil)` | Creates an `OpenShareConfiguration`. |
| `public var client: OpenShareClient` | The client behind the official interface for this configuration's storage: one per storage location, shared by every `OpenShareTransferView`, so a transfer has a single owner. |

### `OpenShareTransferSource`

```swift
public enum OpenShareTransferSource: Hashable, Sendable
```

What an `OpenShareTransferView` starts with.

| Declaration | Description |
| --- | --- |
| `case none` | The empty first screen. |
| `case link(String)` | The first screen with this link already entered (e.g. from a share extension or the clipboard). |
| `case file(URL)` | A playlist file (`.openshare`, CSV, XML, JSON, property list, M3U…) to transfer. |
| `case transfer(id: String)` | An existing transfer: resumes it when interrupted, shows its results when finished. |

## Client

### `OpenShareClient`

```swift
public final class OpenShareClient: Sendable
```

The SDK's programmatic entry point: resolving links, reading and writing playlist files, converting formats, matching, and running transfers without a user interface.

| Declaration | Description |
| --- | --- |
| `public let registry: OpenShareProviderRegistry` | Source providers this client can use. |
| `public let storage: OpenShareStorage` | Where this client keeps documents, checkpoints and history. |
| `public init(providers: [any OpenShareProvider] = [], storage: OpenShareStorage = .applicationSupport, urlSession: URLSession? = nil)` | Creates a client with the given providers and storage; a nil `urlSession` uses an ephemeral session. |
| `public func register(_ provider: any OpenShareProvider)` | Adds a source provider (or replaces the one with the same id). |
| `public func provider(for id: OpenShareProviderID) -> (any OpenShareProvider)?` | The registered provider with this id, if any. |
| `public var supportedProvidersDescription: String` | "Spotify and Apple Music"-style list of the registered providers, for messages. |
| `public func authorizationStatus(for id: OpenShareProviderID) async -> OpenShareAuthorizationStatus` | The provider's authorization status; `.unavailable` when it is not registered. |
| `public func authorize(_ id: OpenShareProviderID, using context: any OpenShareAuthorizationContext) async throws` | Signs the user in to a provider that requires it. |
| `public func signOut(of id: OpenShareProviderID) async` | Forgets the provider's stored credentials. |
| `public func detect(_ input: String) -> OpenShareLinkDetection` | Classifies a pasted string without any network access. |
| `public func detectProvider(_ input: String) -> OpenShareProviderID?` | The provider a link belongs to, when it is a supported playlist or short link. |
| `public func resolve(_ input: String) async throws -> OpenSharePlaylistReference` | Validates a link and identifies its playlist, expanding supported short links safely. |
| `public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary` | Title, artwork and track count of a playlist, where the provider offers them without the tracklist. |
| `public func playlist(from input: String, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)? = nil) async throws -> OpenSharePlaylist` | The playlist behind a link, with its complete accessible tracklist. |
| `public func playlist(for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)? = nil) async throws -> OpenSharePlaylist` | The playlist for an already resolved reference; throws when the provider is not authorized. |
| `public func generateDocument(from input: String) async throws -> OpenShareDocument` | Resolves a link and returns its playlist as a validated document, entirely in memory. |
| `public func generateFile(from input: String, format: OpenShareFileFormat = .openShare, directory: URL) async throws -> (document: OpenShareDocument, fileURL: URL)` | Resolves a link and writes its playlist as a file of `format` into `directory`. |
| `public func read(_ fileURL: URL) async throws -> OpenShareDocument` | Reads a playlist file of any supported format; a file holding several playlists yields the first. |
| `public func readAll(_ fileURL: URL) async throws -> OpenShareDecodedFile` | Reads every playlist in a file, with the detected format and any warnings. |
| `public func export(_ document: OpenShareDocument, format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default) async throws -> OpenShareEncodedFile` | Encodes a document; the result's `lossReport` says what the format couldn't carry. |
| `public func export(_ document: OpenShareDocument, format: OpenShareFileFormat, toDirectory directory: URL, options: OpenShareEncodingOptions = .default) async throws -> URL` | Encodes a document and writes it into `directory` under a safe, unique file name. |
| `public func conversionPreview(for document: OpenShareDocument, format: OpenShareFileFormat) -> OpenShareMetadataLossReport` | What converting `document` to `format` would lose, without converting. |
| `public func convert(_ files: [URL], to format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default) async -> [OpenShareConversionResult]` | Converts files to `format` in `directory`; one unreadable file doesn't stop the others. |
| `public func validate(_ document: OpenShareDocument) -> OpenShareValidationReport` | Validates a document in memory. |
| `public func validate(_ fileURL: URL) throws -> OpenShareValidationReport` | Validates an `.openshare` file on disk. |
| `public func match(_ tracks: [OpenShareTrack], in catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy = .default, maxConcurrentSearches: Int = 4) async throws -> [OpenShareMatchResult]` | Matches tracks against a catalog, in order, with bounded concurrency. |
| `public func transfer(from input: String, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic, playlistName: String? = nil, authorization: (any OpenShareAuthorizationContext)? = nil) async throws -> OpenShareTransferResult` | Transfers the playlist behind `input` into `destination` and returns when it has finished. |
| `public func startTransfer(from input: String, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic, playlistName: String? = nil, authorization: (any OpenShareAuthorizationContext)? = nil) async throws -> OpenShareTransferHandle` | Starts a transfer and returns a handle for observing progress, cancelling and awaiting the result. |
| `public func transfer(_ document: OpenShareDocument, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic, playlistName: String? = nil) async throws -> OpenShareTransferResult` | Transfers a playlist document (for example one read from a file) into `destination`. |
| `public func startTransfer(_ document: OpenShareDocument, to destination: any OpenShareDestination, options: OpenShareTransferOptions = .automatic, playlistName: String? = nil) async throws -> OpenShareTransferHandle` | Starts transferring a document and returns a handle. |
| `public func cancelTransfer(id: String) async` | Stops a running transfer. |
| `public func resumeTransfer(id: String, to destination: any OpenShareDestination, authorization: (any OpenShareAuthorizationContext)? = nil) async throws -> OpenShareTransferHandle` | Continues a transfer that was interrupted (the process ended while it ran), or retries the failed and unprocessed tracks of one that finished. |
| `public func transfers() async -> [OpenShareTransferSession]` | Every transfer with a checkpoint on disk, newest first. |
| `public func resumableTransfers() async -> [OpenShareTransferSession]` | Transfers that stopped before finishing and can be continued with `resumeTransfer`. |
| `public func history() async -> [OpenShareHistoryEntry]` | Finished transfers, newest first. |
| `public func documentURL(forTransfer id: String) async -> URL?` | The generated `.openshare` document of a transfer, while it is still stored. |
| `public func deleteDocument(forTransfer id: String) async` | Deletes a transfer's generated document but keeps its history. |
| `public func deleteTransfer(id: String) async` | Removes a transfer from history together with its checkpoint, artwork and generated document. |
| `public func session(id: String) async -> OpenShareTransferSession?` | The transfer's session: live when it is running, otherwise loaded from disk. |

### `OpenShareTransferHandle`

```swift
public struct OpenShareTransferHandle: Sendable
```

A running (or finished) headless transfer.

| Declaration | Description |
| --- | --- |
| `public let id: String` | The transfer's identifier, for `cancelTransfer`, `resumeTransfer` and history. |
| `public let events: AsyncStream<OpenShareTransferEvent>` | Live updates, starting with the current session. |
| `public func result() async -> OpenShareTransferResult` | Waits for the transfer to reach a terminal state and returns its result. |
| `public func cancel() async` | Stops the transfer. Committed tracks stay. |

## Destination adapter

### `OpenShareDestinationIdentity`

```swift
public struct OpenShareDestinationIdentity: Codable, Hashable, Sendable
```

The destination application, as named in the UI, documents and reports.

| Declaration | Description |
| --- | --- |
| `public var id: String` | A stable identifier, e.g. the bundle identifier. |
| `public var displayName: String` | The name users know the application by, e.g. "OpenTune". |
| `public init(id: String, displayName: String)` | Creates an `OpenShareDestinationIdentity`. |

### `OpenShareDestinationCapabilities`

```swift
public struct OpenShareDestinationCapabilities: OptionSet, Codable, Hashable, Sendable
```

What the destination supports.

| Declaration | Description |
| --- | --- |
| `public let rawValue: Int` | The raw value. |
| `public init(rawValue: Int)` | Creates a value from its raw value. |
| `public static let playlistArtwork = OpenShareDestinationCapabilities(rawValue: 1 << 0)` | `createPlaylist` stores `OpenSharePlaylistCreationRequest.artwork`. |
| `public static let playlistDescriptions = OpenShareDestinationCapabilities(rawValue: 1 << 1)` | `createPlaylist` stores `OpenSharePlaylistCreationRequest.description`. |
| `public static let rollback = OpenShareDestinationCapabilities(rawValue: 1 << 2)` | `deletePlaylist` is implemented, so a failed or cancelled transfer can be rolled back. |
| `public static let duplicateTracks = OpenShareDestinationCapabilities(rawValue: 1 << 3)` | A playlist may contain the same track more than once. |
| `public static let all: OpenShareDestinationCapabilities = [.playlistArtwork, .playlistDescriptions, .rollback, .duplicateTracks]` | All four capabilities. |

### `OpenShareDestinationPlaylist`

```swift
public struct OpenShareDestinationPlaylist: Codable, Hashable, Sendable, Identifiable
```

A playlist in the destination application.

| Declaration | Description |
| --- | --- |
| `public var id: String` | The destination's playlist identifier. |
| `public var name: String` | The playlist's name. |
| `public init(id: String, name: String)` | Creates an `OpenShareDestinationPlaylist`. |

### `OpenSharePlaylistArtwork`

```swift
public struct OpenSharePlaylistArtwork: Hashable, Sendable
```

Playlist cover image data chosen by the user or downloaded from the source.

| Declaration | Description |
| --- | --- |
| `public var imageData: Data` | Encoded image data (JPEG or PNG). |
| `public var origin: Origin` | Whether the image is the source cover or one the user picked. |
| `public init(imageData: Data, origin: Origin)` | Creates an `OpenSharePlaylistArtwork`. |

### `OpenSharePlaylistArtwork.Origin`

```swift
public enum Origin: String, Codable, Hashable, Sendable
```

Where a playlist cover came from.

| Declaration | Description |
| --- | --- |
| `case source` | The source playlist's own cover. |
| `case custom` | An image the user picked. |

### `OpenSharePlaylistCreationRequest`

```swift
public struct OpenSharePlaylistCreationRequest: Hashable, Sendable
```

Everything the destination needs to create the playlist.

| Declaration | Description |
| --- | --- |
| `public var transferID: String` | The transfer this playlist belongs to; the same value on every retry of the same transfer. |
| `public var name: String` | The final name: the user's choice, or the source playlist's title, made unique per the conflict policy. |
| `public var description: String?` | The description to store; nil when not applicable. |
| `public var artwork: OpenSharePlaylistArtwork?` | The cover to store; nil when not applicable. |
| `public var source: OpenShareSource` | The source playlist's origin. |
| `public init(transferID: String, name: String, description: String? = nil, artwork: OpenSharePlaylistArtwork? = nil, source: OpenShareSource)` | Creates an `OpenSharePlaylistCreationRequest`. |

### `OpenShareDestination`

```swift
public protocol OpenShareDestination: OpenShareCatalogSearchProvider
```

The consuming application's catalog and library.

| Declaration | Description |
| --- | --- |
| `var identity: OpenShareDestinationIdentity { get }` | The destination application's identity. |
| `var capabilities: OpenShareDestinationCapabilities { get }` | What the destination supports. |
| `func playlists() async throws -> [OpenShareDestinationPlaylist]` | The user's existing playlists, to avoid name conflicts and to recognise an interrupted creation. |
| `func createPlaylist(_ request: OpenSharePlaylistCreationRequest) async throws -> OpenShareDestinationPlaylist` | Creates an empty playlist and persists it. |
| `func insert(_ tracks: [OpenShareCatalogTrack], at index: Int, intoPlaylist playlistID: String) async throws` | Inserts `tracks`, in the given order, so the first lands at `index` in the playlist, and persists the change. |
| `func trackIDs(inPlaylist playlistID: String) async throws -> [String]` | The catalog track ids currently in the playlist, in order; the SDK reconciles its reported states against this. |
| `func deletePlaylist(id: String) async throws` | Deletes a playlist this transfer created. |
| `func commit(playlistID: String) async throws` | Called once after the last insertion, for adapters that batch persistence or refresh derived state. |
| `var capabilities: OpenShareDestinationCapabilities` | Default implementation: `[.duplicateTracks]`. |
| `func deletePlaylist(id: String) async throws` | Default implementation: throws `OpenShareError.destination`. |
| `func commit(playlistID: String) async throws` | Default implementation: does nothing. |

## Catalog search and matching

### `OpenShareCatalogTrack`

```swift
public struct OpenShareCatalogTrack: Codable, Hashable, Sendable, Identifiable
```

A track in the destination application's catalog.

| Declaration | Description |
| --- | --- |
| `public var id: String` | The destination's identifier; what `OpenShareDestination.insert` receives back. |
| `public var title: String` | The track title. |
| `public var artists: [String]` | Artist names, primary first. |
| `public var album: String?` | The album title. |
| `public var durationMs: Int64?` | Duration in milliseconds. |
| `public var isrc: String?` | The ISRC, when the catalog has it. |
| `public var isExplicit: Bool?` | The catalog's explicit flag. |
| `public var artworkURL: URL?` | Artwork to show in the queue and results. |
| `public var isUnofficial: Bool` | True when the catalog marks this result as something other than the official audio recording (e.g. a user-uploaded video). |
| `public var payload: Data?` | The adapter's own encoding of its native track model, handed back untouched on insert, so the adapter doesn't need a second lookup. |
| `public init(id: String, title: String, artists: [String], album: String? = nil, durationMs: Int64? = nil, isrc: String? = nil, isExplicit: Bool? = nil, artworkURL: URL? = nil, isUnofficial: Bool = false, payload: Data? = nil)` | Creates an `OpenShareCatalogTrack`. |
| `public var artistText: String` | Artist names joined with ", ". |

### `OpenShareCatalogQuery`

```swift
public struct OpenShareCatalogQuery: Hashable, Sendable
```

A catalog search the SDK asks the destination to run.

| Declaration | Description |
| --- | --- |
| `public var text: String` | Free text built from the source track, e.g. "Song Title Primary Artist". |
| `public var track: OpenShareTrack` | The source track being matched, for adapters that can search by ISRC or other fields. |
| `public var limit: Int` | The most results the SDK will look at. |
| `public init(text: String, track: OpenShareTrack, limit: Int = 20)` | Creates an `OpenShareCatalogQuery`. |

### `OpenShareCatalogSearchProvider`

```swift
public protocol OpenShareCatalogSearchProvider: Sendable
```

The destination application's catalog search.

| Declaration | Description |
| --- | --- |
| `func searchCatalog(_ query: OpenShareCatalogQuery) async throws -> [OpenShareCatalogTrack]` | Catalog tracks for `query`, best first. |

### `OpenShareMatchClassification`

```swift
public enum OpenShareMatchClassification: String, Codable, Hashable, Sendable, CaseIterable
```

How sure the matcher is.

| Declaration | Description |
| --- | --- |
| `case exact` | Same recording identifier, or exact title + primary artist + version with agreeing duration. |
| `case highConfidence` | Strong agreement; accepted automatically under the default policy. |
| `case ambiguous` | Plausible candidates exist but none is reliable enough to accept automatically. |
| `case unmatched` | The catalog search returned nothing suitable. |
| `case unavailable` | The catalog has the recording but reports it can't be used. |
| `case unsupported` | The source entry can't be matched at all (e.g. no title). |

### `OpenShareMatchCandidate`

```swift
public struct OpenShareMatchCandidate: Codable, Hashable, Sendable, Identifiable
```

One catalog result considered for a source track.

| Declaration | Description |
| --- | --- |
| `public var track: OpenShareCatalogTrack` | The catalog track. |
| `public var score: Double` | Internal heuristic score, 0...1, for ordering and thresholds only. |
| `public var reasons: [String]` | Human-readable reasons, e.g. "Same ISRC", "Duration within 2 s", "Live version differs". |
| `public var id: String` | `track.id`. |
| `public init(track: OpenShareCatalogTrack, score: Double, reasons: [String] = [])` | Creates an `OpenShareMatchCandidate`. |

### `OpenShareMatchResult`

```swift
public struct OpenShareMatchResult: Codable, Hashable, Sendable
```

The outcome of matching one source track.

| Declaration | Description |
| --- | --- |
| `public var classification: OpenShareMatchClassification` | The tier the best candidate reached. |
| `public var accepted: OpenShareMatchCandidate?` | The accepted candidate; non-nil only when the policy accepts `classification` automatically. |
| `public var candidates: [OpenShareMatchCandidate]` | Candidates best first (including the accepted one), for manual review. |
| `public init(classification: OpenShareMatchClassification, accepted: OpenShareMatchCandidate? = nil, candidates: [OpenShareMatchCandidate] = [])` | Creates an `OpenShareMatchResult`. |

### `OpenShareMatchingPolicy`

```swift
public struct OpenShareMatchingPolicy: Codable, Hashable, Sendable
```

How the matcher decides.

| Declaration | Description |
| --- | --- |
| `public var acceptsHighConfidence: Bool` | Accept `.highConfidence` matches automatically (exact ones always are). |
| `public var exactThreshold: Double` | Score at or above which a candidate is exact (given the exactness rules also hold). |
| `public var highConfidenceThreshold: Double` | Score at or above which a candidate is high confidence. |
| `public var candidateThreshold: Double` | Score below which a candidate isn't kept at all. |
| `public var ambiguityMargin: Double` | Two top candidates closer than this, for different recordings, make the match ambiguous. |
| `public var durationToleranceMs: Int64` | Duration difference still counted as the same recording. |
| `public var weakDurationToleranceMs: Int64` | Duration difference beyond which a candidate can't be auto-accepted. |
| `public var maxCandidates: Int` | Most candidates kept per track. |
| `public init(acceptsHighConfidence: Bool = true, exactThreshold: Double = 0.97, highConfidenceThreshold: Double = 0.85, candidateThreshold: Double = 0.60, ambiguityMargin: Double = 0.05, durationToleranceMs: Int64 = 3_000, weakDurationToleranceMs: Int64 = 8_000, maxCandidates: Int = 5)` | Creates an `OpenShareMatchingPolicy`. |
| `` public static let `default` = OpenShareMatchingPolicy() `` | Accepts exact and high-confidence matches. |
| `public static let strict = OpenShareMatchingPolicy(acceptsHighConfidence: false)` | Only exact matches are accepted; everything else is left for review. |

### `OpenShareMatchingEngine`

```swift
public actor OpenShareMatchingEngine
```

Deterministic, heuristic matching of source tracks against a destination catalog.

| Declaration | Description |
| --- | --- |
| `public nonisolated let policy: OpenShareMatchingPolicy` | The policy every match is decided with. |
| `public init(catalog: any OpenShareCatalogSearchProvider, policy: OpenShareMatchingPolicy = .default, maxConcurrentSearches: Int = 4, retry: OpenShareRetryPolicy = .default, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) })` | An engine searching `catalog`. |
| `public func match(_ track: OpenShareTrack, onSearchStarted: (@Sendable () -> Void)? = nil, onScoring: (@Sendable () -> Void)? = nil) async throws -> OpenShareMatchResult` | Matches one track. |
| `public nonisolated func rank(_ candidates: [OpenShareCatalogTrack], for track: OpenShareTrack) -> [OpenShareMatchCandidate]` | Scores an explicit list of candidates without searching (used for manual review). |
| `public func clearCache()` | Drops cached search results. |
| `public nonisolated static func queries(for track: OpenShareTrack) -> [String]` | Search queries the engine would issue for a track, most specific first (max 2). |

### `OpenShareTrackNormalizer`

```swift
public enum OpenShareTrackNormalizer
```

Text normalization for matching: folds titles and artist names from different services into comparable forms, and reads the recording-version tags ("Live", "Remix", "Remastered 2011"…) and featured artists out of titles.

| Declaration | Description |
| --- | --- |
| `public static func normalizedTitle(_ title: String) -> String` | The comparable "core" of `title`: folded (case, diacritics, punctuation) with featured artists, recording-version tags and upload noise such as "(Official Video)" removed. |
| `public static func normalizedArtist(_ name: String) -> String` | A comparable form of an artist name: case, diacritics and punctuation folded ("Beyoncé" → "beyonce"). |
| `public static func version(of title: String, isExplicit: Bool? = nil) -> OpenShareRecordingVersion` | The recording-version flags named in `title` ("(Live)", " - Remastered 2011", "Kygo Remix"…), plus `.explicit` / `.clean` when `isExplicit` says so. |
| `public static func featuredArtists(in title: String) -> [String]` | Artists a title credits as featured. |
| `public static func normalizedISRC(_ isrc: String?) -> String?` | An ISRC as 12 uppercase alphanumerics (hyphens and spaces dropped), or nil when it isn't one. |
| `public static func splitArtists(_ credit: String) -> [String]` | The individual names in an artist credit, in order; "A, B & C feat. D" gives ["A", "B", "C", "D"]. |
| `public static func similarity(_ lhs: String, _ rhs: String) -> Double` | Fuzzy similarity of two already-normalized strings in 0...1 (a heuristic for ordering and thresholds, not a probability): the best of a Levenshtein ratio on the text, the same on its sorted tokens, token overlap (Dice), and token containment (one side's words all present in the other). |

## Transfer options, state and results

### `OpenShareConflictPolicy`

```swift
public enum OpenShareConflictPolicy: String, Codable, Hashable, Sendable
```

What to do when the destination already has a playlist with the chosen name.

| Declaration | Description |
| --- | --- |
| `case uniqueName` | Create the new playlist under a unique name. |
| `case allowSameName` | Create it with the same name alongside the existing one. |
| `case fail` | Stop the transfer with an error instead. |

### `OpenShareDocumentRetention`

```swift
public enum OpenShareDocumentRetention: String, Codable, Hashable, Sendable
```

What happens to the generated `.openshare` document when the transfer ends.

| Declaration | Description |
| --- | --- |
| `case keep` | Keep it in SDK storage (history, export, resume). |
| `case deleteWhenFinished` | Delete it as soon as the transfer reaches a terminal state. |

### `OpenShareTransferOptions`

```swift
public struct OpenShareTransferOptions: Codable, Hashable, Sendable
```

Settings for a transfer: matching, naming, artwork, retention and concurrency.

| Declaration | Description |
| --- | --- |
| `public var matchingPolicy: OpenShareMatchingPolicy` | How the matcher decides. |
| `public var conflictPolicy: OpenShareConflictPolicy` | What to do when the playlist name is taken. |
| `public var preservesDescription: Bool` | Copy the source description when the destination supports descriptions. |
| `public var usesSourceArtwork: Bool` | Use the source playlist's cover when the user didn't pick one and the destination supports artwork. |
| `public var documentRetention: OpenShareDocumentRetention` | What happens to the generated document when the transfer ends. |
| `public var maxConcurrentSearches: Int` | Most catalog searches in flight at once (1...8). |
| `public var rollsBackEmptyPlaylistOnCancel: Bool` | Delete the created playlist when the transfer is cancelled before any track was committed. |
| `public init(matchingPolicy: OpenShareMatchingPolicy = .default, conflictPolicy: OpenShareConflictPolicy = .uniqueName, preservesDescription: Bool = true, usesSourceArtwork: Bool = true, documentRetention: OpenShareDocumentRetention = .keep, maxConcurrentSearches: Int = 4, rollsBackEmptyPlaylistOnCancel: Bool = true)` | Creates an `OpenShareTransferOptions`. |
| `public static let automatic = OpenShareTransferOptions()` | Match automatically, accept exact and high-confidence matches, keep the generated document. |

### `OpenShareTrackTransferState`

```swift
public enum OpenShareTrackTransferState: String, Codable, Hashable, Sendable, CaseIterable
```

The four user-facing states of one playlist entry.

| Declaration | Description |
| --- | --- |
| `case queued` | Waiting to be processed. |
| `case inProgress` | Being searched, matched or committed right now. |
| `case done` | Matched and committed to the destination playlist. |
| `case error` | Could not be matched or committed. |
| `public var label: String` | The label shown next to the symbol. |
| `public var symbolName: String` | The SF Symbol for the state (all available since iOS 14 / macOS 11). |
| `public var isTerminal: Bool` | True for `.done` and `.error`. |

### `OpenShareTrackOperation`

```swift
public enum OpenShareTrackOperation: String, Codable, Hashable, Sendable
```

What the SDK is doing with an in-progress track.

| Declaration | Description |
| --- | --- |
| `case committing` | Inserting into the playlist. |
| `case matching` | Scoring the results. |
| `case searching` | Searching the catalog. |
| `public var label: String` | The label shown in the queue ("Searching catalog", "Matching", "Adding to playlist"). |

### `OpenShareTrackFailure`

```swift
public struct OpenShareTrackFailure: Codable, Hashable, Sendable
```

Why a track ended in the Error state.

| Declaration | Description |
| --- | --- |
| `public var reason: Reason` | The failure category. |
| `public var message: String` | A concise explanation for the user. |
| `public init(reason: Reason, message: String? = nil)` | Creates a failure; a nil message uses `defaultMessage(for:)`. |
| `public var isRetryable: Bool` | Whether running the same automatic steps again could succeed (transient failures only). |
| `public static func defaultMessage(for reason: Reason) -> String` | The standard user-facing message for a reason. |

### `OpenShareTrackFailure.Reason`

```swift
public enum Reason: String, Codable, Hashable, Sendable
```

The category of a track failure.

| Declaration | Description |
| --- | --- |
| `case notFound` | The catalog search returned nothing suitable. |
| `case ambiguousMatch` | Candidates exist but none was accepted automatically. |
| `case unavailable` | The catalog has the recording but it cannot be used. |
| `case networkFailure` | The catalog search failed after retries. |
| `case providerRestriction` | The catalog kept limiting requests. |
| `case unsupportedTrack` | The source entry cannot be matched (no title). |
| `case insertionFailed` | The destination refused or did not keep the track. |
| `case cancelled` | The transfer was cancelled before the track was processed. |

### `OpenShareTransferItem`

```swift
public struct OpenShareTransferItem: Codable, Hashable, Sendable, Identifiable
```

One entry of the transfer queue: a source track and what has happened to it.

| Declaration | Description |
| --- | --- |
| `public var id: String` | `OpenShareTrack.id`; unique per playlist entry, so repeated songs are separate items. |
| `public package(set) var track: OpenShareTrack` | The source track. |
| `public package(set) var state: OpenShareTrackTransferState` | The item's state. |
| `public package(set) var operation: OpenShareTrackOperation?` | Set while `state` is `.inProgress`. |
| `public package(set) var destinationTrack: OpenShareCatalogTrack?` | The destination track committed for this entry; set only when `state` is `.done`. |
| `public package(set) var classification: OpenShareMatchClassification?` | The match classification, once matched. |
| `public package(set) var failure: OpenShareTrackFailure?` | Set only when `state` is `.error`. |
| `public package(set) var candidates: [OpenShareMatchCandidate]` | Alternative catalog tracks the user can choose from when the match wasn't accepted. |
| `public var position: Int` | 0-based position in the source playlist. |

### `OpenShareTransferStage`

```swift
public enum OpenShareTransferStage: String, Codable, Hashable, Sendable, CaseIterable
```

The stage of the whole transfer, reported from the operation actually running.

| Declaration | Description |
| --- | --- |
| `case connectingToProvider` | Checking authorization with the provider. |
| `case retrievingPlaylist` | Requesting the playlist. |
| `case retrievingTracks` | Paging through the tracklist. |
| `case generatingDocument` | Writing the `.openshare` document. |
| `case preparingTransfer` | Setting up matching. |
| `case searchingCatalog` | Searching the destination catalog. |
| `case matchingTracks` | Scoring search results. |
| `case creatingPlaylist` | Creating the destination playlist. |
| `case addingTracks` | Inserting matched tracks. |
| `case finalizing` | Reconciling and committing. |
| `case finished` | The run has ended. |
| `public var label: String` | The label shown on the progress screen. |

### `OpenShareTransferStatus`

```swift
public enum OpenShareTransferStatus: String, Codable, Hashable, Sendable
```

Where a transfer session is in its life.

| Declaration | Description |
| --- | --- |
| `case pending` | Created, not started. |
| `case running` | A run is active. |
| `case interrupted` | The process ended (or the app was suspended and terminated) while it was running; it can be resumed. |
| `case completed` | Every source track was committed. |
| `case completedWithErrors` | Some tracks were committed; others failed. |
| `case failed` | The transfer failed. |
| `case cancelled` | The user cancelled. |
| `public var isTerminal: Bool` | True for completed, completedWithErrors, failed and cancelled. |

### `OpenShareTransferOutcome`

```swift
public enum OpenShareTransferOutcome: String, Codable, Hashable, Sendable
```

How a finished transfer ended.

| Declaration | Description |
| --- | --- |
| `case completed` | A playlist was created and every source track was committed. |
| `case completedWithErrors` | A playlist was created with some tracks; others failed. |
| `case failed` | No playlist was created, or none of the tracks could be committed. |
| `case cancelled` | The user cancelled the transfer. |

### `OpenShareTransferCounts`

```swift
public struct OpenShareTransferCounts: Codable, Hashable, Sendable
```

Counts derived from the items; always consistent with them.

| Declaration | Description |
| --- | --- |
| `public var total: Int` | Number of queue items. |
| `public var queued: Int` | Items waiting. |
| `public var inProgress: Int` | Items being processed. |
| `public var done: Int` | Items committed. |
| `public var failed: Int` | Items in the Error state. |
| `public init(total: Int = 0, queued: Int = 0, inProgress: Int = 0, done: Int = 0, failed: Int = 0)` | Creates counts from explicit values. |
| `public init(items: [OpenShareTransferItem])` | Counts derived from queue items. |
| `public var processed: Int` | Tracks that reached Done or Error. |
| `public var fraction: Double?` | Fraction processed, or nil while the total is unknown (0 tracks loaded). |

### `OpenShareArtworkSelection`

```swift
public enum OpenShareArtworkSelection: Codable, Hashable, Sendable
```

Which cover the new playlist gets.

| Declaration | Description |
| --- | --- |
| `case source` | The source playlist's cover, where available and permitted. |
| `case custom(fileName: String)` | An image the user picked, stored under this file name in the session's SDK storage. |
| `case none` | No cover. |

### `OpenShareTransferSession`

```swift
public struct OpenShareTransferSession: Codable, Hashable, Sendable, Identifiable
```

The single source of truth for one transfer, persisted as a checkpoint after every change that matters.

| Declaration | Description |
| --- | --- |
| `public package(set) var id: String` | The transfer's identifier. |
| `public package(set) var createdAt: Date` | When the session was created. |
| `public package(set) var updatedAt: Date` | When the session last changed. |
| `public package(set) var status: OpenShareTransferStatus` | Where the session is in its life. |
| `public package(set) var stage: OpenShareTransferStage` | The stage of the operation currently running. |
| `public package(set) var sourceURL: URL?` | The link the user submitted (tracking parameters removed); nil for file imports. |
| `public package(set) var reference: OpenSharePlaylistReference?` | The resolved playlist reference; nil for file transfers. |
| `public package(set) var provider: OpenShareProviderID` | The source provider. |
| `public package(set) var destination: OpenShareDestinationIdentity` | The destination application. |
| `public package(set) var options: OpenShareTransferOptions` | The options the transfer was started with. |
| `public package(set) var customName: String?` | The name the user typed; nil means "use the source playlist's name". |
| `public package(set) var artworkSelection: OpenShareArtworkSelection` | Which cover the new playlist gets. |
| `public package(set) var playlistTitle: String?` | Source playlist metadata, once retrieved. |
| `public package(set) var playlistDescription: String?` | The source playlist's description, once retrieved. |
| `public package(set) var playlistArtwork: OpenShareArtwork?` | The source playlist's artwork, once retrieved. |
| `public package(set) var source: OpenShareSource?` | The source playlist's origin, once retrieved. |
| `public package(set) var documentFileName: String?` | File name of the generated `.openshare` document in SDK storage; nil before generation and after deletion. |
| `public package(set) var items: [OpenShareTransferItem]` | The queue, in source order. |
| `public package(set) var destinationPlaylist: OpenShareDestinationPlaylist?` | The playlist created in the destination, once it exists. |
| `public package(set) var playlistIDsBeforeCreation: [String]?` | Destination playlist ids that existed just before creation was attempted (write-ahead, to recognise an interrupted creation). |
| `public package(set) var attemptedPlaylistName: String?` | The name creation was attempted with. |
| `public package(set) var failureMessage: String?` | Why the transfer as a whole failed, when it did. |
| `public package(set) var activeDuration: TimeInterval` | Seconds actively spent transferring, across resumes. |
| `public package(set) var completedAt: Date?` | When the transfer last reached a terminal state. |
| `public package(set) var completionDelivered: Bool` | Set once the completion callback has been delivered, so it is never delivered twice. |
| `public package(set) var retryCount: Int` | Retries run after the first completion. |
| `public var counts: OpenShareTransferCounts` | Counts derived from `items`. |
| `public var resolvedPlaylistName: String?` | The name the destination playlist has or will get: the user's, else the source's. |
| `public var outcome: OpenShareTransferOutcome?` | The outcome, defined only once the session is terminal. |

### `OpenShareTransferredTrack`

```swift
public struct OpenShareTransferredTrack: Codable, Hashable, Sendable, Identifiable
```

A track that was committed, with what it became in the destination.

| Declaration | Description |
| --- | --- |
| `public var id: String` | `source.id`. |
| `public var source: OpenShareTrack` | The source track. |
| `public var destination: OpenShareCatalogTrack` | The catalog track that was inserted. |
| `public var classification: OpenShareMatchClassification?` | The classification it was matched with. |
| `public init(source: OpenShareTrack, destination: OpenShareCatalogTrack, classification: OpenShareMatchClassification? = nil)` | Creates an `OpenShareTransferredTrack`. |

### `OpenShareFailedTrack`

```swift
public struct OpenShareFailedTrack: Codable, Hashable, Sendable, Identifiable
```

A track that wasn't committed, and why.

| Declaration | Description |
| --- | --- |
| `public var id: String` | `source.id`. |
| `public var source: OpenShareTrack` | The source track. |
| `public var failure: OpenShareTrackFailure` | Why it was not transferred. |
| `public var candidates: [OpenShareMatchCandidate]` | Catalog tracks the matcher found but did not accept, best first. |
| `public init(source: OpenShareTrack, failure: OpenShareTrackFailure, candidates: [OpenShareMatchCandidate] = [])` | Creates an `OpenShareFailedTrack`. |

### `OpenShareTransferResult`

```swift
public struct OpenShareTransferResult: Codable, Hashable, Sendable, Identifiable
```

The final, factual result of a transfer, computed from the persisted session.

| Declaration | Description |
| --- | --- |
| `public var id: String` | `transferID`. |
| `public var transferID: String` | The transfer's identifier. |
| `public var outcome: OpenShareTransferOutcome` | How the transfer ended. |
| `public var destinationPlaylistID: String?` | The created playlist's identifier in the destination; nil when none was created. |
| `public var destinationPlaylistName: String?` | The destination playlist's name. |
| `public var sourceProvider: OpenShareProviderID` | The source provider. |
| `public var sourceURL: URL?` | The submitted link, tracking parameters removed. |
| `public var totalTracks: Int` | Number of source tracks in the queue. |
| `public var transferredTracks: [OpenShareTransferredTrack]` | Tracks committed to the playlist. |
| `public var failedTracks: [OpenShareFailedTrack]` | Tracks that ended in the Error state. |
| `public var skippedTrackCount: Int` | Entries never processed because the transfer was cancelled or failed first. |
| `public var documentURL: URL?` | The generated `.openshare` document, when it was kept. |
| `public var duration: TimeInterval` | Seconds actively spent transferring. |
| `public var completedAt: Date` | When this result was reached. |
| `public var failureMessage: String?` | Why the transfer failed as a whole, when `outcome` is `.failed`. |
| `public var revision: Int` | 0 for the first completion; incremented by each retry or manual-match run after it. |
| `public init(transferID: String, outcome: OpenShareTransferOutcome, destinationPlaylistID: String?, destinationPlaylistName: String?, sourceProvider: OpenShareProviderID, sourceURL: URL?, totalTracks: Int, transferredTracks: [OpenShareTransferredTrack], failedTracks: [OpenShareFailedTrack], skippedTrackCount: Int, documentURL: URL?, duration: TimeInterval, completedAt: Date, failureMessage: String?, revision: Int)` | Creates an `OpenShareTransferResult`. |

### `OpenShareTransferEvent`

```swift
public enum OpenShareTransferEvent: Sendable
```

Live updates from a transfer, in the order they happened.

| Declaration | Description |
| --- | --- |
| `case session(OpenShareTransferSession)` | The session changed as a whole (stage, status, metadata, tracklist loaded, playlist created). |
| `case item(OpenShareTransferItem, counts: OpenShareTransferCounts)` | One queue item changed; `counts` are the totals after the change. |
| `case retrieval(OpenShareRetrievalProgress)` | Tracklist download progress, before the queue exists. |
| `case finished(OpenShareTransferResult)` | The transfer reached a terminal state (first completion or after a retry). |

### `OpenShareStorage`

```swift
public struct OpenShareStorage: Hashable, Sendable
```

Where the SDK keeps its files.

| Declaration | Description |
| --- | --- |
| `public var rootDirectory: URL` | The root directory. |
| `public init(rootDirectory: URL)` | Storage under the given root directory. |
| `public static var applicationSupport: OpenShareStorage` | `Application Support/OpenShare` in the user domain (inside the app's sandbox container on iOS). |
| `public var documentsDirectory: URL` | `<root>/Documents`: generated documents. |
| `public var sessionsDirectory: URL` | `<root>/Sessions`: checkpoints, journals and picked artwork. |
| `public var historyDirectory: URL` | `<root>/History`: history records. |
| `public var temporaryDirectory: URL` | `<root>/Temporary`: working files. |
| `public func prepare() throws` | Creates the directories that don't exist yet. |
| `public func removeTemporaryFiles()` | Deletes everything in `Temporary/`. |

### `OpenShareHistoryEntry`

```swift
public struct OpenShareHistoryEntry: Codable, Hashable, Sendable, Identifiable
```

A finished transfer as listed in history: small, so a long history loads quickly.

| Declaration | Description |
| --- | --- |
| `public var id: String` | The transfer identifier. |
| `public var completedAt: Date` | When the transfer last reached a terminal state. |
| `public var outcome: OpenShareTransferOutcome` | How it ended. |
| `public var sourceProvider: OpenShareProviderID` | The source provider. |
| `public var sourceURL: URL?` | The submitted link, when there was one. |
| `public var playlistName: String?` | The destination playlist's name. |
| `public var destinationPlaylistID: String?` | The created playlist's identifier, if any. |
| `public var totalTracks: Int` | Number of source tracks. |
| `public var transferredTracks: Int` | Number of tracks committed. |
| `public var failedTracks: Int` | Number of tracks that failed. |
| `public var skippedTracks: Int` | Number of tracks never processed. |
| `public var hasDocument: Bool` | True while the generated document is still in SDK storage. |
| `public var failureMessage: String?` | Why the transfer failed as a whole, when it did. |

## Playlist and document models

### `OpenShareDocument`

```swift
public struct OpenShareDocument: Codable, Hashable, Sendable
```

The `.openshare` document.

| Declaration | Description |
| --- | --- |
| `public static let formatName = "OpenShare"` | The value of `format` in every OpenShare document. |
| `public static let currentSchemaVersion = 1` | The schema version this SDK writes. |
| `public static let fileExtension = "openshare"` | The file extension, `openshare`. |
| `public static let typeIdentifier = "org.openshare.playlist"` | Uniform Type Identifier exported for `.openshare` files; conforms to `public.json`. |
| `public static let mimeType = "application/vnd.openshare+json"` | The MIME type, `application/vnd.openshare+json`. |
| `public var format: String` | The format name; always `OpenShare`. |
| `public var schemaVersion: Int` | The schema version of this document. |
| `public var generator: String?` | Name and version of the software that wrote the document, e.g. "OpenShareSDK/1.0". |
| `public var exportedAt: Date` | When the document was written. |
| `public var playlist: OpenSharePlaylist` | The playlist. |
| `public var transfer: OpenShareTransferRecord?` | What happened when this playlist was transferred, when the document records one. |
| `public var integrity: OpenShareIntegrity?` | Checksum of the playlist, to detect accidental corruption. |
| `public init(playlist: OpenSharePlaylist, exportedAt: Date = Date(), generator: String? = OpenShareDocument.defaultGenerator, transfer: OpenShareTransferRecord? = nil, integrity: OpenShareIntegrity? = nil, schemaVersion: Int = OpenShareDocument.currentSchemaVersion)` | Creates an `OpenShareDocument`. |
| `public static let defaultGenerator = "OpenShareSDK/\(OpenShareSDKInfo.version)"` | The generator string this SDK writes, `OpenShareSDK/<version>`. |

### `OpenShareSDKInfo`

```swift
public enum OpenShareSDKInfo
```

SDK version information.

| Declaration | Description |
| --- | --- |
| `public static let version = "1.0.0"` | The SDK version, `1.0.0`. |

### `OpenShareIntegrity`

```swift
public struct OpenShareIntegrity: Codable, Hashable, Sendable
```

A digest of the document's playlist.

| Declaration | Description |
| --- | --- |
| `public var algorithm: String` | Always "sha256" in schema version 1. |
| `public var digest: String` | Lowercase hex digest of the canonical playlist encoding (see `OpenShareDocumentIntegrity`). |
| `public init(algorithm: String = "sha256", digest: String)` | Creates an `OpenShareIntegrity`. |

### `OpenShareTransferRecord`

```swift
public struct OpenShareTransferRecord: Codable, Hashable, Sendable
```

A transfer's outcome as recorded inside a document: where it went and which tracks didn't make it.

| Declaration | Description |
| --- | --- |
| `public var transferID: String` | The transfer's identifier. |
| `public var destination: String` | The destination application's name, e.g. "OpenTune". |
| `public var destinationPlaylistID: String?` | The created playlist's identifier. |
| `public var destinationPlaylistName: String?` | The created playlist's name. |
| `public var completedAt: Date?` | When the transfer reached a terminal state. |
| `public var outcome: String?` | `OpenShareTransferOutcome.rawValue`. |
| `public var transferredTrackIDs: [String]` | `OpenShareTrack.id`s that were committed to the destination playlist. |
| `public var unmatched: [OpenShareUnmatchedRecord]` | Tracks that were not transferred, with reasons. |
| `public init(transferID: String, destination: String, destinationPlaylistID: String? = nil, destinationPlaylistName: String? = nil, completedAt: Date? = nil, outcome: String? = nil, transferredTrackIDs: [String] = [], unmatched: [OpenShareUnmatchedRecord] = [])` | Creates an `OpenShareTransferRecord`. |

### `OpenShareUnmatchedRecord`

```swift
public struct OpenShareUnmatchedRecord: Codable, Hashable, Sendable
```

A track that was not transferred, as recorded in a document.

| Declaration | Description |
| --- | --- |
| `public var trackID: String` | `OpenShareTrack.id` of the track that wasn't transferred. |
| `public var reason: String` | `OpenShareTrackFailure.Reason.rawValue`. |
| `public var message: String?` | The user-facing explanation. |
| `public init(trackID: String, reason: String, message: String? = nil)` | Creates an `OpenShareUnmatchedRecord`. |

### `OpenShareProviderID`

```swift
public struct OpenShareProviderID: RawRepresentable, Codable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible
```

Names a music service or other playlist source, e.g. `.spotify`.

| Declaration | Description |
| --- | --- |
| `public var rawValue: String` | The identifier string. |
| `public init(rawValue: String)` | Creates a value from its raw value. |
| `public init(_ rawValue: String)` | Creates an identifier from a string. |
| `public init(stringLiteral value: String)` | Creates an identifier from a string literal. |
| `public init(from decoder: any Decoder) throws` | Decodes the value from a single-value container (`Decodable`). |
| `public func encode(to encoder: any Encoder) throws` | Encodes the value as a single value (`Encodable`). |
| `public var description: String` | The raw value. |
| `public static let spotify = OpenShareProviderID("spotify")` | Spotify. |
| `public static let appleMusic = OpenShareProviderID("appleMusic")` | Apple Music. |
| `public static let file = OpenShareProviderID("file")` | A playlist read from a file whose origin isn't recorded. |
| `public var displayName: String` | A human-readable name; custom providers fall back to their raw value. |

### `OpenShareJSONValue`

```swift
public enum OpenShareJSONValue: Codable, Hashable, Sendable
```

An arbitrary JSON value, for custom metadata that must survive a round trip.

| Declaration | Description |
| --- | --- |
| `case null` | JSON null. |
| `case bool(Bool)` | A JSON boolean. |
| `case number(Double)` | A JSON number. |
| `case string(String)` | A JSON string. |
| `case array([OpenShareJSONValue])` | A JSON array. |
| `case object([String : OpenShareJSONValue])` | A JSON object. |
| `public init(from decoder: any Decoder) throws` | Decodes the value from a single-value container (`Decodable`). |
| `public func encode(to encoder: any Encoder) throws` | Encodes the value as a single value (`Encodable`). |
| `public var stringValue: String?` | The string, when the value is `.string`. |

### `OpenShareMetadata`

```swift
public typealias OpenShareMetadata = [String: OpenShareJSONValue]
```

Optional, application-defined metadata attached to a playlist or track.

### `OpenShareIdentifier`

```swift
public struct OpenShareIdentifier: Codable, Hashable, Sendable
```

An identifier a provider assigned to a track, album, artist or playlist.

| Declaration | Description |
| --- | --- |
| `public var provider: OpenShareProviderID` | The provider that assigned the identifier. |
| `public var value: String` | The identifier. |
| `public init(provider: OpenShareProviderID, value: String)` | Creates an `OpenShareIdentifier`. |

### `OpenShareArtist`

```swift
public struct OpenShareArtist: Codable, Hashable, Sendable
```

A performing artist.

| Declaration | Description |
| --- | --- |
| `public var name: String` | The artist's name. |
| `public var identifiers: [OpenShareIdentifier]?` | Provider identifiers for the artist. |
| `public init(name: String, identifiers: [OpenShareIdentifier]? = nil)` | Creates an `OpenShareArtist`. |

### `OpenShareAlbum`

```swift
public struct OpenShareAlbum: Codable, Hashable, Sendable
```

An album a track belongs to.

| Declaration | Description |
| --- | --- |
| `public var title: String` | The album title. |
| `public var artists: [OpenShareArtist]?` | Album artists, when they differ from or aren't implied by the track's artists. |
| `public var releaseDate: String?` | "YYYY", "YYYY-MM" or "YYYY-MM-DD", as the source gave it. |
| `public var upc: String?` | The album's Universal Product Code, when the source supplies it. |
| `public var identifiers: [OpenShareIdentifier]?` | Provider identifiers for the album. |
| `public init(title: String, artists: [OpenShareArtist]? = nil, releaseDate: String? = nil, upc: String? = nil, identifiers: [OpenShareIdentifier]? = nil)` | Creates an `OpenShareAlbum`. |

### `OpenShareArtwork`

```swift
public struct OpenShareArtwork: Codable, Hashable, Sendable
```

A reference to cover art.

| Declaration | Description |
| --- | --- |
| `public var url: URL` | The image URL. |
| `public var width: Int?` | Width in pixels, when known. |
| `public var height: Int?` | Height in pixels, when known. |
| `public init(url: URL, width: Int? = nil, height: Int? = nil)` | Creates an `OpenShareArtwork`. |

### `OpenShareSource`

```swift
public struct OpenShareSource: Codable, Hashable, Sendable
```

Where a playlist came from.

| Declaration | Description |
| --- | --- |
| `public var provider: OpenShareProviderID` | The provider the playlist came from. |
| `public var playlistID: String?` | The provider's playlist identifier. |
| `public var url: URL?` | The playlist's link. |
| `public var storefront: String?` | Apple Music storefront ("us", "gb", …) or a comparable region code. |
| `public var ownerName: String?` | The owner's or curator's name. |
| `public init(provider: OpenShareProviderID, playlistID: String? = nil, url: URL? = nil, storefront: String? = nil, ownerName: String? = nil)` | Creates an `OpenShareSource`. |

### `OpenShareRecordingVersion`

```swift
public struct OpenShareRecordingVersion: OptionSet, Codable, Hashable, Sendable
```

Recording variants that must not be swapped for one another when matching.

| Declaration | Description |
| --- | --- |
| `public let rawValue: Int` | The raw value. |
| `public init(rawValue: Int)` | Creates a value from its raw value. |
| `public static let live = OpenShareRecordingVersion(rawValue: 1 << 0)` | A live recording. |
| `public static let remix = OpenShareRecordingVersion(rawValue: 1 << 1)` | A remix. |
| `public static let acoustic = OpenShareRecordingVersion(rawValue: 1 << 2)` | An acoustic version. |
| `public static let instrumental = OpenShareRecordingVersion(rawValue: 1 << 3)` | An instrumental version. |
| `public static let remaster = OpenShareRecordingVersion(rawValue: 1 << 4)` | A remaster. |
| `public static let explicit = OpenShareRecordingVersion(rawValue: 1 << 5)` | The explicit version. |
| `public static let clean = OpenShareRecordingVersion(rawValue: 1 << 6)` | The clean version. |
| `public static let radioEdit = OpenShareRecordingVersion(rawValue: 1 << 7)` | A radio edit. |
| `public static let extended = OpenShareRecordingVersion(rawValue: 1 << 8)` | An extended version. |
| `public static let cover = OpenShareRecordingVersion(rawValue: 1 << 9)` | A cover. |
| `public static let karaoke = OpenShareRecordingVersion(rawValue: 1 << 10)` | A karaoke version. |
| `public static let spedUp = OpenShareRecordingVersion(rawValue: 1 << 11)` | A sped-up version. |
| `public static let slowed = OpenShareRecordingVersion(rawValue: 1 << 12)` | A slowed version. |
| `public static let demo = OpenShareRecordingVersion(rawValue: 1 << 13)` | A demo. |
| `public var names: [String]` | Lowercase names of the set flags, e.g. `["live", "remaster"]`, in a stable order. |

### `OpenShareTrack`

```swift
public struct OpenShareTrack: Codable, Hashable, Sendable, Identifiable
```

One playlist entry.

| Declaration | Description |
| --- | --- |
| `public var id: String` | Stable within its document; unique per playlist entry. |
| `public var title: String` | The track title. |
| `public var artists: [OpenShareArtist]` | Performing artists in the source's order; the first is the primary artist. |
| `public var album: OpenShareAlbum?` | The album, when known. |
| `public var durationMs: Int64?` | Duration in milliseconds. |
| `public var isrc: String?` | International Standard Recording Code, uppercase without separators. |
| `public var sourceID: String?` | The source provider's identifier for this track. |
| `public var sourceURL: URL?` | The track's link at the source. |
| `public var releaseDate: String?` | "YYYY", "YYYY-MM" or "YYYY-MM-DD", as the source gave it. |
| `public var isExplicit: Bool?` | The source's explicit flag. |
| `public var recordingVersion: OpenShareRecordingVersion?` | Version flags the source stated explicitly; nil when unknown (the matcher derives them from the title). |
| `public var discNumber: Int?` | Disc number. |
| `public var trackNumber: Int?` | Track number. |
| `public var artwork: OpenShareArtwork?` | A reference to the track's artwork. |
| `public var position: Int` | 0-based position in the playlist. |
| `public var identifiers: [OpenShareIdentifier]?` | Other providers' identifiers for the same recording. |
| `public var metadata: OpenShareMetadata?` | Application-defined metadata. |
| `public init(id: String = UUID().uuidString, title: String, artists: [OpenShareArtist] = […]` | Creates an `OpenShareTrack`. |
| `public init(from decoder: any Decoder) throws` | Decodes leniently so hand-written and older documents load: a missing `id` gets a fresh one, missing `artists` is empty and a missing `position` is 0 (readers renumber by array order). |
| `public var artistText: String` | Artist names joined for display, e.g. "A, B". |

### `OpenSharePlaylist`

```swift
public struct OpenSharePlaylist: Codable, Hashable, Sendable, Identifiable
```

A playlist with its ordered tracks.

| Declaration | Description |
| --- | --- |
| `public var id: String` | Stable OpenShare identifier (not the provider's; see `source.playlistID`). |
| `public var title: String` | The playlist title. |
| `public var description: String?` | The playlist description. |
| `public var source: OpenShareSource` | Where the playlist came from. |
| `public var artwork: OpenShareArtwork?` | A reference to the cover. |
| `public var createdAt: Date?` | Creation date, when the source reports it. |
| `public var modifiedAt: Date?` | Last modification date, when the source reports it. |
| `public var tracks: [OpenShareTrack]` | Tracks in playlist order; `tracks`i`.position == i`. |
| `public var metadata: OpenShareMetadata?` | Application-defined metadata. |
| `public init(id: String = UUID().uuidString, title: String, description: String? = nil, source: OpenShareSource, artwork: OpenShareArtwork? = nil, createdAt: Date? = nil, modifiedAt: Date? = nil, tracks: [OpenShareTrack] = [], metadata: OpenShareMetadata? = nil)` | Creates an `OpenSharePlaylist`. |
| `public init(from decoder: any Decoder) throws` | Decodes leniently: a missing `id` gets a fresh one and missing `tracks` is an empty playlist. |
| `public func renumbered() -> OpenSharePlaylist` | The same playlist with `position` rewritten to match array order. |

### `OpenSharePlaylistSummary`

```swift
public struct OpenSharePlaylistSummary: Codable, Hashable, Sendable
```

Playlist metadata without tracks, for previews before a transfer starts.

| Declaration | Description |
| --- | --- |
| `public var title: String` | The playlist title. |
| `public var description: String?` | The playlist description. |
| `public var source: OpenShareSource` | Where the playlist came from. |
| `public var artwork: OpenShareArtwork?` | A reference to the cover. |
| `public var trackCount: Int?` | The provider's reported number of entries; nil when it doesn't say. |
| `public init(title: String, description: String? = nil, source: OpenShareSource, artwork: OpenShareArtwork? = nil, trackCount: Int? = nil)` | Creates an `OpenSharePlaylistSummary`. |

## Providers and authorization

### `OpenShareProviderCapabilities`

```swift
public struct OpenShareProviderCapabilities: OptionSet, Codable, Hashable, Sendable
```

What a provider can supply.

| Declaration | Description |
| --- | --- |
| `public let rawValue: Int` | The raw value. |
| `public init(rawValue: Int)` | Creates a value from its raw value. |
| `public static let publicPlaylists = OpenShareProviderCapabilities(rawValue: 1 << 0)` | Reads public playlists. |
| `public static let privatePlaylists = OpenShareProviderCapabilities(rawValue: 1 << 1)` | Reads the signed-in user's private playlists. |
| `public static let albums = OpenShareProviderCapabilities(rawValue: 1 << 2)` | Reads albums. |
| `public static let isrc = OpenShareProviderCapabilities(rawValue: 1 << 3)` | Supplies ISRCs. |
| `public static let artwork = OpenShareProviderCapabilities(rawValue: 1 << 4)` | Supplies artwork references. |
| `public static let descriptions = OpenShareProviderCapabilities(rawValue: 1 << 5)` | Supplies playlist descriptions. |
| `public static let explicitFlags = OpenShareProviderCapabilities(rawValue: 1 << 6)` | Supplies explicit flags. |
| `public static let releaseDates = OpenShareProviderCapabilities(rawValue: 1 << 7)` | Supplies release dates. |
| `public static let summaries = OpenShareProviderCapabilities(rawValue: 1 << 8)` | Metadata (title, artwork, track count) can be fetched without the tracklist, for previews. |
| `public static let shortLinks = OpenShareProviderCapabilities(rawValue: 1 << 9)` | Recognizes short links that must be expanded. |

### `OpenShareAuthorizationRequirement`

```swift
public enum OpenShareAuthorizationRequirement: String, Codable, Hashable, Sendable
```

Whether the user must sign in before a provider can return playlists.

| Declaration | Description |
| --- | --- |
| `case none` | No user sign-in is ever needed. |
| `case required` | Every request needs the user's authorization (e.g. Spotify OAuth, MusicKit permission). |

### `OpenShareAuthorizationStatus`

```swift
public enum OpenShareAuthorizationStatus: Hashable, Sendable
```

A provider's current authorization state.

| Declaration | Description |
| --- | --- |
| `case notRequired` | The provider needs no sign-in. |
| `case authorized(account: String?)` | The user is signed in; `account` is a display name when known. |
| `case notAuthorized` | The user has not signed in yet. |
| `case unavailable(reason: String)` | The provider can't be authorized in this build; the reason is shown to the user. |
| `public var isUsable: Bool` | True for `.notRequired` and `.authorized`. |

### `OpenShareMetadataRetention`

```swift
public enum OpenShareMetadataRetention: String, Codable, Hashable, Sendable
```

How long generated documents holding a provider's metadata may be kept.

| Declaration | Description |
| --- | --- |
| `case allowed` | The generated document may be kept in SDK storage and exported by the user. |
| `case transferOnly` | The document is only a working file: it is deleted when the transfer ends and export isn't offered. |

### `OpenShareURLPattern`

```swift
public struct OpenShareURLPattern: Hashable, Sendable
```

A URL shape a provider recognizes, for documentation and "supported links" UI.

| Declaration | Description |
| --- | --- |
| `public var hosts: [String]` | Lowercase hosts, e.g. `["open.spotify.com"]`. |
| `public var example: String` | An example the user can recognize, e.g. "https://open.spotify.com/playlist/…". |
| `public init(hosts: [String], example: String)` | Creates an `OpenShareURLPattern`. |

### `OpenSharePlaylistReference`

```swift
public struct OpenSharePlaylistReference: Codable, Hashable, Sendable
```

A playlist link, understood: which provider, what kind of collection, and its identifier.

| Declaration | Description |
| --- | --- |
| `public var provider: OpenShareProviderID` | The provider that reads this reference. |
| `public var kind: Kind` | The kind of collection. |
| `public var id: String` | The provider's identifier. |
| `public var storefront: String?` | The storefront or region the link named. |
| `public var canonicalURL: URL?` | The link with tracking parameters removed. |
| `public init(provider: OpenShareProviderID, kind: Kind = .playlist, id: String, storefront: String? = nil, canonicalURL: URL? = nil)` | Creates an `OpenSharePlaylistReference`. |

### `OpenSharePlaylistReference.Kind`

```swift
public enum Kind: String, Codable, Hashable, Sendable
```

The kind of collection a link points to.

| Declaration | Description |
| --- | --- |
| `case playlist` | A catalog or public playlist. |
| `case libraryPlaylist` | A playlist in the signed-in user's own library. |
| `case album` | An album. |

### `OpenShareLinkRecognition`

```swift
public enum OpenShareLinkRecognition: Hashable, Sendable
```

What a provider makes of an input string without touching the network.

| Declaration | Description |
| --- | --- |
| `case notRecognized` | Not this provider's link at all. |
| `case playlist(OpenSharePlaylistReference)` | This provider's playlist link. |
| `case shortLink(URL)` | This provider's short link; it must be expanded (see `OpenSharePlaylistResolver`) before it can be read. |
| `case rejected(OpenShareError)` | This provider's link, but not one that can be transferred (a track, an artist, a radio…). |

### `OpenShareRetrievalProgress`

```swift
public struct OpenShareRetrievalProgress: Hashable, Sendable
```

Progress of a tracklist download, reported from real page loads.

| Declaration | Description |
| --- | --- |
| `public var loadedTracks: Int` | Tracks loaded so far. |
| `public var totalTracks: Int?` | The provider's reported total; nil when it doesn't say. |
| `public init(loadedTracks: Int, totalTracks: Int? = nil)` | Creates an `OpenShareRetrievalProgress`. |

### `OpenShareProvider`

```swift
public protocol OpenShareProvider: Sendable
```

A source of playlists.

| Declaration | Description |
| --- | --- |
| `var id: OpenShareProviderID { get }` | The provider's identifier. |
| `var displayName: String { get }` | The provider's name for the interface. |
| `var capabilities: OpenShareProviderCapabilities { get }` | What the provider can supply. |
| `var urlPatterns: [OpenShareURLPattern] { get }` | The link shapes and hosts the provider recognizes. |
| `var authorizationRequirement: OpenShareAuthorizationRequirement { get }` | Whether the user must sign in. |
| `var metadataRetention: OpenShareMetadataRetention { get }` | How long generated documents holding this provider's metadata may be kept. |
| `var authenticator: (any OpenShareAuthenticationProvider)? { get }` | The object that signs the user in, when `authorizationRequirement` is `.required`. |
| `func recognize(_ input: String) -> OpenShareLinkRecognition` | Classifies `input` syntactically. |
| `func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary` | Title, artwork and track count without the tracklist. |
| `func playlist(for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?) async throws -> OpenSharePlaylist` | The playlist with every accessible track, in order, following pagination to the end. |
| `var displayName: String` | Default implementation: `id.displayName`. |
| `var metadataRetention: OpenShareMetadataRetention` | Default implementation: `.allowed`. |
| `var authenticator: (any OpenShareAuthenticationProvider)?` | Default implementation: nil. |
| `func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary` | Default implementation: throws `OpenShareError.unsupportedFormat`. |
| `func authorizationStatus() async -> OpenShareAuthorizationStatus` | Extension method, not a requirement. The current authorization status, from the authenticator when there is one. |

### `OpenShareAuthorizationContext`

```swift
public protocol OpenShareAuthorizationContext: Sendable
```

Presents a provider's web sign-in.

| Declaration | Description |
| --- | --- |
| `func authenticate(at url: URL, callbackURL: URL) async throws -> URL` | Opens `url` for the user to sign in and returns the callback URL the provider redirected to. |

### `OpenShareAuthenticationProvider`

```swift
public protocol OpenShareAuthenticationProvider: Sendable
```

Signs a user in to a provider and keeps the resulting credentials (in the Keychain on Apple platforms).

| Declaration | Description |
| --- | --- |
| `var provider: OpenShareProviderID { get }` | The provider this authenticator signs in to. |
| `func status() async -> OpenShareAuthorizationStatus` | The current authorization status. |
| `func authorize(using context: any OpenShareAuthorizationContext) async throws` | Runs the sign-in. |
| `func signOut() async` | Forgets the stored credentials. |

### `OpenShareProviderRegistry`

```swift
public final class OpenShareProviderRegistry: @unchecked Sendable
```

The providers an `OpenShareClient` can use.

| Declaration | Description |
| --- | --- |
| `public init(providers: [any OpenShareProvider] = [])` | Creates a registry with these providers. |
| `public func register(_ provider: any OpenShareProvider)` | Adds a provider, replacing one with the same id. |
| `public func unregister(_ id: OpenShareProviderID)` | Removes the provider with this id. |
| `public var providers: [any OpenShareProvider]` | Registered providers in registration order. |
| `public func provider(for id: OpenShareProviderID) -> (any OpenShareProvider)?` | The provider with this id, if registered. |

## Spotify provider

### `SpotifyAuthenticator`

```swift
public actor SpotifyAuthenticator: OpenShareAuthenticationProvider
```

Signs a user in to Spotify (Authorization Code with PKCE, no client secret), keeps the tokens in the credential store, and refreshes the access token when it is about to expire — one refresh at a time, shared by concurrent callers.

| Declaration | Description |
| --- | --- |
| `public nonisolated let provider: OpenShareProviderID = .spotify` | `.spotify`. |
| `public static let manageAccessURLString = SpotifyEndpoints.manageAppsURLString` | Where users remove this app's access to their Spotify account. |
| `public func status() async -> OpenShareAuthorizationStatus` | `.unavailable` when not configured, otherwise signed in or not. |
| `public func authorize(using context: any OpenShareAuthorizationContext) async throws` | Runs the sign-in: opens Spotify's authorization page through `context`, validates the callback (redirect URI and `state`), exchanges the code for tokens and stores them. |
| `public func signOut() async` | Forgets the stored tokens. |

### `OpenShareSpotifyConfiguration`

```swift
public struct OpenShareSpotifyConfiguration: Sendable, Hashable
```

The host application's Spotify settings.

| Declaration | Description |
| --- | --- |
| `public var clientID: String` | The app developer's Spotify client id. |
| `public var redirectURI: URL` | The redirect registered in the Spotify dashboard: a custom scheme (`myapp://spotify-auth`) or an https universal link. |
| `public var scopes: [String]` | OAuth scopes to request. |
| `public static let defaultScopes: [String] = ["playlist-read-private", "playlist-read-collaborative"]` | Read-only playlist access. |
| `public init(clientID: String, redirectURI: URL, scopes: [String] = OpenShareSpotifyConfiguration.defaultScopes)` | Creates an `OpenShareSpotifyConfiguration`. |
| `public var isValid: Bool` | True when sign-in can work: a client id of ASCII letters and digits, and a redirect the app can receive (a custom scheme or https). |

### `SpotifyProvider`

```swift
public final class SpotifyProvider: OpenShareProvider
```

Spotify playlists through the official Web API with Authorization Code + PKCE.

| Declaration | Description |
| --- | --- |
| `public let configuration: OpenShareSpotifyConfiguration` | The settings this provider was created with. |
| `public let spotifyAuthenticator: SpotifyAuthenticator` | The sign-in and token keeper, also available as `authenticator`. |
| `public convenience init(configuration: OpenShareSpotifyConfiguration, credentialStore: any OpenShareCredentialStore = OpenShareCredentialStores.platformDefault(), session: URLSession = .shared)` | `configuration` carries the app developer's own client id and redirect URI; tokens are kept in `credentialStore` (the Keychain by default). |
| `public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary` | GET /v1/playlists/{id}: title, description, largest image, owner and the track count Spotify reports. |
| `public func playlist(for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?) async throws -> OpenSharePlaylist` | The playlist's metadata and every track, following pagination (50 per page) to the end, up to `OpenShareLimits.maxTracksPerPlaylist`. |

Protocol requirements implemented (`OpenShareProvider`): `id`, `capabilities`, `authorizationRequirement`, `urlPatterns`, `authenticator`, `recognize(_:)`.

## Apple Music (`OpenShareCore` helpers)

### `AppleMusicLinkParser`

```swift
public enum AppleMusicLinkParser
```

Apple Music links, read syntactically (nothing is fetched).

| Declaration | Description |
| --- | --- |
| `public static let hosts: [String] = ["music.apple.com", "embed.music.apple.com", "geo.music.apple.com", "itunes.apple.com"]` | Hosts Apple Music links are served from. |
| `public static let urlPatterns: [OpenShareURLPattern] = […]` | Link shapes for "supported links" UI. |
| `public static func recognize(_ input: String) -> OpenShareLinkRecognition` | Classifies `input`: an Apple Music playlist, library playlist or album; a rejected Apple Music link; or not Apple Music at all. |
| `public static func isCatalogPlaylistID(_ text: String) -> Bool` | "pl." followed by 1–64 of [A-Za-z0-9-] (public user playlists are "pl.u-…"). |
| `public static func isLibraryPlaylistID(_ text: String) -> Bool` | "p." followed by 1–64 of [A-Za-z0-9-]: a playlist in someone's own library. |
| `public static func isNumericID(_ text: String) -> Bool` | 1–20 decimal digits: a catalog album or song id. |

### `AppleMusicContentRating`

```swift
public enum AppleMusicContentRating: String, Codable, Hashable, Sendable
```

Apple Music's content advisory for a song or music video.

| Declaration | Description |
| --- | --- |
| `case clean` | Marked clean. |
| `case explicit` | Marked explicit. |

### `AppleMusicTrackRecord`

```swift
public struct AppleMusicTrackRecord: Sendable, Hashable
```

One playlist or album track as MusicKit reported it: a MusicKit-independent mirror, so the mapping into `OpenShareTrack` can be tested without MusicKit (and on Linux).

| Declaration | Description |
| --- | --- |
| `public var id: String` | The MusicKit item id: a catalog id ("1440857781") or a library id ("i.ABCD…"). |
| `public var title: String` | The track title. |
| `public var artistName: String` | The combined artist credit, e.g. "A, B & C". |
| `public var albumTitle: String?` | The album title. |
| `public var durationSeconds: Double?` | Duration in seconds. |
| `public var isrc: String?` | The ISRC as MusicKit reported it. |
| `public var releaseDate: Date?` | The release date. |
| `public var contentRating: AppleMusicContentRating?` | The content advisory. |
| `public var url: URL?` | The track's web URL. |
| `public var discNumber: Int?` | Disc number. |
| `public var trackNumber: Int?` | Track number. |
| `public var artwork: OpenShareArtwork?` | Artwork reference. |
| `public var catalogID: String?` | The catalog id of a library item, when MusicKit exposed one. |
| `public init(id: String, title: String, artistName: String, albumTitle: String? = nil, durationSeconds: Double? = nil, isrc: String? = nil, releaseDate: Date? = nil, contentRating: AppleMusicContentRating? = nil, url: URL? = nil, discNumber: Int? = nil, trackNumber: Int? = nil, artwork: OpenShareArtwork? = nil, catalogID: String? = nil)` | Creates an `AppleMusicTrackRecord`. |
| `public var resolvedCatalogID: String?` | The Apple Music catalog id. |

### `AppleMusicNormalizer`

```swift
public enum AppleMusicNormalizer
```

The rules that turn Apple Music metadata into OpenShare models.

| Declaration | Description |
| --- | --- |
| `public static let libraryIDKey = "appleMusicLibraryID"` | `OpenShareTrack.metadata` key holding a personal-library id, which only means something on that account. |
| `public static func isCatalogID(_ id: String) -> Bool` | Catalog ids are decimal numbers; library ids look like "i.…", "l.…" or "p.…". |
| `public static func track(_ record: AppleMusicTrackRecord, position: Int) -> OpenShareTrack` | The `OpenShareTrack` for `record` at 0-based `position`. |
| `public static func tracks(_ records: [AppleMusicTrackRecord]) -> [OpenShareTrack]` | Tracks for `records` in order, positions 0…, capped at `OpenShareLimits.maxTracksPerPlaylist`. |
| `public static func splitArtistName(_ raw: String) -> [String]` | Apple Music's combined artist credit as separate artists. |
| `public static func formatReleaseDate(_ date: Date) -> String` | "2011-01-21": the day in UTC, which is how Apple Music publishes release dates. |
| `public static func normalizedISRC(_ raw: String?) -> String?` | "us-rc1-76-07839" → "USRC17607839"; nil unless it is 12 alphanumerics in ISRC shape. |
| `public static func nonEmpty(_ text: String?) -> String?` | Trimmed text, or nil when nothing is left. |

## Apple Music provider (`OpenShareApple` module)

### `MusicKitAuthenticator`

```swift
public struct MusicKitAuthenticator: OpenShareAuthenticationProvider
```

Apple Music access through MusicKit's permission prompt.

| Declaration | Description |
| --- | --- |
| `public let provider: OpenShareProviderID = .appleMusic` | `.appleMusic`. |
| `public init()` | Creates the authenticator. |
| `public func status() async -> OpenShareAuthorizationStatus` | Maps `MusicAuthorization.currentStatus` to an authorization status. |
| `public func authorize(using context: any OpenShareAuthorizationContext) async throws` | Shows the system's Apple Music permission prompt; `context` isn't used. |
| `public func signOut() async` | Does nothing: MusicKit permission is managed by the user in Settings, not by the app. |

### `AppleMusicProvider`

```swift
public struct AppleMusicProvider: OpenShareProvider
```

Apple Music playlists and albums through MusicKit: catalog playlists (`pl.…`), catalog albums, and playlists in the signed-in user's own library (`p.…`, iOS 16 / macOS 14 and later).

| Declaration | Description |
| --- | --- |
| `public static let musicKitServiceReason = "Apple Music lookups need the MusicKit App Service enabled for this app's bundle identifier."` | Shown when MusicKit can't get a developer token for this app. |
| `public init()` | Creates the provider. |
| `public func summary(for reference: OpenSharePlaylistReference) async throws -> OpenSharePlaylistSummary` | Title, description, artwork and curator without the tracklist. |
| `public func playlist(for reference: OpenSharePlaylistReference, progress: (@Sendable (OpenShareRetrievalProgress) -> Void)?) async throws -> OpenSharePlaylist` | The playlist or album with every track MusicKit returns, in order, loading batch after batch up to `OpenShareLimits.maxTracksPerPlaylist`. |

Protocol requirements implemented (`OpenShareProvider`): `id`, `capabilities`, `urlPatterns`, `authorizationRequirement`, `authenticator`, `recognize(_:)`.

## Link resolution

### `OpenShareLinkDetection`

```swift
public enum OpenShareLinkDetection: Hashable, Sendable
```

What the SDK makes of a pasted string, without I/O.

| Declaration | Description |
| --- | --- |
| `case empty` | Nothing but whitespace. |
| `case playlist(OpenSharePlaylistReference)` | A playlist link; `reference.provider` says which provider reads it. |
| `case shortLink(provider: OpenShareProviderID, url: URL)` | A provider's short link, which `OpenSharePlaylistResolver.resolve` must expand first. |
| `case invalid(OpenShareError)` | Not usable: `.invalidURL`, `.unsupportedProvider(host:)` or `.notAPlaylist(reason:)`. |

### `OpenSharePlaylistResolver`

```swift
public struct OpenSharePlaylistResolver: Sendable
```

Turns pasted text into an `OpenSharePlaylistReference` using the registered providers.

| Declaration | Description |
| --- | --- |
| `public init(registry: OpenShareProviderRegistry, session: URLSession? = nil)` | `session` nil uses an ephemeral session without cookies or cache and with 15-second timeouts. |
| `public func detect(_ input: String) -> OpenShareLinkDetection` | Classifies `input` without I/O. |
| `public func resolve(_ input: String) async throws -> OpenSharePlaylistReference` | `detect`, plus safe expansion of short links. |
| `public static func strippingTracking(_ url: URL) -> URL` | `url` without tracking parameters (`si`, `utm_*`, `feature`, `itsct`, …) and without its fragment. |
| `public var supportedProvidersDescription: String` | The registered providers as a phrase for UI, e.g. "Spotify and Apple Music playlist links". |

## Serialization, conversion and validation

### `OpenShareFileFormat`

```swift
public struct OpenShareFileFormat: RawRepresentable, Codable, Hashable, Sendable, CustomStringConvertible
```

A playlist file format.

| Declaration | Description |
| --- | --- |
| `public var rawValue: String` | The raw value. |
| `public init(rawValue: String)` | Creates a value from its raw value. |
| `public var description: String` | The raw value. |
| `public init(from decoder: any Decoder) throws` | Decodes the value from a single-value container (`Decodable`). |
| `public func encode(to encoder: any Encoder) throws` | Encodes the value as a single value (`Encodable`). |
| `public static let openShare = OpenShareFileFormat(rawValue: "openshare")` | The native `.openshare` document (versioned JSON). |
| `public static let json = OpenShareFileFormat(rawValue: "json")` | A plain JSON playlist (title + tracks) for other tools. |
| `public static let csv = OpenShareFileFormat(rawValue: "csv")` | CSV / TSV. |
| `public static let xml = OpenShareFileFormat(rawValue: "xml")` | OpenShare's own XML playlist vocabulary. |
| `public static let propertyListXML = OpenShareFileFormat(rawValue: "plist")` | An `OpenShareDocument` as an XML property list. |
| `public static let propertyListBinary = OpenShareFileFormat(rawValue: "bplist")` | An `OpenShareDocument` as a binary property list. |
| `public static let m3u = OpenShareFileFormat(rawValue: "m3u")` | M3U. |
| `public static let m3u8 = OpenShareFileFormat(rawValue: "m3u8")` | M3U8. |
| `public static let pls = OpenShareFileFormat(rawValue: "pls")` | PLS. |
| `public static let xspf = OpenShareFileFormat(rawValue: "xspf")` | XSPF. |
| `public static let plainText = OpenShareFileFormat(rawValue: "txt")` | Plain text, one track per line. |
| `public static let appleMusicXML = OpenShareFileFormat(rawValue: "applemusicxml")` | The Music app's "Export Playlist… › XML" / iTunes Library XML. |
| `static let spotifyExport = OpenShareFileFormat(rawValue: "spotifyexport")` | Spotify's "Download your data" account export (`Playlist1.json`, `YourLibrary.json`). Declared in a `public extension`. |

### `OpenShareField`

```swift
public enum OpenShareField: String, Codable, Hashable, Sendable, CaseIterable
```

A track or playlist field, for metadata-loss reporting.

| Declaration | Description |
| --- | --- |
| `case playlistArtwork` | The playlist's artwork reference. |
| `case playlistDates` | The playlist's creation and modification dates. |
| `case playlistDescription` | The playlist's description. |
| `case playlistMetadata` | The playlist's free-form metadata. |
| `case playlistSource` | The playlist's source (provider, id, URL, storefront, owner). |
| `case playlistTitle` | The playlist's title. |
| `case trackAlbum` | Track albums. |
| `case trackArtists` | Track artists. |
| `case trackDuration` | Track durations. |
| `case trackISRC` | Track ISRCs. |
| `case trackSourceID` | The source provider's track identifiers. |
| `case trackSourceURL` | Track source URLs. |
| `case trackTitle` | Track titles. |
| `case trackArtwork` | Track artwork references. |
| `case trackDiscNumber` | Disc numbers. |
| `case trackExplicit` | Explicit flags. |
| `case trackNumber` | Track numbers. |
| `case trackRecordingVersion` | Recording-version flags. |
| `case trackReleaseDate` | Track release dates. |
| `case trackIdentifiers` | Other providers' track identifiers. |
| `case trackMetadata` | Free-form track metadata. |
| `case transferRecord` | The document's transfer record. |

### `OpenShareMetadataLossReport`

```swift
public struct OpenShareMetadataLossReport: Codable, Hashable, Sendable
```

What a format can't carry for a particular document.

| Declaration | Description |
| --- | --- |
| `public var format: OpenShareFileFormat` | The target format. |
| `public var lostFields: [OpenShareField]` | Fields the document actually uses that `format` can't represent. |
| `public var omittedTrackCount: Int` | Tracks left out entirely (e.g. M3U entries need a media URL; tracks without one are skipped). |
| `public var notes: [String]` | Plain-language notes, e.g. "M3U stores only a title, an artist and a duration per entry." |
| `public init(format: OpenShareFileFormat, lostFields: [OpenShareField] = [], omittedTrackCount: Int = 0, notes: [String] = [])` | Creates an `OpenShareMetadataLossReport`. |
| `public var isLossless: Bool` | True when no field is lost and no track is omitted. |

### `OpenShareEncodedFile`

```swift
public struct OpenShareEncodedFile: Hashable, Sendable
```

An encoded playlist file, in memory.

| Declaration | Description |
| --- | --- |
| `public var data: Data` | The encoded bytes. |
| `public var format: OpenShareFileFormat` | The format the data is in. |
| `public var suggestedFilename: String` | A safe file name with the format's extension, derived from the playlist title. |
| `public var lossReport: OpenShareMetadataLossReport` | What the format could not carry for this document. |
| `public init(data: Data, format: OpenShareFileFormat, suggestedFilename: String, lossReport: OpenShareMetadataLossReport)` | Creates an `OpenShareEncodedFile`. |

### `OpenShareDecodedFile`

```swift
public struct OpenShareDecodedFile: Hashable, Sendable
```

The playlists read from a file.

| Declaration | Description |
| --- | --- |
| `public var format: OpenShareFileFormat` | The format the file was read as. |
| `public var documents: [OpenShareDocument]` | One document per playlist in the file; most formats hold exactly one. |
| `public var warnings: [String]` | Non-fatal problems, e.g. "Skipped 3 rows without a title (lines 14, 20, 31)". |
| `public init(format: OpenShareFileFormat, documents: [OpenShareDocument], warnings: [String] = [])` | Creates an `OpenShareDecodedFile`. |

### `OpenShareEncodingOptions`

```swift
public struct OpenShareEncodingOptions: Hashable, Sendable
```

Options for encoders that have choices.

| Declaration | Description |
| --- | --- |
| `public var csvDelimiter: Character` | CSV field delimiter. |
| `public var prettyPrinted: Bool` | Pretty-print JSON / XML output. |
| `public var includesIntegrity: Bool` | Add an integrity digest to `.openshare` output. |
| `public init(csvDelimiter: Character = ",", prettyPrinted: Bool = true, includesIntegrity: Bool = true)` | Creates an `OpenShareEncodingOptions`. |
| `` public static let `default` = OpenShareEncodingOptions() `` | Comma delimiter, pretty-printed, with an integrity digest. |

### `OpenShareDecodingOptions`

```swift
public struct OpenShareDecodingOptions: Hashable, Sendable
```

Options for decoders that have choices.

| Declaration | Description |
| --- | --- |
| `public var csvDelimiter: Character?` | CSV field delimiter; nil detects it (comma, semicolon, tab or pipe). |
| `public var requiresValidIntegrity: Bool` | Reject `.openshare` documents whose integrity digest doesn't match (otherwise it's a warning). |
| `public init(csvDelimiter: Character? = nil, requiresValidIntegrity: Bool = false)` | Creates an `OpenShareDecodingOptions`. |
| `` public static let `default` = OpenShareDecodingOptions() `` | Delimiter detection on; integrity mismatches are warnings. |

### `OpenShareFormatCodec`

```swift
public protocol OpenShareFormatCodec: Sendable
```

Reads and/or writes one playlist file format.

| Declaration | Description |
| --- | --- |
| `var format: OpenShareFileFormat { get }` | The format this codec handles. |
| `var displayName: String { get }` | A name for menus and messages. |
| `var fileExtensions: [String] { get }` | Lowercase extensions without the dot; the first is used when writing. |
| `var mimeType: String { get }` | The format's MIME type. |
| `var typeIdentifier: String { get }` | Uniform Type Identifier for document pickers and sharing. |
| `var canEncode: Bool { get }` | Whether the format can be written. |
| `var canDecode: Bool { get }` | Whether the format can be read. |
| `var supportedFields: Set<OpenShareField> { get }` | Fields this format can represent; anything else a document uses is reported as lost. |
| `func detectionScore(data: Data, filename: String?) -> Int` | 0 (not this format) … 100 (certainly this format), from the content and optional file name. |
| `func decode(_ data: Data, filename: String?, options: OpenShareDecodingOptions) throws -> OpenShareDecodedFile` | Decodes every playlist in the data. |
| `func encode(_ document: OpenShareDocument, options: OpenShareEncodingOptions) throws -> (data: Data, omittedTrackCount: Int, notes: [String])` | Encodes one document. |

### `OpenShareLossPreviewingCodec`

```swift
public protocol OpenShareLossPreviewingCodec: OpenShareFormatCodec
```

A codec that can say what it would leave out for a document without encoding it.

| Declaration | Description |
| --- | --- |
| `func lossPreview(for document: OpenShareDocument) -> (omittedTrackCount: Int, notes: [String])` | Tracks the format can't hold at all, and plain-language notes about partial loss. |

### `OpenShareSerialization`

```swift
public enum OpenShareSerialization
```

Routes to codecs, detects formats, reports loss.

| Declaration | Description |
| --- | --- |
| `public static let builtInCodecs: [any OpenShareFormatCodec] = […]` | The codecs that ship with the SDK, in detection tie-break order. |
| `public static var codecs: [any OpenShareFormatCodec]` | Built-in codecs + registered custom ones (custom registrations with the same format replace built-ins). |
| `public static func register(_ codec: any OpenShareFormatCodec)` | Adds a codec, replacing any codec (built-in or custom) for the same format. |
| `public static func unregister(_ format: OpenShareFileFormat)` | Removes a custom codec; a built-in codec for the format becomes active again. |
| `public static func codec(for format: OpenShareFileFormat) -> (any OpenShareFormatCodec)?` | The codec handling `format`, if any. |
| `public static var encodableFormats: [OpenShareFileFormat]` | Formats that can be written. |
| `public static var decodableFormats: [OpenShareFileFormat]` | Formats that can be read. |
| `public static func detectFormat(data: Data, filename: String?) -> OpenShareFileFormat?` | Extension first (when unambiguous and content agrees), then content scoring. nil when nothing recognises it. |
| `public static func format(forFileExtension ext: String) -> OpenShareFileFormat?` | The first format registered for a file extension ("m3u8", ".csv", "JSON"); nil when none uses it. |
| `public static func decode(_ data: Data, filename: String? = nil, format: OpenShareFileFormat? = nil, options: OpenShareDecodingOptions = .default) throws -> OpenShareDecodedFile` | Decodes; format nil => detect. |
| `public static func encode(_ document: OpenShareDocument, format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default) throws -> OpenShareEncodedFile` | Encodes one document. |
| `public static func lossReport(for document: OpenShareDocument, format: OpenShareFileFormat) -> OpenShareMetadataLossReport` | What `format` would drop for this specific document, without encoding (conversion preview). |
| `public static func fieldsUsed(by document: OpenShareDocument) -> Set<OpenShareField>` | The fields a document actually carries a value for. |
| `public static func safeFilename(for title: String, format: OpenShareFileFormat) -> String` | A file name safe on every platform: no path separators, control chars, leading dots, reserved names; length-capped; falls back to "Playlist". |

### `OpenShareConversionResult`

```swift
public struct OpenShareConversionResult: Sendable, Hashable
```

The outcome of converting one input file.

| Declaration | Description |
| --- | --- |
| `public var source: URL` | The input file. |
| `public var outputs: [URL]` | The files written, one per playlist in the input. |
| `public var lossReports: [OpenShareMetadataLossReport]` | What each output couldn't preserve, in the order of `outputs`. |
| `public var warnings: [String]` | Non-fatal problems reported while reading the input. |
| `public var error: OpenShareError?` | Why the file wasn't (fully) converted; nil on success. |
| `public init(source: URL, outputs: [URL] = [], lossReports: [OpenShareMetadataLossReport] = [], warnings: [String] = [], error: OpenShareError? = nil)` | Creates a result. |

### `OpenShareConverter`

```swift
public enum OpenShareConverter
```

Batch conversion between playlist file formats.

| Declaration | Description |
| --- | --- |
| `public static func convert(_ document: OpenShareDocument, to format: OpenShareFileFormat, options: OpenShareEncodingOptions = .default) throws -> OpenShareEncodedFile` | Converts one in-memory document. |
| `public static func convert(files: [URL], to format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default) async -> [OpenShareConversionResult]` | Converts files (each possibly holding several playlists => several outputs) into `directory`; one failing file doesn't stop the rest. |
| `public static func export(_ documents: [OpenShareDocument], format: OpenShareFileFormat, directory: URL, options: OpenShareEncodingOptions = .default) throws -> [URL]` | Exports several documents as separate files into `directory`. |

### `OpenShareFileIO`

```swift
public enum OpenShareFileIO
```

File I/O with limits and path-traversal protection.

| Declaration | Description |
| --- | --- |
| `public static func read(_ url: URL) throws -> Data` | Reads at most `OpenShareLimits.maxFileBytes`; throws `.fileTooLarge` otherwise. |
| `public static func write(_ file: OpenShareEncodedFile, toDirectory directory: URL, filename: String? = nil) throws -> URL` | Writes atomically into `directory` (created if needed) under a unique safe name; the result is guaranteed to be inside `directory`. |

### `OpenShareDocumentIntegrity`

```swift
public enum OpenShareDocumentIntegrity
```

The integrity checksum of a document's playlist.

| Declaration | Description |
| --- | --- |
| `public static let algorithm = "sha256"` | The algorithm name written to `OpenShareIntegrity.algorithm`. |
| `public static func canonicalData(for playlist: OpenSharePlaylist) -> Data` | The canonical bytes the digest covers. |
| `public static func digest(for playlist: OpenSharePlaylist) -> OpenShareIntegrity` | SHA-256 over a canonical encoding of the playlist (JSONEncoder with .sortedKeys, ISO-8601 dates, no pretty printing). |
| `public static func verify(_ document: OpenShareDocument) -> Bool` | True when the document has no integrity record or its digest matches the playlist. |

### `OpenShareDocumentMigrator`

```swift
public enum OpenShareDocumentMigrator
```

Schema migration for `.openshare` JSON.

| Declaration | Description |
| --- | --- |
| `public typealias Migration = @Sendable (inout [String: Any]) throws -> Void` | Upgrades a raw document object from one schema version to the next. |
| `public static let supportedVersions: ClosedRange<Int> = 1...OpenShareDocument.currentSchemaVersion` | Schema versions this SDK writes or fully understands. |
| `public static let oldestMigratableVersion = 0` | The oldest shape that can still be migrated: the pre-release "version 0" document. |
| `public static let migrations: [Int: Migration] = [0: migrateVersion0]` | The migration table. |
| `public static func decode(_ data: Data) throws -> (document: OpenShareDocument, warnings: [String])` | Parses `.openshare` bytes, applies migrations step by step up to the current version and decodes. |
| `public static func schemaVersion(of object: [String: Any]) throws -> Int` | The version a raw document declares. |
| `public static func migrate(_ object: inout [String: Any], from version: Int, to target: Int = OpenShareDocument.currentSchemaVersion, using table: [Int: Migration] = OpenShareDocumentMigrator.migrations) throws` | Applies `table`'s migrations in order from `version` up to `target`. |

### `OpenShareValidationIssue`

```swift
public struct OpenShareValidationIssue: Sendable, Hashable, Codable
```

One problem found in a document.

| Declaration | Description |
| --- | --- |
| `public var severity: Severity` | Whether the problem makes the document invalid. |
| `public var message: String` | A plain-language description; never contains the document's values for credential keys. |
| `public var path: String?` | Where the problem is, e.g. "playlist.tracks[3].title". |
| `public init(severity: Severity, message: String, path: String? = nil)` | Creates an issue. |

### `OpenShareValidationIssue.Severity`

```swift
public enum Severity: String, Sendable, Codable
```

Errors make a document invalid; warnings don't.

| Declaration | Description |
| --- | --- |
| `case error` | Makes the document invalid. |
| `case warning` | Does not make the document invalid. |

### `OpenShareValidationReport`

```swift
public struct OpenShareValidationReport: Sendable, Hashable
```

Everything the validator found.

| Declaration | Description |
| --- | --- |
| `public var issues: [OpenShareValidationIssue]` | Every issue, errors and warnings, in document order. |
| `public init(issues: [OpenShareValidationIssue] = [])` | Creates a report. |
| `public var isValid: Bool` | True when there are no errors (warnings are allowed). |
| `public var errors: [OpenShareValidationIssue]` | The issues that make the document invalid. |
| `public var warnings: [OpenShareValidationIssue]` | The issues that don't. |

### `OpenShareDocumentValidator`

```swift
public enum OpenShareDocumentValidator
```

Checks a document against the OpenShare schema rules: format name and version, titles, unique track ids, positions, durations, ISRC shape, http(s)-only URLs, no credentials in metadata, and the integrity digest.

| Declaration | Description |
| --- | --- |
| `public static let maxReportedIssues = 200` | At most this many issues are listed; a final warning says when more were left out. |
| `public static let credentialKeys: Set<String> = […]` | Metadata keys that hold credentials, compared without case, "_" or "-". |
| `public static func validate(_ document: OpenShareDocument) -> OpenShareValidationReport` | Validates a document. |
| `public static func requireValid(_ document: OpenShareDocument) throws` | Throws `OpenShareError.validationFailed(messages)` when there are errors. |
| `public static func validate(data: Data) -> OpenShareValidationReport` | Validates raw bytes of an `.openshare` file (parses, migrates, validates). |
| `public static func isCredentialKey(_ key: String) -> Bool` | True when a metadata key names a credential ("token", "client_secret", "Authorization", "spotifyAccessToken"…). |
| `public static func credentialIssues(in document: OpenShareDocument) -> [OpenShareValidationIssue]` | Errors for credential-looking metadata keys anywhere in the document; empty when there are none. |

## Format codecs

### `OpenShareAppleMusicXMLCodec`

```swift
public struct OpenShareAppleMusicXMLCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

The Music app's "File › Library › Export Playlist… (XML)" / "Export Library…" and iTunes Library XML files: a property list with a "Tracks" dictionary keyed by Track ID and a "Playlists" array whose "Playlist Items" reference tracks by Track ID in playlist order.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenShareCSVCodec`

```swift
public struct OpenShareCSVCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

CSV / TSV playlists (RFC 4180): quoted fields, doubled quotes, line breaks inside quoted cells, CRLF or LF records, an optional UTF-8 byte-order mark.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |
| `public static let header = […]` | The header row this codec writes. |
| `public static let artistSeparator = "; "` | The separator between artists inside the Artists cell. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenShareJSONDocumentCodec`

```swift
public struct OpenShareJSONDocumentCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

The native `.openshare` document.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `decode(_:filename:options:)`, `encode(_:options:)`, `lossPreview(for:)`.

### `OpenShareM3UCodec`

```swift
public struct OpenShareM3UCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

M3U and M3U8 playlists (extended M3U).

| Declaration | Description |
| --- | --- |
| `public var utf8Variant: Bool` | True for `.m3u8`. |
| `public init(utf8Variant: Bool)` | Creates the `.m3u` or the `.m3u8` codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenSharePLSCodec`

```swift
public struct OpenSharePLSCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

PLS playlists: an INI file with a ``playlist`` section of `FileN=`, `TitleN=` and `LengthN=` (seconds, -1 for unknown) keys, ordered by N.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenSharePlainTextCodec`

```swift
public struct OpenSharePlainTextCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

Plain-text track lists, one track per line.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `decode(_:filename:options:)`, `encode(_:options:)`, `lossPreview(for:)`.

### `OpenSharePropertyListCodec`

```swift
public struct OpenSharePropertyListCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

An `OpenShareDocument` as a property list (XML or binary) via `PropertyListEncoder`.

| Declaration | Description |
| --- | --- |
| `public var binary: Bool` | True for the binary ("bplist00") variant. |
| `public init(binary: Bool)` | Creates the XML or the binary property-list codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `decode(_:filename:options:)`, `encode(_:options:)`, `lossPreview(for:)`.

### `OpenShareSpotifyExportCodec`

```swift
public struct OpenShareSpotifyExportCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

Spotify's official "Download your data" account export, as the JSON files inside it.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |
| `public static let likedSongsTitle = "Liked Songs"` | The title given to the saved-tracks list of `YourLibrary.json`. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenShareStandardJSONCodec`

```swift
public struct OpenShareStandardJSONCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

"Standard JSON": a simple, tool-friendly playlist shape. { "name": …, "description": …, "source".

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenShareXMLCodec`

```swift
public struct OpenShareXMLCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

OpenShare's own XML vocabulary: <openshare schemaVersion="1" generator="…" exportedAt="…"> <playlist id="…" title="…"> <description>…</description> <source provider="…" playlistID="…" url="…" storefront="…" ownerName="…"/> <artwork url="…" width="…" height="…"/> <createdAt>…</createdAt> <modifiedAt>…</modifiedAt> <tracks> <track id="…" position="0"> <title>…</title> <artists><artist>…</artist></artists> <album releaseDate="…" upc="…">…</album> <durationMs/> <isrc/> <sourceID/> <sourceURL/> <releaseDate/> <explicit/> <recordingVersion>live remaster</recordingVersion> <discNumber/> <trackNumber/> <artwork url="…"/> <identifiers><identifier provider="…">…</identifier></identifiers> </track> </tracks> </playlist> </openshare> It carries everything except free-form metadata, the transfer record, and identifiers of artists and albums.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

### `OpenShareXSPFCodec`

```swift
public struct OpenShareXSPFCodec: OpenShareFormatCodec, OpenShareLossPreviewingCodec
```

XSPF ("spiff") playlists.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates the codec. |

Protocol requirements implemented (`OpenShareFormatCodec`, `OpenShareLossPreviewingCodec`): `format`, `displayName`, `fileExtensions`, `mimeType`, `typeIdentifier`, `canEncode`, `canDecode`, `supportedFields`, `detectionScore(data:filename:)`, `encode(_:options:)`, `lossPreview(for:)`, `decode(_:filename:options:)`.

## Networking and retry

### `OpenShareHTTPClient`

```swift
public actor OpenShareHTTPClient
```

HTTPS client with timeouts, bounded concurrency, retry with backoff and `Retry-After` handling.

| Declaration | Description |
| --- | --- |
| `public typealias Sleeper = @Sendable (TimeInterval) async throws -> Void` | Waits the given number of seconds; injected so tests don't really wait. |
| `public static let maxRequestTimeout: TimeInterval = 30` | Longest any single request may take, in seconds. |
| `public init(session: URLSession = .shared, retry: OpenShareRetryPolicy = .default, maxConcurrentRequests: Int = 2, sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64(max(0, $0) * 1_000_000_000)) })` | Creates an `OpenShareHTTPClient`. |
| `public func send(_ request: URLRequest, allowedHosts: Set<String>) async throws -> (data: Data, response: HTTPURLResponse)` | Sends `request`, which must be https to a host in `allowedHosts` (default port, no credentials in the URL). 408, 429, 5xx and transient connection errors are retried per the policy. |
| `public func fetch(_ url: URL, maxBytes: Int) async throws -> Data` | Downloads a small public resource such as playlist artwork. |

### `OpenShareRetryPolicy`

```swift
public struct OpenShareRetryPolicy: Sendable, Hashable
```

When a failed request is worth repeating, and how long to wait first: exponential backoff with jitter, capped, and a service's `Retry-After` (`OpenShareError.rateLimited(retryAfterSeconds:)`) honoured when it asks for a wait of at most `maxRetryAfter`.

| Declaration | Description |
| --- | --- |
| `public var maxRetries: Int` | Most retries after the first attempt; 0 never retries. |
| `public var baseDelay: TimeInterval` | Wait before the first retry; doubles with each further one. |
| `public var maxDelay: TimeInterval` | Longest backoff wait. |
| `public var jitter: Double` | Fraction of each backoff delay randomised, 0...1, so many clients don't retry in lockstep. |
| `public var maxRetryAfter: TimeInterval` | A `Retry-After` longer than this isn't waited out; the error goes to the caller instead. |
| `public init(maxRetries: Int = 3, baseDelay: TimeInterval = 0.5, maxDelay: TimeInterval = 8, jitter: Double = 0.2, maxRetryAfter: TimeInterval = 30)` | A policy; `jitter` is clamped to 0...1. |
| `` public static let `default` = OpenShareRetryPolicy() `` | Three retries, 0.5 s doubling up to 8 s, 20 % jitter, `Retry-After` up to 30 s. |
| `public static let none = OpenShareRetryPolicy(maxRetries: 0)` | Never retries. |
| `public func delay(forAttempt attempt: Int, retryAfter: TimeInterval? = nil, random: Double = .random(in: 0...1)) -> TimeInterval?` | The wait before retry number `attempt` (1-based), or nil for "give up". |
| `public func isRetryable(_ error: any Error) -> Bool` | Whether `error` usually passes on its own. |
| `public func isRetryable(status: Int) -> Bool` | HTTP statuses worth retrying: 408, 429 and 5xx. |
| `public static func parseRetryAfter(_ value: String?, now: Date = Date()) -> TimeInterval?` | Seconds from a `Retry-After` header value: delta-seconds or an HTTP date relative to `now`. |

## Security

### `OpenShareCredentialStore`

```swift
public protocol OpenShareCredentialStore: Sendable
```

Where provider credentials (OAuth tokens) are kept.

| Declaration | Description |
| --- | --- |
| `func data(forKey key: String) throws -> Data?` | The bytes stored under `key`, or nil when there are none. |
| `func setData(_ data: Data?, forKey key: String) throws` | Stores `data` under `key`, replacing what was there; nil removes the entry. |

### `OpenShareKeychainCredentialStore`

```swift
public struct OpenShareKeychainCredentialStore: OpenShareCredentialStore
```

Generic-password Keychain items for one service.

| Declaration | Description |
| --- | --- |
| `public let service: String` | The Keychain service name the items are filed under. |
| `public init(service: String = "org.openshare.sdk.credentials")` | A store filing items under the given Keychain service. |

Protocol requirements implemented (`OpenShareCredentialStore`): `data(forKey:)`, `setData(_:forKey:)`.

### `OpenShareInMemoryCredentialStore`

```swift
public final class OpenShareInMemoryCredentialStore: OpenShareCredentialStore, @unchecked Sendable
```

A credential store for tests, Linux and tools; nothing persists beyond the instance.

| Declaration | Description |
| --- | --- |
| `public init()` | Creates an empty store. |

Protocol requirements implemented (`OpenShareCredentialStore`): `data(forKey:)`, `setData(_:forKey:)`.

### `OpenShareCredentialStores`

```swift
public enum OpenShareCredentialStores
```

Picks the credential store for the current platform.

| Declaration | Description |
| --- | --- |
| `public static func platformDefault(service: String = "org.openshare.sdk.credentials") -> any OpenShareCredentialStore` | The Keychain where it exists, otherwise an in-memory store (credentials are then lost when the process ends). |

### `OpenShareLogRedactor`

```swift
public enum OpenShareLogRedactor
```

Removes secrets from text destined for logs and diagnostics: bearer tokens, Authorization headers, and the values of OAuth parameters (`access_token`, `refresh_token`, `code`, `client_secret`, `code_verifier`, `state`…) in query strings, form bodies and JSON.

| Declaration | Description |
| --- | --- |
| `public static let placeholder = "<redacted>"` | What replaces a secret. |
| `public static func redact(_ text: String) -> String` | `text` with every recognized secret replaced by `placeholder`. |
| `public static func redact(_ url: URL) -> String` | `url` as text, without its user/password and with secret query or fragment values replaced. |

### `OpenSharePKCE`

```swift
public enum OpenSharePKCE
```

PKCE (RFC 7636) values: the code verifier, its S256 challenge and the OAuth `state`.

| Declaration | Description |
| --- | --- |
| `public static let unreservedCharacters: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")` | RFC 7636 §4.1 "unreserved" characters. |
| `public static let verifierLengthRange = 43...128` | Legal verifier lengths (RFC 7636 §4.1). |
| `public static func makeCodeVerifier(length: Int = 64) -> String` | A high-entropy verifier of `length` (clamped to 43...128) unreserved characters. |
| `public static func makeCodeVerifier<R: RandomNumberGenerator>(length: Int = 64, using rng: inout R) -> String` | As `makeCodeVerifier(length:)`, drawing from `rng` (for deterministic tests). |
| `public static func isValidCodeVerifier(_ verifier: String) -> Bool` | True when `verifier` has a legal length and only unreserved characters. |
| `public static func codeChallenge(for verifier: String) -> String` | BASE64URL(SHA256(ASCII(verifier))) without padding (RFC 7636 §4.2, method S256). |
| `public static func makeState() -> String` | An unguessable `state` value: 32 random bytes, base64url (43 characters). |
| `public static func makeState<R: RandomNumberGenerator>(using rng: inout R) -> String` | As `makeState()`, drawing from `rng` (for deterministic tests). |
| `public static func base64URLEncoded(_ bytes: [UInt8]) -> String` | Base64 with the URL-safe alphabet and no padding (RFC 4648 §5). |
| `public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool` | Compares two strings in time that depends only on their lengths. |

### `OpenShareSHA256`

```swift
public enum OpenShareSHA256
```

SHA-256 (FIPS 180-4) for PKCE code challenges and document integrity.

| Declaration | Description |
| --- | --- |
| `public static func hash(_ data: Data) -> [UInt8]` | The 32-byte digest of `data`, via CryptoKit when available. |
| `public static func hash(_ string: String) -> [UInt8]` | The 32-byte digest of a string's UTF-8 bytes. |
| `public static func hex(_ digest: [UInt8]) -> String` | Lowercase hex of a digest, for tests and diagnostics. |
| `public static func portableHash(_ message: [UInt8]) -> [UInt8]` | Pure-Swift SHA-256; no platform crypto. |

## Errors and limits

### `OpenShareError`

```swift
public enum OpenShareError: Error, Hashable, Sendable, LocalizedError
```

Every error the SDK raises.

| Declaration | Description |
| --- | --- |
| `case invalidURL(reason: String)` | The input isn't a URL the SDK will open (bad scheme, credentials in the URL, too long…). |
| `case unsupportedProvider(host: String)` | A well-formed URL whose host no registered provider handles. |
| `case notAPlaylist(reason: String)` | A supported provider's URL that doesn't point to a playlist. |
| `case authorizationRequired(provider: OpenShareProviderID)` | The provider needs the user to sign in. |
| `case authorizationDenied(provider: OpenShareProviderID)` | The user or the system refused access. |
| `case authorizationCancelled` | The user dismissed the sign-in. |
| `case providerUnavailable(provider: OpenShareProviderID, reason: String)` | The provider can't be used in this build or on this account (not configured, restricted app access, no subscription…). |
| `case rateLimited(retryAfterSeconds: Int?)` | The service asked to slow down. |
| `case network(String)` | A transient network or server failure. |
| `case notFound(String)` | The named item could not be found. |
| `case privateOrInaccessible(String)` | The named item is private or not available to this account. |
| `case unsupportedFormat(String)` | A file format or operation that is not supported. |
| `case malformedFile(String)` | A file that could not be parsed. |
| `case fileTooLarge(limitBytes: Int64)` | The input exceeds a size limit. |
| `case validationFailed([String])` | A document failed validation; the messages name each problem. |
| `case destination(String)` | The destination application's adapter reported a failure. |
| `case storage(String)` | SDK storage or the Keychain could not be read or written. |
| `case transferNotFound(id: String)` | No stored transfer has this identifier. |
| `case invalidState(String)` | The operation isn't valid in the transfer's current state (e.g. retrying while it runs). |
| `case cancelled` | The operation was cancelled. |
| `public var userMessage: String` | A sentence that is safe to show to the user. |
| `public var errorDescription: String?` | Same as `userMessage` (`LocalizedError`). |
| `public static func wrap(_ error: any Error, fallback: (String) -> OpenShareError = { .network($0) }) -> OpenShareError` | Maps any error to an `OpenShareError`; cancellation stays cancellation. |

### `OpenShareLimits`

```swift
public enum OpenShareLimits
```

Limits that protect against oversized or hostile inputs.

| Declaration | Description |
| --- | --- |
| `public static let maxFileBytes: Int64 = 50 * 1024 * 1024` | Largest playlist file read into memory. |
| `public static let maxTracksPerPlaylist = 20_000` | Most tracks in one playlist. |
| `public static let maxPlaylistsPerFile = 5_000` | Most playlists read from one file. |
| `public static let maxURLLength = 2_048` | Longest URL accepted as a playlist link. |
| `public static let maxRedirects = 5` | Most redirects followed when expanding a short link. |
| `public static let maxArtworkDimension = 1_024` | Longest edge, in pixels, of custom playlist artwork handed to a destination. |

