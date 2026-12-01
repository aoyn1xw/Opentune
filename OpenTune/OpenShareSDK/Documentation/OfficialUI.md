# Official UI

The `OpenShare` module contains the interface users see during a transfer. Applications present
it; they do not build their own. This page describes what is public, what each screen shows, and
how the interface is styled and made accessible.

Consuming applications must use this official interface rather than implementing their own
transfer wizard. The policy and how the API surface enforces it are described in
[Integration policy](IntegrationPolicy.md).

Related pages: [Configuration](Configuration.md), [Transfer lifecycle](TransferLifecycle.md),
[Platform compatibility](PlatformCompatibility.md).

## Public presentation API and internal views

| Type | Access | Role |
| --- | --- | --- |
| `OpenShareTransferView` | public | The whole transfer experience. The only way to show the transfer screens. |
| `OpenShareHistoryView` | public | Transfer history: interrupted and finished transfers. |
| `OpenShareExportView` | public | Open Share Export: playlist selection, format, loss preview, save and share. |
| `OpenShareSyncView` | public | Open Share Sync: linked playlists, sync, change review, history. |
| `OpenShareMergeView` | public | Open Share Merge: sources, preview, duplicates, save as new playlist. |
| `OpenShareExportSheet`, `OpenShareSyncSheet`, `OpenShareMergeSheet` | public | The three views inside their own `NavigationStack` with a Done button, for modal presentation. |
| `OSSyncPreviewSheet`, `OSSyncLinkDetailSheet`, `OSSyncHistorySheet`, `OSSyncAddLinkSheet` | internal | Sheets of the sync screen. |
| `OSExportModel`, `OSSyncModel`, `OSMergeModel` | internal | View models. |
| `OSSLinkURLView` | internal | First screen: cover, name, link, preview, start. |
| `OSProgressLoadingView` | internal | Second screen: stage, progress, live queue. |
| `OSTransferFinishedView` | internal | Third screen: outcome, summary, actions, track lists. |
| `OSMatchReviewSheet` | internal | Sheet for choosing a match for a failed song. |
| `OSTransferCoordinator`, `OSQueueRow`, `OSQueueFilter` | internal | View model and queue state. |
| `OSQueueRowView`, `OSStatusBadge`, `OSProviderChip`, `OSArtworkView`, `OSSectionHeader`, `OSIdentityMark` | internal | Components. |
| `OSGlassSurface`, `OSGlassContainer`, `OSMetrics`, `OSColor` | internal | Design system. |

The `OS…` types have no access modifier and are therefore internal to the `OpenShare` module. An
application cannot instantiate them, subclass them or present them individually. The whole SwiftUI
layer is compiled only where SwiftUI can be imported (`#if canImport(SwiftUI)`).

## OpenShareTransferView

```swift
public struct OpenShareTransferView: View {
    public init(configuration: OpenShareConfiguration, source: OpenShareTransferSource = .none)
}
```

Responsibilities:

