# OpenTune — contributor notes

- iOS app (SwiftUI) in `OpenTune/OpenTune`, widget extension in `OpenTune/OpenTuneWidgets`,
  code shared by both in `OpenTune/Shared`, Foundation-only core package in `OpenTune/OpenTuneCore`.
- The Xcode project is generated, never committed: `cd OpenTune && xcodegen generate`
  (re-run after adding or removing files).
- Swift 6 language mode everywhere; keep the build free of warnings.

## Verify

- Core package build + tests (macOS): `cd OpenTune/OpenTuneCore && swift build && swift test`
- OpenShareSDK build + tests (macOS): `cd OpenTune/OpenShareSDK && swift build && swift test`
- App + widgets + share extension (no signing; arm64 only keeps disk use down):
  `cd OpenTune && xcodegen generate && xcodebuild -project OpenTune.xcodeproj -scheme OpenTune -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build CODE_SIGNING_ALLOWED=NO ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO`
- Comment/test cleanup script: `./cleanup_tests_and_comments.sh` (`--dry-run`, `--tests-only`, `--comments-only`).

## Rules

- No fabricated content: widget previews use redacted placeholders; mixes, stats and
  collections come only from real listening data.
- Never report audio processing (EQ, ReplayGain boost, gapless) as active unless that
  pipeline is really processing the current track.
- Persisted models only change additively (`decodeIfPresent`) so existing libraries keep loading.

## Navigation

- Every pushed page is value-based and registered once, at the root of `RoutedStack` (`Components.swift`):
  `Route`, `SettingsDestination`, `LibraryDestination`. Push with `NavigationLink(value:)` or the
  environment actions `\.openRoute`, `\.openSettings`, `\.openLibraryDestination`.
- Never push with `NavigationLink(destination:)` inside a `RoutedStack`, never declare
  `navigationDestination` inside a pushed view, and never put a `NavigationLink` in a `Menu` —
  that combination is what made every Settings section dead.
- Search is a `fullScreenCover` owned by `RootView` (`openSearch()`), not a case of the sheet router. `SearchView`
  draws its own search field, keyboard-dismiss and close buttons (no `.searchable`), so it can always be left.
- The Library search field uses `.navigationBarDrawer(displayMode: .always)` and is never applied conditionally.
- The player has one options menu (header ellipsis: sleep, speed, song actions). Panes: top picker Now Playing /
  Queue, bottom Lyrics / AirPlay control. The lyrics pane is immersive: nothing but the header and the lyrics.

## Performance

- Views that only command the player use `@PlayerHandle` (no subscription). Rows observe
  `NowPlayingStatus`; playhead readers use `ProgressReader`. Use `@EnvironmentObject Player` only
  where player state is drawn.
- `Library.refresh()` stays cheap: mirrors plus O(1) lookup tables (`likedIds`, `downloadedIds`,
  `playCounts`, `addedDates`). Mixes, collections and statistics are rebuilt off the main actor by
  `scheduleDerivedRefresh`. Don't add per-row scans or store calls to row bodies or sort comparators.
- Bulk changes go through one write and one refresh (`Library.add(_:[Song])`, `remove(_:from:)` with
  ids, `createPlaylist(_:description:songs:)`, `unlike`, `removeDownloads`) — never a loop of single calls.
- Library Intelligence reads `library.intelligenceStore`; never open a second `LibraryStore` on the library file.
- Lists of songs use `songs.indexed` (unique per-occurrence ids): duplicate row ids crash `List`.
- No live `.blur` on large or animating views; full-screen backdrops use `BlurredArtworkCache` /
  `ArtworkBackdrop` (`LiquidGlass.swift`).
- Callbacks that frameworks invoke off the main thread (audio node completions, KVO, CoreHaptics
  handlers) are marked `@Sendable` inside `@MainActor` types, or Swift 6 traps on entry.
- "Add to {playlist}" suggestions come from `PlaylistSuggestionStore`: prewarmed at launch, cached in
  `Caches/OpenTune/playlist-suggestions.json`. The section view reads the store; it does not search itself.
- Global caching is coordinated by `GlobalCacheManager` (`OpenTune/OpenTune/Cache/GlobalCacheManager.swift`)
  and `CoreCacheSubsystem` (`OpenTuneCore/Sources/OpenTuneCore/CoreCacheSubsystem.swift`):
  disposable caches (`ArtworkCache`, `CatalogCache`, `DiscoveryCache`, `IntelligenceCache`, `LyricsCache`,
  `LyricsTranslationManager`, `SearchCache`, `PlaylistCache`) live strictly under `Caches/OpenTune/`,
  while authoritative user data (`library.json`, `Downloads/`, `Imported/`, `PlaylistArtwork/`, `CustomLyrics/`)
  stays in `Application Support/OpenTune/`.
