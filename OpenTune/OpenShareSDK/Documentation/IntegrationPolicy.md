# Integration policy

Open Share has one user experience. This page states the policy that every supported user-facing
integration follows, the division of responsibilities between the application and the SDK, and
how the API surface enforces it.

Related pages: [Official UI](OfficialUI.md), [Destination adapters](DestinationAdapters.md),
[Transfer lifecycle](TransferLifecycle.md), [API reference](APIReference.md).

## The policy

A supported user-facing integration **must present the official interface,
`OpenShareTransferView`**, for playlist transfers.

An application must not:

- reimplement the transfer wizard, or any part of it: URL submission, the playlist preview,
  provider sign-in prompts, the progress screen, the completion screen, or the match review
  interface;
- replace or wrap the SDK's navigation between those screens, or decide which screen is shown;
- override, edit or fabricate transfer state (stages, track states, counts, results);
- rebrand the experience, hide the Open Share identity, or present the SDK's screens as the
  application's own feature under another name.

An application's entry point may be worded and placed as the application sees fit (OpenTune uses a
button labelled "Transfer Playlists with Open Share"), and the application chooses how the view is
presented (sheet, full-screen cover).

## The application's responsibilities

They are exactly these:

1. **Configure.** Build an `OpenShareConfiguration`: the destination adapter, the providers the
   application is authorized to use, options and capabilities.
2. **Provide catalog search, playlist creation and persistence** through the adapter
   (`OpenShareDestination`).
3. **Present the official interface** (`OpenShareTransferView`, and optionally
   `OpenShareHistoryView`).
4. **Receive the result** in `onCompletion` / `onResultUpdated`, and handle `onOpenPlaylist`.
5. **Refresh its library** views and derived state.

Everything else belongs to the SDK: validating and resolving links, signing in to providers,
retrieving playlists, generating the document, matching, deciding when the playlist is created and
where each track is inserted, persistence of transfer state, recovery, and every screen.

## Why

- **Honest reporting.** The interface shows the transfer's real state: a track is Done only after
  the destination accepted it, progress is never an invented percentage, and success is claimed
  only when a playlist with songs exists. A reimplemented interface could not be held to that.
- **Safety.** Link validation, sign-in, and redirect handling are security-sensitive and are
  implemented once.
- **Consistency.** Users meet the same flow, the same four track states and the same recovery
  behaviour in every application.
- **Recovery.** Navigation follows persisted state, so an interrupted transfer reopens on the
  right screen.

## How the API surface enforces it

The policy is reflected in what is and is not public.

| Element | Access | Consequence |
| --- | --- | --- |
| `OpenShareTransferView`, `OpenShareHistoryView` | `public` | The only presentable transfer UI. Their only inputs are an `OpenShareConfiguration` and an `OpenShareTransferSource`. |
| `OSSLinkURLView`, `OSProgressLoadingView`, `OSTransferFinishedView`, `OSMatchReviewSheet`, components, design system | internal | Cannot be instantiated, embedded individually, restyled or reordered by an application. |
| `OSTransferCoordinator` (the view model that owns the current screen) | internal | An application cannot set which screen is visible; the screen is derived from the transfer's state. |
| `TransferEngine`, `TransferDependencies`, `TransferSessionStore`, `TransferJournalEntry` | `package` | The state machine and its persistence are reachable only from inside the SDK package. Applications cannot start, step or mutate a transfer through them. |
| `OpenShareTransferSession` and `OpenShareTransferItem` stored properties | `public package(set)` | Readable by applications, writable only inside the package. |
| `OpenShareTransferSession.init`, `OpenShareTransferItem.init`, `OpenShareHistoryEntry.init(result:)` | `package` | An application cannot construct a session, a queue item or a history record. |
| Engine commands (retry, resolve with a chosen match, acknowledge completion) | `package` | Per-track retry and manual match are available only through the official interface. |
| `OpenShareConfiguration` | `public` | Has no hooks for custom screens, custom navigation, themes or strings. `OpenShareTransferCapabilities` can only switch optional actions off. |

`package` is Swift's package-level access: visible to every module of the OpenShareSDK package
(`OpenShareCore`, `OpenShare`, `OpenShareApple`, the tests) and to nothing outside it.

## Where the headless API fits

`OpenShareClient` has public methods that run transfers without an interface:

- `transfer(from:to:options:playlistName:authorization:)` and `transfer(_:to:options:playlistName:)`
- `startTransfer(...)`, which returns an `OpenShareTransferHandle` with an event stream
- `resumeTransfer(id:to:authorization:)` and `cancelTransfer(id:)`

They exist for:

- command-line tools;
- automation and batch jobs;
- tests;
- platforms without SwiftUI (for example Linux).

They are **not** a substitute user-interface path for applications. An application that has a user
interface presents `OpenShareTransferView`; it does not build its own screens on top of
`startTransfer` and the event stream. The headless handle deliberately exposes less than the
interface uses: it has `events`, `result()` and `cancel()`, but no per-track retry and no manual
match.

The rest of `OpenShareClient` — link detection, reading and converting files, validation,
standalone matching, history, deleting stored data — is ordinary public API that applications may
use freely alongside the official interface.

## Compliant integration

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

OpenTune follows this policy: `RootView` presents `OpenShareTransferView` from a sheet, its
Settings screen links to `OpenShareHistoryView`, and the application draws none of the transfer
screens.

## An honest caveat

Access control is an API boundary, not a technical lock. It prevents code that links against the
SDK as published from reaching the engine, the view models and the internal screens. It cannot
prevent someone who has the source from modifying the SDK: changing `package` to `public`,
copying the internal views, or forking the package. Such a build is not a supported integration
and is not Open Share's official experience. The policy is a condition of supported use; the access
levels make following it the path of least resistance and make departures from it deliberate and
visible.
