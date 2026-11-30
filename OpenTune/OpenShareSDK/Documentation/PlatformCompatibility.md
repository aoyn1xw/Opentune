# Platform compatibility

This page lists which parts of the SDK are available on which platform and operating-system
version, as the source expresses it through `Package.swift`, `#if canImport(...)` and
`#available` checks.

Related pages: [Installation](Installation.md), [Official UI](OfficialUI.md),
[Provider authorization](ProviderAuthorization.md).

## Declared platforms

`Package.swift` declares `platforms: [.iOS(.v16), .macOS(.v13)]` and `swift-tools-version:6.0`.

What was verified for this documentation: the package's declared platforms and the
availability annotations in the source were read statically, and the OpenTune iOS
application consumes the package. No `swift build` or Xcode build was run in this
environment, so the package building on macOS is asserted from the source layout, not
evidenced by a build run here. The Mac build and test gate belongs to the app's owner.
Linux was not built or tested in this environment. Other Apple platforms (tvOS, watchOS,
visionOS) appear in some availability annotations but are not declared in `Package.swift`
and were not built.

## Modules by platform

| Module | iOS 16+ | macOS 13+ | Linux |
| --- | --- | --- | --- |
| `OpenShareCore` | Yes | Yes | Written to build (Foundation only, with `FoundationNetworking` and `FoundationXML` imports where needed). Not built or tested here. |
| `OpenShare` — configuration types (`OpenShareConfiguration`, `OpenShareTransferCapabilities`, `OpenShareTransferSource`) | Yes | Yes | Compiled without SwiftUI; not built or tested here. |
| `OpenShare` — interface (`OpenShareTransferView`, `OpenShareHistoryView`) | Yes | Yes | No. The interface is inside `#if canImport(SwiftUI)`. |
| `OpenShareApple` (`AppleMusicProvider`, `MusicKitAuthenticator`) | Yes | Yes | No. The module's contents are inside `#if canImport(MusicKit)`. |

## Features by platform and version

| Feature | iOS | macOS | Linux |
| --- | --- | --- | --- |
| Link detection, short-link expansion, file formats, validation, matching, transfer engine, `OpenShareClient` | 16+ | 13+ | Core only; unverified |
| Spotify provider (`SpotifyProvider`) | 16+ | 13+ | Core code; sign-in needs a caller-supplied `OpenShareAuthorizationContext`; unverified |
| Web sign-in in the official interface (`ASWebAuthenticationSession`), custom-scheme redirect | 16+ | 13+ | — |
| Web sign-in with an `https` redirect (https callback) | 17.4+ | 14.4+ | — |
| Apple Music catalog playlists and albums | 16+ | 13+ | — |
| Apple Music library playlists (`/library/playlist/p.…`) | 16+ | 14+ | — |
| Keychain credential store (`OpenShareKeychainCredentialStore`) | Yes | Yes | No; `OpenShareInMemoryCredentialStore` is used, so credentials are lost when the process ends |
| SHA-256 through CryptoKit | Yes | Yes | No; the portable Swift implementation (`OpenShareSHA256.portableHash`) is used |
| Liquid Glass (`glassEffect`, `GlassEffectContainer`, `.glass` / `.glassProminent` button styles) | 26+ | 26+ | — |
| Material fallback (`.regularMaterial`, `.bordered` / `.borderedProminent`) | 16 – 25 | 13 – 25 | — |
| In Progress symbol animation: rotate | 18+ | 15+ | — |
| In Progress symbol animation: pulse | 17 | 14 | — |
| In Progress symbol: static | 16 | 13 | — |
| Cover picker (`photosPicker`, `fileImporter`), export (`fileExporter`), report sharing (`ShareLink`), paste (`PasteButton`) | 16+ | 13+ | — |

Notes:

- **https redirects.** With an `https` redirect URI, the official interface passes an https
  callback to `ASWebAuthenticationSession`, which the source does only on iOS 17.4, macOS 14.4 and
  visionOS 1.1 or later. On earlier systems the sign-in fails with
  `OpenShareError.invalidState("Signing in with this app's web redirect needs a newer system
  version.")`. A custom-scheme redirect works on every supported version.
- **Apple Music library playlists on macOS.** Reading a library playlist is guarded by
  `#available(macOS 14.0, macCatalyst 17.0, *)`. On macOS 13 the provider reports "Reading
  playlists from your Apple Music library needs macOS 14 or later."
- **MusicKit availability.** `AppleMusicProvider` and `MusicKitAuthenticator` are annotated
  `@available(iOS 16.0, macOS 13.0, tvOS 16.0, watchOS 9.0, visionOS 1.0, *)`. MusicKit requests
  also need the MusicKit App Service for the bundle identifier and the user's permission; see
  [Provider authorization](ProviderAuthorization.md#apple-music).
- **Reduce Motion** disables the symbol animation on every version. **Reduce Transparency**
  replaces glass and materials with opaque backgrounds on every version.
- **Platforms without `AuthenticationServices`.** Where SwiftUI exists but `AuthenticationServices`
  does not, the interface's sign-in context throws "Web sign-in isn't available on this platform."
- **macOS window size.** `OpenShareTransferView` sets a minimum frame of 520 × 620 points on
  macOS; the match review sheet 420 × 420.
- **Response body limits on Linux.** Without a streaming `bytes(for:)` API in
  swift-corelibs-foundation, size limits for short-link probes and downloads are applied to the
  received body rather than while streaming.

## Linux

`OpenShareCore` avoids Apple-only frameworks: networking imports `FoundationNetworking` when
available, the XML codecs import `FoundationXML`, SHA-256 has a portable implementation, and the
default credential store falls back to memory. The intended use on Linux is headless: link
resolution, file conversion, matching and transfers through `OpenShareClient`, with a
caller-supplied `OpenShareAuthorizationContext` for providers that need web sign-in.

This is the design as written in the source. No Linux build or test run was performed for this
documentation, so treat Linux support as unverified.

## Background execution

On every platform, a transfer runs only while the application's process is running. The SDK
schedules no background tasks. See
[Transfer lifecycle](TransferLifecycle.md#interruption-and-recovery).