- Downloads run through the centralized `DownloadManager` / `DownloadScheduler` / `DownloadStore` /
  `DownloadWorker` / `DownloadValidator` / `DownloadRecoveryManager` pipeline in `OpenTuneCore` and broadcast
  throttled UI state through `DownloadProgressObserver` (`OpenTune/OpenTune/Playback/DownloadProgressObserver.swift`),
  decoupled from `Library` so byte-progress updates never invalidate unrelated SwiftUI views.
- Background tasks, AI, cache warmup, lyrics translation, and vocal separation are scheduled through
  `BackgroundWorkCoordinator` (`OpenTuneCore/Sources/OpenTuneCore/BackgroundWorkCoordinator.swift`), yielding
  to active playback startup, Low Power Mode, thermal pressure, and memory warnings.
- Structured logging goes through `OpenTuneLog` (`os.Logger` with URL redaction) and runtime telemetry /
  crash & hang diagnostics are collected via `MetricKitSubscriber` (`OpenTune/OpenTune/Integration/MetricKitSubscriber.swift`).

## Playback & streams

- `Innertube` resolves streams through `allPlayerClients` in order, VISIONOS first. YouTube serves only about the
  first minute of a direct URL from clients that need a PO token, so every direct stream is probed
  (`servesWholeFile`) before it is used; a client that fails is parked in `restrictedClients` and the next one is
  tried. A 403 during playback or a download goes through `Innertube.reportStreamBlocked(_:)`, never a plain
  `invalidateStream`. When streams break again, check which client yt-dlp currently uses without a PO token.
- A stream that stops for good sets `Player.streamNeedsReload` and reports not playing; `toggle()` reloads at the
  current position. Never leave `isPlaying` true for a dead item.
- Music Haptics (`MusicHapticsManager`): Apple's haptic track when the system setting is on and `ISRCResolver`
  (Deezer public search, cached in `Caches/OpenTune/isrc.json`) identifies the recording; otherwise an on-device beat
  timeline (`HapticTimelineAnalyzer` / `HapticTimelineStore`, `Caches/OpenTune/Haptics/`) played against
  `Player.precisePosition`. Streamed songs are analyzed only off cellular, in the foreground, while playing.

## Playlists & intelligence

- "Generate Playlist" (`GeneratePlaylistView`, `PlaylistGenerator` in Core) replaced Smart Playlists and the
  "Describe it" field in New Playlist. Smart Playlist UI and CRUD are gone; `SmartPlaylist` / `SmartPlaylistRule`
  remain only as the persisted document field and as the rule engine behind library prompts
  (`LibraryIntelligence.libraryFilter`, `LibraryStore.evaluate`).
- Generated and "Ask for Music" results have no upper song cap; `PlaylistGenerator.minimumSongs` (5) is the floor
  that triggers broader queries. Genre, mood and language filters steer searches — the catalogue has no such
  metadata to verify against, and the UI says so.
- Apple Intelligence surfaces use `IntelligenceSymbol` and `.intelligenceCard()` (`LiquidGlass.swift`).
- Lyrics translation engine is `LyricsTranslationEngine` (Apple Translation / On Device Models / Fastest), routed by
  `RoutedLyricsTranslator`; "Fastest" races both and keeps the first complete result.

## Appearance

- The accent lives in `AccentStore` (`@Observable`); `AppTheme.accent` / `textAccent` read it, so any view body that
  uses them updates as soon as `AccentStore.shared.select(_:)` runs. Don't cache the accent in a stored property.

## OpenTune Transfer

- Retired 2026-11-30: the old transfer stack was deleted — `OpenTuneCore/Sources/OpenTuneCore/Transfer/`
  (models/contracts, Parsers, Matching, Persistence, Coordinator, Spotify, AppleMusic, Links),
  `OpenTune/OpenTune/Transfer/` (`MusicTransferService`, wizard/hub/center/session views, the old
  Spotify/Apple Music providers and auth), and its tests. Transfers go through OpenShareSDK only;
  see that section. Playlist export goes through the SDK (`OpenShareExportView`); `TransferExportView` is only a
  wrapper that adds the Done button and "Back Up Entire Library". `TransferExporter` was deleted.
