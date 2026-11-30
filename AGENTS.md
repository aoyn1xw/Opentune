# OpenTune — contributor notes

- iOS app (SwiftUI) in `OpenTune/OpenTune`, widget extension in `OpenTune/OpenTuneWidgets`,
  code shared by both in `OpenTune/Shared`, Foundation-only core package in `OpenTune/OpenTuneCore`.
- The Xcode project is generated, never committed: `cd OpenTune && xcodegen generate`
  (re-run after adding or removing files).
- Swift 6 language mode everywhere; keep the build free of warnings.

## Verify

- Core tests (macOS or Linux): `cd OpenTune/OpenTuneCore && swift test`
- App + widgets + test bundle (no signing; arm64 only keeps disk use down):
  `cd OpenTune && xcodebuild -project OpenTune.xcodeproj -scheme OpenTune -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' build-for-testing CODE_SIGNING_ALLOWED=NO ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO`
- Running `OpenTuneTests` needs an installed iOS Simulator runtime.

## Rules

- No fabricated content: widget previews use redacted placeholders; mixes, stats and
  collections come only from real listening data.
- Never report audio processing (EQ, ReplayGain boost, gapless) as active unless that
  pipeline is really processing the current track.
- Persisted models only change additively (`decodeIfPresent`) so existing libraries keep loading.

## OpenTune Transfer

- Core: `OpenTuneCore/Sources/OpenTuneCore/Transfer/` (models/contracts, Parsers, Matching,
  Persistence, Coordinator, Spotify, AppleMusic, Links). App: `OpenTune/OpenTune/Transfer/`.
  Share extension: `OpenTune/OpenTuneShare` (hands items to the app via the App Group `PendingTransfers/`).
- Spotify is off unless a build sets `SPOTIFY_CLIENT_ID`, `SPOTIFY_ACCESS_MODE`
  (`disabled`/`development`/`production`) and optionally `SPOTIFY_REDIRECT_URI`, e.g.
  `xcodebuild … SPOTIFY_CLIENT_ID=<id> SPOTIFY_ACCESS_MODE=development`. Never commit a client id
  tied to someone's account; never add a client secret (PKCE only).
- Apple Music catalog lookups need the MusicKit App Service enabled for `com.opentune.ios`.
- Persisted transfer models change additively only (optional fields), like the library.

## OpenShareSDK

- Standalone local package in `OpenTune/OpenShareSDK` (products `OpenShare`, `OpenShareApple`); it must never import
  `OpenTuneCore`. `OpenShareCore` is Foundation-only; SwiftUI lives in `Sources/OpenShare` behind `#if canImport(SwiftUI)`.
- Verify: `cd OpenTune/OpenShareSDK && swift test` (macOS or Linux for the core). Docs: `OpenShareSDK/Documentation/`.
- The SDK owns the transfer UI (`OpenShareTransferView` → `OSSLinkURLView`, `OSProgressLoadingView`,
  `OSTransferFinishedView`). OpenTune only configures and presents it: `OpenTune/OpenTune/OpenShare/`
  (`OpenTuneDestinationAdapter`, `OpenShareCenter`). Don't rebuild those screens in the app.
- Catalog search goes through `MusicCatalogSearch` (OpenTuneCore) for the Search tab, OpenTune Transfer and the
  OpenShare adapter alike.
- Only `TransferEngine` mutates an `OpenShareTransferSession`; a track is Done only after the destination accepted
  its insertion. Session and document models change additively, like the library.
- Spotify in OpenShare uses the same `SPOTIFY_*` build settings; Apple Music needs the MusicKit App Service.
