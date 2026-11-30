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
   `OpenShare` library.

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
            ]
        ),
    ]
)
```

The package name is `OpenShareSDK`; the product is `OpenShare`. (`OpenShareApple` still exists as
an empty stub.)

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
```

Run `xcodegen generate` after editing the file.

## Importing

```swift
import OpenShare        // models, providers, OpenShareClient, OpenShareTransferView
```

`OpenShare` re-exports `OpenShareCore` with `@_exported import OpenShareCore`, so application code
does not import `OpenShareCore` itself. Both built-in providers (`SpotifyEmbedProvider`,
`AppleMusicPageProvider`) are part of `OpenShareCore` and are therefore available through
`import OpenShare`.

## Capabilities and permissions

### Providers: no setup

Neither built-in provider needs anything from the developer or the user: no Info.plist key, no
entitlement, no App Service, no dashboard registration, no build setting. Pass
`SpotifyEmbedProvider()` and `AppleMusicPageProvider()` in `OpenShareConfiguration.providers`
(OpenTune registers both by default) and they work. The `SPOTIFY_CLIENT_ID`,
`SPOTIFY_REDIRECT_URI` and `SPOTIFY_ACCESS_MODE` build settings and the `OTSpotifyClientID`,
`OTSpotifyRedirectURI` and `OTSpotifyAccessMode` Info.plist keys from the old OAuth flow are no
longer read by anything and can be removed. See
[Provider authorization](ProviderAuthorization.md) for what the old flow required and why it was
removed.

### Photos and Files

The link screen lets the user choose a playlist cover from Photos or Files. It uses SwiftUI's
`photosPicker` and `fileImporter` modifiers, and the results screen uses `fileExporter` and
`ShareLink`. These system pickers run outside the app's process, so no photo-library or file usage
description is needed for them.

### Keychain

The built-in providers keep no credentials, so no Keychain setup is needed for them.
`OpenShareCredentialStore` and `OpenShareKeychainCredentialStore` (generic-password items, service
`org.openshare.sdk.credentials`) remain available for custom providers that need sign-in. No
Keychain Sharing entitlement or access group is used.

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