- Share extension: `OpenTune/OpenTuneShare` hands items to the app via the App Group `PendingTransfers/`;
  the app picks them up (`PendingTransferPickup`) and opens them with `OpenShareCenter`.
- `SpotifyConfiguration` in the Core package root is a temporary shim keeping only what
  `OpenShareCenter` still reads; the provider-removal slice deletes it outright when Spotify
  OAuth registration goes away.

## OpenShareSDK

- Standalone local package in `OpenTune/OpenShareSDK` (products `OpenShare`, `OpenShareApple`); it must never import
  `OpenTuneCore`. `OpenShareCore` is Foundation-only; SwiftUI lives in `Sources/OpenShare` behind `#if canImport(SwiftUI)`.
- Verify: `cd OpenTune/OpenShareSDK && swift build` (macOS or Linux for the core). Docs: `OpenShareSDK/Documentation/`.
- The SDK owns the transfer UI (`OpenShareTransferView` → `OSSLinkURLView`, `OSProgressLoadingView`,
  `OSTransferFinishedView`). OpenTune only configures and presents it: `OpenTune/OpenTune/OpenShare/`
  (`OpenTuneDestinationAdapter`, `OpenShareCenter`). Don't rebuild those screens in the app.
- Catalog search goes through `MusicCatalogSearch` (OpenTuneCore) for the Search tab and the
  OpenShare adapter alike.
- Only `TransferEngine` mutates an `OpenShareTransferSession`; a track is Done only after the destination accepted
  its insertion. Session and document models change additively, like the library.
- Transfers run in batches of 100 (`OpenShareTransferSession.batchSize`). A provider with the `.batches` capability
  implements `playlistBatch(for:offset:limit:)`; `TransferEngine.loadNextBatch()` appends the next batch to the same
  session, document and destination playlist, and `OSTransferFinishedView` shows "Next Batch" while
  `session.hasNextBatch`. Spotify's later batches go through the embed page's anonymous token and an undocumented
  web-player query (`ProviderLimitations.md`); it can stop working, so failures must leave the playlist intact.
- Export, Sync and Merge are SDK-owned too: `OpenShareExportView`, `OpenShareSyncView`, `OpenShareMergeView` (each
  `init(configuration:)`, no own `NavigationStack`; `…Sheet` wrappers exist for modal use), reached from
  `OpenShareSettingsView` through `SettingsDestination.openShareExport/.openShareSync/.openShareMerge`. They read the
  host library through the optional `OpenSharePlaylistLibrary` capability implemented by `OpenTuneDestinationAdapter`
  (`replaceTracks` = one `Library.setSongs` write).
- Sync: `TransferEngine` records an `OpenShareSyncLink` for every finished URL transfer (`SyncLinkStore`).
  `OpenSharePlaylistDiff` is the pure three-way diff; `PlaylistSyncEngine` applies it with one `replaceTracks`, reads
  back, and restores on mismatch. Removals, reorders, renames and conflicts are never applied without a confirmed
  preview; an incomplete source read never produces removals or moves. Background sync is off by default, runs from the
  `com.opentune.openshare.sync` BGProcessingTask registered in `OpenShareCenter.init`, and only auto-applies additions.
- Merge: `PlaylistMergeEngine` treats two songs as duplicates only when `OpenShareTrackIdentity.compare` says
  `sameRecording`; live/remix/instrumental/acoustic/clean-explicit variants stay separate unless the user collapses
  them, and repeats inside one playlist are kept by default. Unmatched songs are reported, never substituted.
- Spotify and Apple Music in OpenShare need no credentials: the providers read the public playlist pages (see OpenShareSDK `ProviderLimitations.md`). The `SPOTIFY_*` build settings and the MusicKit App Service are no longer used by the transfer flow and can be removed.

## Listening events & feature seams

- `Player` publishes exactly one `ListeningSession` per track playback on `ListeningEventBus` (Core,
  `Playback/ListeningEventBus.swift`) via `trackListening` / `finishListening`. Every new way a track can end or hand
  over must call `finishListening` before the queue index changes; seeks, loops and reloads must not. Music Memory,
  Listening Statistics and Intelligent Downloads consume the bus — never add a second play-recording path.