- Hosts its own `NavigationStack` with an inline title ("Open Share", "Transferring" or "Transfer
  Results") and a leading toolbar button: **Close** on the link screen, **Cancel** on the progress
  screen (asks for confirmation), nothing on the results screen.
- Shows exactly one of three screens. Which screen is visible is derived from the transfer's real
  state by the internal coordinator; views do not choose it and applications cannot set it.
- Applies the `source` once, when it first appears.
- Disables interactive dismissal (swipe down) while a transfer is running.
- Delivers `onCompletion` and `onResultUpdated`, and calls `onOpenPlaylist` after dismissing
  itself.
- On macOS, sets a minimum size of 520 × 620 points (ideal 620 × 760).

### Presentation options

A sheet:

```swift
.sheet(isPresented: $showsOpenShare) {
    OpenShareTransferView(configuration: configuration)
}
```

A full-screen cover (iOS):

```swift
.fullScreenCover(isPresented: $showsOpenShare) {
    OpenShareTransferView(configuration: configuration, source: .link(pastedLink))
}
```

Item-based presentation, as OpenTune does, to open with different sources:

```swift
struct Presentation: Identifiable {
    let id = UUID()
    let source: OpenShareTransferSource
}

.sheet(item: $presentation) { presentation in
    OpenShareTransferView(configuration: configuration, source: presentation.source)
}
```

The view provides its own navigation container; do not wrap it in another `NavigationStack`.

## Screen 1: link (`OSSLinkURLView`)

Sections, top to bottom:

1. **Header.** The Open Share mark, the title "Transfer Playlist" and one sentence that names the
   destination application.
2. **Cover.** The cover the new playlist will get: the picked image, else the source playlist's
   cover once known, else a placeholder symbol. When custom artwork is available (the
   configuration enables `.customArtwork` and the destination declares `.playlistArtwork`), a
   **Choose Cover** menu offers **Choose from Photos**, **Choose from Files** and, after a pick,
   **Remove Custom Cover**. A caption states which cover will be used, or that the destination
   does not store playlist covers.
3. **Playlist Name.** A text field. Left empty, the original name is used; the prompt shows the
   source name once it is known. **Edit** copies the source name into the field; the clear button
   returns to automatic naming.
4. **Playlist URL**, or **Playlist File** when the view was opened with `.file`. The URL field has
   a system paste button while empty and a clear button otherwise. The detected provider appears
   as a chip. Below the field: the validation message for an unusable link, otherwise the list of
   supported services ("Supports Spotify and Apple Music playlist links."). The file card shows
   the playlist title, song count, provider chip and any warnings from reading the file.
5. **Preview.** After typing pauses (450 ms), the SDK resolves the link and, when the provider is
   authorized and offers summaries, shows the playlist's title, cover, provider, track count and
   description. Other states: a **Connect <provider>** card when sign-in is needed, or a message
   when the playlist cannot be previewed.
6. **Interrupted Transfers.** When the configuration enables `.resumeInterrupted`, transfers for
   this destination that stopped before finishing, each with a **Resume** action.
7. **Action bar.** Any start error, and the **Transfer Playlist** button. It is enabled when the
   link is a playlist or short link (or a file is loaded) and the preview did not report a
   blocking problem. Pressing Return in the URL field starts the transfer when it is enabled.

Preview states and whether they block the transfer:

| State | Shown | Blocks the transfer |
| --- | --- | --- |
| Loaded | Preview card | No |
| Needs authorization | Connect card | No; the transfer asks for sign-in when started |
| Invalid link, unsupported provider, not a playlist, not found, private or inaccessible, provider unavailable | Error message | Yes |
| Other failures (network, rate limit) | Informational message | No; the preview is optional |

## Screen 2: progress (`OSProgressLoadingView`)

1. **Header card.** Cover, playlist name, provider chip; the current stage with its symbol and
   label (`OpenShareTransferStage.label`); a progress bar; "N of M songs added"; and, when any,
   "N failed". The progress bar is determinate once the number of songs is known
   (`OpenShareTransferCounts.fraction`) and indeterminate before that. Before the queue exists the
   text reads "N of M songs read", "N songs read" or "Waiting for the playlist". No percentage is
   invented.
2. **Placeholder** while the tracklist is being retrieved: a spinner, the stage label and "Songs
   appear here as soon as the playlist has been read."
3. **Queue filters.** Capsules with live counts: **All**, **Queued**, **Active**, **Done**,
   **Failed**.
4. **Queue.** One row per source track, in source order, built lazily so that long playlists cost
   only what is on screen. Each row shows position, artwork, title, "artist · album", a detail
   line, and the state badge. The detail line is the current operation while in progress
   ("Searching catalog", "Matching", "Adding to playlist"), "Added: <title> – <artist>" when done,
   or the failure message. Tapping a failed row expands it: the number of possible matches that
   can be reviewed when the transfer finishes, and **Retry** when the failure is retryable.
5. **Controls.** **Follow** (toggle), **Retry Failed** (when any track failed) and
   **Cancel Transfer** (asks for confirmation; disabled when nothing is running).

### The four track states

Every track is always in exactly one of four states, shown as symbol, label and color together
(never color alone). The symbols and labels are public on `OpenShareTrackTransferState`
(`symbolName`, `label`).

| State | Label | SF Symbol | Color |
| --- | --- | --- | --- |
| `.queued` | Queued | `clock` | Secondary |
| `.inProgress` | In Progress | `arrow.triangle.2.circlepath` | Blue |
| `.done` | Done | `checkmark.circle.fill` | Green |
| `.error` | Error | `exclamationmark.circle.fill` | Red |

The In Progress symbol animates (see [Platform compatibility](PlatformCompatibility.md)) unless
Reduce Motion is on.

### Follow mode

With **Follow** on (the default), the queue scrolls to keep the track that most recently became
active centred, while the **All** or **Active** filter is selected. With it off, the scroll
position is left to the user.

### Retry during a run

**Retry Failed**, or **Retry** on a row, during a running transfer sends the failed songs back
into the live queue of the same run. If the run is already finishing, the request is refused with
"The transfer is finishing. Retry the failed songs when it is done."

## Screen 3: results (`OSTransferFinishedView`)

1. **Header.** Cover with an outcome badge, the outcome title, the playlist name, the provider
   chip and one sentence that states what happened.

   | Outcome | Title | Symbol |
   | --- | --- | --- |
   | `.completed` | Transfer Complete | `checkmark.circle.fill` |
   | `.completedWithErrors` | Completed with Errors | `exclamationmark.triangle.fill` |
   | `.failed` | Transfer Failed | `xmark.octagon.fill` |
   | `.cancelled` | Transfer Cancelled | `slash.circle.fill` |

2. **Transfer Summary.** Source songs, Transferred, Failed, Not processed (when any), Duration,
   and Playlist (Created / Not created).
3. **Actions.** Only those that apply:
   - **Open Playlist** — when a playlist was created and `onOpenPlaylist` is set.
   - **Retry Failed Songs** (or **Retry Transfer** when no track is in the Error state but some
     were never processed, or the transfer failed before the tracklist was read).
   - **Review Failed Songs** — opens the match review sheet for the first failed song with
     candidates when manual review is enabled; otherwise scrolls to the failed list.
   - **Export Open Share File** — a menu of formats (Open Share, XML, CSV, JSON, Property List);
     shown when `.documentExport` is enabled and the generated document is still stored. The file
     is saved through the system export sheet.
   - **Share Transfer Report** — when `.transferReport` is enabled; shares a plain-text report.
4. **Songs That Couldn't Be Transferred.** Each failed track with title, artist, album and the
   failure message; **Choose Match** when candidates exist and manual review is enabled; **Retry**
   when the failure is retryable.
5. **Successfully Transferred.** Each transferred track; when the destination track's title
   differs from the source's, an "Added as: …" line. Long lists show the first 25 with a
   **Show All** button.
6. **Done.** Dismisses the interface.

### Match review sheet

**Choose Match** opens a sheet with the original song (title, artist, album, duration) and the
possible matches found in the destination catalog, each with artist, album, duration and the
matcher's reasons. Choosing one commits that catalog track at the song's original position in the
playlist. The result then updates in place, without leaving the results screen, and
`onResultUpdated` is called.

### Retry from the results screen

- **Retry Failed Songs** starts a new run for every track that is not Done; the interface returns
  to the progress screen for it.
- **Retry** on one row runs that track again without leaving the results screen; the row shows a
  spinner meanwhile.

### Export

Export encodes the stored `.openshare` document in the chosen format. If the document is no longer
stored, the user sees "The Open Share file for this transfer is no longer stored."

### Share report

The report is plain text: the playlist name, source and destination, outcome, the counts
(transferred, failed, not processed), the failure message if any, and one line per failed song with
its position, title, artist and reason.

## OpenShareHistoryView

```swift
public struct OpenShareHistoryView: View {
    public init(configuration: OpenShareConfiguration)
}
```

A `List` titled "Open Share History". Present it inside a `NavigationStack` or push it from a
settings screen:

```swift
NavigationLink("OpenShare History") {
    OpenShareHistoryView(configuration: configuration)
}
```

- **Interrupted**: transfers for this destination that stopped before finishing. Tapping one
  presents `OpenShareTransferView` with `.transfer(id:)`, which resumes it. Swipe to remove.
- **Finished**: one row per finished transfer with outcome, provider, date and counts. Tapping one
  opens its results (with retry and review). The context menu offers **Export Open Share File** and
  **Delete Generated File** while the document is stored and `.documentExport` is enabled, and
  **Remove from History**. Swipe to remove.
- **Clear** in the toolbar removes all history and generated files after confirmation. Playlists
  already in the destination are not affected.
- An empty state ("No Transfers Yet") when there is nothing to list.

## Design system

`UI/LiquidGlass.swift` holds everything the screens use for styling. The SDK does not depend on
the host application's styling.

- **Liquid Glass is the system's.** On iOS 26, macOS 26 and visionOS 26 and later, surfaces use
  SwiftUI's `glassEffect` (regular glass, optionally tinted and interactive), neighbouring glass
  shapes are grouped in a `GlassEffectContainer`, and buttons use the `.glass` and
  `.glassProminent` button styles.
- **Earlier systems** get `.regularMaterial` backgrounds with a thin stroke, and the `.bordered`
  and `.borderedProminent` button styles. Nothing imitates glass by hand.
- **Reduce Transparency** replaces glass and materials on every OS version with an opaque system
  background and a visible stroke.
- **Increased Contrast** strengthens the stroke (opacity 0.5 instead of 0.15 with Reduce
  Transparency; 0.4 instead of 0.08 with the material fallback).
- **Tokens.** Spacing on a 4-point grid (4, 8, 12, 16, 24, 32), corner radii 8 / 14 / 22, artwork
  sizes 44 / 72 / 148 points, and a maximum content width of 640 points on wide screens.
- **Colors.** Semantic system colors: indigo for the Open Share tint, secondary for Queued, blue for
  In Progress, green for Done, red for Error; system grouped backgrounds. All adapt to light and
  dark appearance.

## Accessibility

What the source implements:

- **Dynamic Type.** Text uses system text styles (`.largeTitle`, `.headline`, `.body`,
  `.caption`, …). Fixed point sizes are used only for decorative symbols: the outcome badge on
  the results header and the placeholder symbol inside artwork squares.
- **VoiceOver.** Controls and rows carry explicit labels, hints and traits: each queue row reads
  as "Song N, title, artist · album, state, detail"; the progress bar exposes "N of M songs
  processed"; stage changes are labelled "Stage: …"; filter capsules announce their count and
  selected state; headers carry the header trait; decorative images are hidden.
- **State is never color alone.** Every track state is symbol, label and color.
- **Reduce Motion.** Screen transitions and state animations are applied through a
  motion-aware modifier that disables them, and the In Progress symbol does not animate.
- **Reduce Transparency** and **Increased Contrast**, as described under Design system.
- **Keyboard.** The primary action (**Transfer Playlist**, **Done**) is the default action
  (Return); **Cancel Transfer** on the progress screen is the cancel action (Escape). The name
  and URL fields have submit actions (Next, Go).
- **Layout.** Content is limited to a readable width and centred on iPad and Mac.

The interface's text is English string literals. No localized string tables ship with the package.

## What an application controls

Through `OpenShareConfiguration` only: the destination's name, which providers are offered,
transfer options, which optional actions appear (`OpenShareTransferCapabilities`), whether
**Open Playlist** is shown, and how the view is presented. The tint inside the view is set by the
SDK.

## Pushing and presenting the feature views

`OpenShareExportView`, `OpenShareSyncView` and `OpenShareMergeView` declare no `NavigationStack`
and no `navigationDestination`. Push them inside the application's own stack, or use the matching
`…Sheet` type for modal presentation. Every sub-page inside them is a sheet or state-driven
content, so they are safe inside value-based navigation.

```swift
NavigationLink("Open Share Sync") { OpenShareSyncView(configuration: configuration) }

.sheet(isPresented: $showsMerge) { OpenShareMergeSheet(configuration: configuration) }
```

All three need the destination to adopt `OpenSharePlaylistLibrary`
(see [Destination adapters](DestinationAdapters.md#playlist-library-capability)). Without it they
show an explanation instead of an empty list.

## OpenShareExportView

`init(configuration:)` and `init(configuration:preselectedPlaylistIDs:)`.

- Playlists: searchable multi-selection with Select All.
- Format: Open Share, XML, CSV, JSON, Property List.
- What's Included: the metadata-loss preview for the selected playlists and format. It names the
  fields the format drops, or states that everything is kept.
- Save to Files uses the system file exporter (one file per playlist); Share uses `ShareLink`
  with temporary files in the SDK's storage.
- Playlists that cannot be written are listed with the reason.

## OpenShareSyncView

- A "Sync in Background" switch (off by default) and the list of linked playlists with provider,
  status and last check. States: up to date, changes to review, synced with issues, source
  unavailable, rate limited, offline, playlist missing, failed.
- The sync button on a row checks the source. Additions alone are applied directly; anything that
  removes, reorders, renames or conflicts with local edits opens the review sheet.
- Review sheet: added, removed and moved songs, playlist detail changes (each can be switched
  off), and conflicts with a per-conflict choice (for example "Keep Removed" / "Add Back").
  Apply is disabled until every conflict is resolved. A notice explains when the source could not
  be read completely.
- Details sheet: source link, policy, background inclusion, songs that were not matched with
  "Retry", the playlist's history, and Unlink.
- The toolbar menu offers Sync All, Link a Playlist and Sync History.

After a URL transfer, the results screen (`OSTransferFinishedView`) shows a "Keep in Sync" switch
that turns background sync on for that playlist.

## OpenShareMergeView

- Selection: library playlists (numbered in the order chosen) and pasted playlist links.
- Preview: name, optional cover (`PhotosPicker`, when the destination stores covers and
  `.customArtwork` is enabled), order (original, title, artist), the two duplicate switches,
  duplicate groups with their evidence, "Different Versions" and "Possibly the Same Song" groups
  that stay separate unless the user chooses otherwise, songs that were not found, and the
  resulting song list.
- Save as New Playlist shows progress and ends on a confirmation with Open Playlist
  (`onOpenPlaylist`).
