# ``OpenShare``

Transfer playlists from Spotify, Apple Music or a playlist file into your application through one official interface.

## Overview

OpenShare is a playlist interchange and migration framework. A user pastes a playlist link; the
framework resolves it, retrieves the playlist through the provider's official authorized API,
writes a portable `.openshare` document, searches your application's catalog for every song,
creates a playlist in your application, inserts the matched songs in their original order and
shows the result.

Your application supplies three things through one adapter protocol, ``OpenShareDestination``:
catalog search, playlist creation and persistence. It then presents ``OpenShareTransferView`` and
receives an ``OpenShareTransferResult``. The transfer screens, their navigation and the transfer
state belong to the framework and are not replaceable.

```swift
import OpenShare
import SwiftUI

struct LibraryScreen: View {
    let configuration: OpenShareConfiguration
    @State private var showsOpenShare = false

    var body: some View {
        Button("Transfer Playlists with Open Share") { showsOpenShare = true }
            .sheet(isPresented: $showsOpenShare) {
                OpenShareTransferView(configuration: configuration)
            }
    }
}
```

The `OpenShare` module re-exports `OpenShareCore`, which holds the models, providers, file
formats, matching and ``OpenShareClient``. Apple Music is served by `AppleMusicPageProvider`
in the `OpenShare` module; the `OpenShareApple` module is an empty stub.

Longer guides are in the package's `Documentation` folder: installation, configuration, file
formats, provider authorization, error handling, privacy and security, platform compatibility,
troubleshooting, the integration policy and a full API reference.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:DestinationAdapters>
- <doc:TransferLifecycle>

### Presenting the Official Interface

- ``OpenShareTransferView``
- ``OpenShareHistoryView``
- ``OpenShareExportView``
- ``OpenShareSyncView``
- ``OpenShareMergeView``
- ``OpenShareExportSheet``
- ``OpenShareSyncSheet``
- ``OpenShareMergeSheet``
- ``OpenShareTransferSource``

### Configuration

- ``OpenShareConfiguration``
- ``OpenShareTransferCapabilities``
- ``OpenShareTransferOptions``
- ``OpenShareConflictPolicy``
- ``OpenShareDocumentRetention``
- ``OpenShareStorage``

### Destination Adapter

- ``OpenShareDestination``
- ``OpenShareDestinationIdentity``
- ``OpenShareDestinationCapabilities``
- ``OpenShareDestinationPlaylist``
- ``OpenSharePlaylistCreationRequest``
- ``OpenSharePlaylistArtwork``

### Catalog Search and Matching

- ``OpenShareCatalogSearchProvider``
- ``OpenShareCatalogQuery``
- ``OpenShareCatalogTrack``
- ``OpenShareMatchingPolicy``
- ``OpenShareMatchClassification``
- ``OpenShareMatchResult``
- ``OpenShareMatchCandidate``
- ``OpenShareTrackNormalizer``

### Transfer State

- ``OpenShareTransferSession``
- ``OpenShareTransferStatus``
- ``OpenShareTransferStage``
- ``OpenShareTransferItem``
- ``OpenShareTrackTransferState``
- ``OpenShareTrackOperation``
- ``OpenShareTransferCounts``
- ``OpenShareArtworkSelection``
- ``OpenShareTransferEvent``
- ``OpenShareRetrievalProgress``

### Transfer Results and History

- ``OpenShareTransferResult``
- ``OpenShareTransferOutcome``
- ``OpenShareTransferredTrack``
- ``OpenShareFailedTrack``
- ``OpenShareTrackFailure``
- ``OpenShareHistoryEntry``

### Client

- ``OpenShareClient``
- ``OpenShareTransferHandle``

### Providers and Authorization

- ``OpenShareProvider``
- ``OpenShareProviderID``
- ``OpenShareProviderCapabilities``
- ``OpenShareProviderRegistry``
- ``OpenShareAuthorizationRequirement``
- ``OpenShareAuthorizationStatus``
- ``OpenShareAuthenticationProvider``
- ``OpenShareAuthorizationContext``
- ``OpenShareMetadataRetention``
- ``OpenShareURLPattern``

### Spotify

- ``SpotifyEmbedProvider``
- ``SpotifyEmbedRetrieval``

### Apple Music

- ``AppleMusicPageProvider``
- ``AppleMusicPageRetrieval``

### Apple Music Link Parsing and Normalization

- ``AppleMusicLinkParser``
- ``AppleMusicNormalizer``
- ``AppleMusicTrackRecord``
- ``AppleMusicContentRating``

### Link Resolution

- ``OpenSharePlaylistResolver``
- ``OpenShareLinkDetection``
- ``OpenShareLinkRecognition``
- ``OpenSharePlaylistReference``
- ``OpenSharePlaylistSummary``

### Playlist Models

- ``OpenSharePlaylist``
- ``OpenShareTrack``
- ``OpenShareArtist``
- ``OpenShareAlbum``
- ``OpenShareArtwork``
- ``OpenShareSource``
- ``OpenShareIdentifier``
- ``OpenShareRecordingVersion``
- ``OpenShareMetadata``
- ``OpenShareJSONValue``

### The Open Share Document

- ``OpenShareDocument``
- ``OpenShareTransferRecord``
- ``OpenShareUnmatchedRecord``
- ``OpenShareIntegrity``
- ``OpenShareValidationReport``
- ``OpenShareValidationIssue``
- ``OpenShareSDKInfo``

### File Formats and Conversion

- ``OpenShareFileFormat``
- ``OpenShareEncodedFile``
- ``OpenShareDecodedFile``
- ``OpenShareEncodingOptions``
- ``OpenShareField``
- ``OpenShareMetadataLossReport``
- ``OpenShareConversionResult``

### Networking and Retry

- ``OpenShareRetryPolicy``

### Security

- ``OpenShareSHA256``
- ``OpenShareLogRedactor``

### Errors and Limits

- ``OpenShareError``
- ``OpenShareLimits``

### Export, Sync and Merge

- ``OpenSharePlaylistLibrary``
- ``OpenShareLibraryPlaylist``
- ``OpenShareLibraryPlaylistContents``
- ``OpenSharePlaylistUpdate``
- ``OpenShareExportFormat``
- ``OpenShareExportBundle``
- ``OpenShareExporter``
- ``OpenShareSyncLink``
- ``OpenShareSyncPolicy``
- ``OpenShareSyncPlan``
- ``OpenShareSyncDecisions``
- ``OpenShareSyncPreview``
- ``OpenShareSyncResult``
- ``OpenShareSyncHistoryEntry``
- ``OpenSharePlaylistDiff``
- ``PlaylistMergeEngine``
- ``OpenShareMergePlan``
- ``OpenShareMergeOptions``
- ``OpenShareTrackIdentity``