- New disposable caches conform to `FeatureCacheParticipant`, live under `FeatureCacheDirectory.url(...)`
  (`Caches/OpenTune/<Name>`) and register with `GlobalCacheManager.shared.register(_:)`: `MotionArtworkCache`,
  `IntelligenceFeatureCache`, `AudioAnalysis`, `ListeningStatistics`, `OfflineMix`. Authoritative data added under
  `Application Support/OpenTune/`: `MusicMemory/`, `MoodStations/`, `ListeningStatistics/`, `IntelligentDownloads/`,
  `AudioProfiles/`, `Transitions/`, `SectionRepeat/`, `MotionArtwork/`.
- Feature pages push through `IntelligenceDestination`, `AudioDestination`, `StatisticsDestination`,
  `OfflineDestination` (each registered once in `RoutedStack`) and the `SettingsDestination` cases.
- Launch entry points (`IntelligenceBootstrap.start`, `AudioBootstrap.start`, `ListeningStatisticsManager.shared.start`,
  `IntelligentDownloadCoordinator.shared.start`) run in `OpenTuneApp.init` and must stay cheap: subscribe, register,
  defer everything else through `BackgroundWorkCoordinator`.

## Intelligence (Music Memory, Intelligent Shuffle, Rediscover, Mood Stations, DJ)

- `MusicMemoryStore` (Core actor) is the only learned-preference store; read it with `snapshot()` /
  `MusicMemoryManager.shared.snapshot`, never rescan history. Logic lives in Core `Intelligence/`; the app side
  (`OpenTune/Intelligence/`) only orchestrates.
- Shuffle: `Player.shuffleMode` + `Player.intelligentShuffleOrder` (set by `IntelligenceBootstrap`);
  `IntelligentShuffle.order` keeps every input song exactly once. Recommendations outside the current list are added
  only when the user turned "Include Recommendations" on.
- Stations and DJ add songs through `Player.appendAutomatic` / `replaceUpcomingWithRadio`; AI output is a search plan,
  never a track — every song is resolved against the catalogue or the library before it is queued.

## Audio (effects, volume, transitions, section repeat)

- Engine graph: sources -> sourceMixer (stereo) -> timePitch -> `EngineEffectsChain` (EQ + shelves, DynamicsProcessor,
  `StageAudioUnit`, Reverb, PeakLimiter) -> mainMixer. A sample-rate change needs `engine.stop()` + `reset()` before
  reconnecting; `AVAudioUnitReverb` rejects mono, so the chain is always stereo.
- `EffectsKernel` (Core) is the single DSP used by `StageAudioUnit` and `StreamEffectsTap`; render code stays
  allocation- and lock-free. Streams are processed only when the tap attached (`Player.effectsPipeline`); HLS never is.
- Normalization gain goes through the kernel (engine/tap) or `AVPlayer.volume` (attenuation only); mainMixer volume
  is the sleep fade only.
- Engine transitions: `AudioEnginePlayer` defers scheduling the last `transitionReserve` seconds so a premixed
  transition can be appended without restarting the node. Section loops disable transitions, gapless and queue advance.
- Analysis (`AudioAnalysisStore`, `AudioAnalysisCoordinator`) covers local files only, one track at a time, never at launch.

## Listening Statistics

- `ListeningStatisticsManager` (app) feeds `ListeningStatisticsStore` (Core actor) from the bus. Authoritative data:
  `events-YYYY-MM.jsonl` append-only log, `songs.jsonl`, `rollup-YYYY-MM.json`, `index.json`.
- Period queries combine daily roll-ups; never scan raw events outside Timeline pages, day detail and rebuild.
  Aggregates must stay a pure, order-independent function of the log.
- Imported legacy plays carry no listening time; never estimate it.

## Offline Mix & Intelligent Downloads

- `IntelligentDownloadCoordinator` plans with `IntelligentDownloadPlanner` and enqueues through
  `Library.downloadAll(_:batchTitle:origin: .automatic)`; provenance lives in `IntelligentDownloads/ledger.json` and only
  ledger-owned files are ever auto-removed. Off by default.
- `OfflineMixStore` + `OfflineMixGenerator` use verified local tracks only (record + file size match + no incomplete job).

## Motion Artwork

- `MotionArtworkManager` resolves user-supplied loops (`Application Support/OpenTune/MotionArtwork/`) and embedded
  video in imported files. MusicKit exposes no public motion-artwork property in the current SDK, so there is no
  Apple Music provider. `MotionArtworkView` pauses when covered (`.motionArtworkCovered`), for Reduce Motion, Low Power
  Mode and thermal pressure; the system Now Playing entry uses `MPMediaItemAnimatedArtwork` (1x1 key).
