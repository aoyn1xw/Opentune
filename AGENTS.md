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

- Retired 2026-11-30: the old transfer stack was deleted — `OpenTuneCore/Sources/OpenTuneCore/Transfer/`
  (models/contracts, Parsers, Matching, Persistence, Coordinator, Spotify, AppleMusic, Links),
  `OpenTune/OpenTune/Transfer/` (`MusicTransferService`, wizard/hub/center/session views, the old
  Spotify/Apple Music providers and auth), and its tests. Transfers go through OpenShareSDK only;
  see that section. Playlist export (`TransferExporter`, `TransferExportView`) was kept: it is
  export-only, not part of the transfer pipeline.
- Share extension: `OpenTune/OpenTuneShare` hands items to the app via the App Group `PendingTransfers/`;
  the app picks them up (`PendingTransferPickup`) and opens them with `OpenShareCenter`.
- `SpotifyConfiguration` in the Core package root is a temporary shim keeping only what
  `OpenShareCenter` still reads; the provider-removal slice deletes it outright when Spotify
  OAuth registration goes away.

## OpenShareSDK

- Standalone local package in `OpenTune/OpenShareSDK` (products `OpenShare`, `OpenShareApple`); it must never import
  `OpenTuneCore`. `OpenShareCore` is Foundation-only; SwiftUI lives in `Sources/OpenShare` behind `#if canImport(SwiftUI)`.
- Verify: `cd OpenTune/OpenShareSDK && swift test` (macOS or Linux for the core). Docs: `OpenShareSDK/Documentation/`.
- The SDK owns the transfer UI (`OpenShareTransferView` → `OSSLinkURLView`, `OSProgressLoadingView`,
  `OSTransferFinishedView`). OpenTune only configures and presents it: `OpenTune/OpenTune/OpenShare/`
  (`OpenTuneDestinationAdapter`, `OpenShareCenter`). Don't rebuild those screens in the app.
- Catalog search goes through `MusicCatalogSearch` (OpenTuneCore) for the Search tab and the
  OpenShare adapter alike.
- Only `TransferEngine` mutates an `OpenShareTransferSession`; a track is Done only after the destination accepted
  its insertion. Session and document models change additively, like the library.
- Spotify and Apple Music in OpenShare need no credentials: the providers read the public playlist pages (see OpenShareSDK `ProviderLimitations.md`). The `SPOTIFY_*` build settings and the MusicKit App Service are no longer used by the transfer flow and can be removed.
