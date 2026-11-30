# Installation

OpenShareSDK is a Swift package without external dependencies. It currently lives inside the
OpenTune repository at `OpenTune/OpenShareSDK` and is consumed as a local package.

Related pages: [Getting started](GettingStarted.md), [Quick start](QuickStart.md),
[Provider authorization](ProviderAuthorization.md), [Platform compatibility](PlatformCompatibility.md).

## Requirements

- Swift tools 6.0 or later.
- Deployment target iOS 16 or macOS 13, or later.

## Adding the package

### Xcode

1. Open your project and choose **File › Add Package Dependencies…**.
2. Choose **Add Local…** and select the `OpenShareSDK` folder.
3. In your application target's **General › Frameworks, Libraries, and Embedded Content**, add the
   `OpenShare` library. Add `OpenShareApple` as well if you want Apple Music as a source.

### Package.swift

```swift
// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "MyApp",
    platforms: [.iOS(.v16), .macOS(.v13)],
    dependencies: [
        .package(path: "../OpenShareSDK"),
    ],
    targets: [
        .target(
            name: "MyApp",
            dependencies: [
                .product(name: "OpenShare", package: "OpenShareSDK"),
                .product(name: "OpenShareApple", package: "OpenShareSDK"),
            ]
        ),
    ]
)
```

The package name is `OpenShareSDK`; the products are `OpenShare` and `OpenShareApple`.

### XcodeGen

This mirrors how OpenTune registers the package in its `project.yml`:

```yaml
packages:
  OpenShareSDK:
    path: OpenShareSDK
targets:
  MyApp:
    type: application
    platform: iOS
    dependencies:
      - package: OpenShareSDK
        product: OpenShare
      - package: OpenShareSDK
        product: OpenShareApple
```

Run `xcodegen generate` after editing the file.

## Importing

```swift
import OpenShare        // models, providers, OpenShareClient, OpenShareTransferView
import OpenShareApple   // AppleMusicProvider, MusicKitAuthenticator (optional)
```

`OpenShare` re-exports `OpenShareCore` with `@_exported import OpenShareCore`, so application code
does not import `OpenShareCore` itself. `SpotifyProvider` is part of `OpenShareCore` and is
therefore available through `import OpenShare`.

## Capabilities and permissions

### Apple Music

Required only when `AppleMusicProvider` is in `OpenShareConfiguration.providers`.

1. Add `NSAppleMusicUsageDescription` to the app's Info.plist. `MusicKitAuthenticator` checks for
   this key before asking for permission and reports
   `OpenShareError.providerUnavailable` when it is missing, because the system terminates an app
   that asks without it. OpenTune's value:

   ```yaml
   NSAppleMusicUsageDescription: "OpenTune reads the playlists and songs in your Apple Music library so you can transfer them. Nothing in your Apple Music library is changed."
   ```

2. Enable the **MusicKit** App Service for the app's bundle identifier in the Apple Developer
   account (Certificates, Identifiers & Profiles › Identifiers › your App ID › App Services).
   Without it MusicKit cannot obtain a developer token and catalog requests fail; the SDK reports
   this as `AppleMusicProvider.musicKitServiceReason`.

### Spotify

Required only when a `SpotifyProvider` is in `OpenShareConfiguration.providers`.

1. Register an app in the Spotify developer dashboard and note its client id. The SDK ships no
   client id. There is no client secret: sign-in is Authorization Code with PKCE.
2. Register a redirect URI in the dashboard, and pass exactly the same URI to
   `OpenShareSpotifyConfiguration(clientID:redirectURI:)`. `OpenShareSpotifyConfiguration.isValid`
   accepts a custom scheme (for example `myapp://spotify-auth`) or an `https` URL. Plain `http`
   redirects, including loopback addresses, and `localhost` are rejected.
3. For a custom-scheme redirect, declare the scheme in the app's Info.plist. OpenTune declares:

   ```yaml
   CFBundleURLTypes:
     - CFBundleURLName: com.opentune.ios
       CFBundleURLSchemes: [opentune]
   ```

   The official interface presents sign-in with `ASWebAuthenticationSession` and receives the
   callback from that session, so the application does not need to handle the redirect URL in
   `onOpenURL` itself.
4. An `https` redirect is passed to `ASWebAuthenticationSession` as an https callback, which the
   SDK only does on iOS 17.4, macOS 14.4 and visionOS 1.1 or later. On earlier systems sign-in with
   an `https` redirect fails with `OpenShareError.invalidState`.

OpenTune keeps the client id out of the repository by reading it from build settings
(`SPOTIFY_CLIENT_ID`, `SPOTIFY_REDIRECT_URI`, `SPOTIFY_ACCESS_MODE`) that `project.yml` copies into
Info.plist keys (`OTSpotifyClientID`, `OTSpotifyRedirectURI`, `OTSpotifyAccessMode`). The provider
is registered only when a client id is present. This arrangement is OpenTune's, not part of the
SDK; any way of supplying the client id to `OpenShareSpotifyConfiguration` works.

### Photos and Files

The link screen lets the user choose a playlist cover from Photos or Files. It uses SwiftUI's
`photosPicker` and `fileImporter` modifiers, and the results screen uses `fileExporter` and
`ShareLink`. These system pickers run outside the app's process, so no photo-library or file usage
description is needed for them.

### Keychain

Spotify tokens are stored with `OpenShareKeychainCredentialStore` (generic-password items, service
`org.openshare.sdk.credentials`). No Keychain Sharing entitlement or access group is used.

## Declaring the `.openshare` type

To open `.openshare` files from Files or a share sheet, and to give exported documents a proper
type, declare the Uniform Type Identifier. The values come from `OpenShareDocument`:

| Property | Value |
| --- | --- |
| `OpenShareDocument.typeIdentifier` | `org.openshare.playlist` |
| `OpenShareDocument.fileExtension` | `openshare` |
| `OpenShareDocument.mimeType` | `application/vnd.openshare+json` |
| Conforms to | `public.json` |

The application that owns the type declares it as an **exported** type
(`UTExportedTypeDeclarations`). Any other application that wants to recognise the files declares
the same identifier as an **imported** type (`UTImportedTypeDeclarations`) with the same contents.

OpenTune's declaration (XcodeGen `info.properties`):

```yaml
UTExportedTypeDeclarations:
  - UTTypeIdentifier: org.openshare.playlist
    UTTypeDescription: OpenShare Playlist
    UTTypeConformsTo: [public.json]
    UTTypeTagSpecification:
      public.filename-extension: [openshare]
      public.mime-type: [application/vnd.openshare+json]
CFBundleDocumentTypes:
  - CFBundleTypeName: OpenShare Playlist
    CFBundleTypeRole: Editor
    LSHandlerRank: Owner
    LSItemContentTypes:
      - org.openshare.playlist
```

An application that only imports the type would use `UTImportedTypeDeclarations` and a lower
`LSHandlerRank` (for example `Alternate`).

When the system hands the app a file URL, present the official interface with it:

```swift
OpenShareTransferView(configuration: configuration, source: .file(url))
```

OpenTune first copies the file into `configuration.storage.temporaryDirectory`
(`OpenShareCenter.open(file:)`), so the transfer does not depend on a security-scoped URL staying
valid. The SDK also calls `startAccessingSecurityScopedResource()` itself while reading the file.

## Verifying the installation

Build the package on its own:

```sh
cd OpenShareSDK
swift build
swift test
```
