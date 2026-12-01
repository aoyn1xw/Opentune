# Error handling

Every error the SDK raises is an `OpenShareError`. This page lists each case, when it is thrown and
how to handle it, and explains which errors end a whole transfer and which affect a single track.

Related pages: [Troubleshooting](Troubleshooting.md), [Transfer lifecycle](TransferLifecycle.md),
[Provider authorization](ProviderAuthorization.md).

## OpenShareError

```swift
public enum OpenShareError: Error, Hashable, Sendable, LocalizedError
```

Inside the official interface, errors are shown to the user by the SDK; the application does not
need to present them. An application handles `OpenShareError` when it calls `OpenShareClient`
directly (history, files, headless transfers) and when it reads `failureMessage` or per-track
failures from a result.

| Case | Meaning | Thrown when | Suggested handling |
| --- | --- | --- | --- |
| `invalidURL(reason:)` | The input is not a URL the SDK will open. | The link is empty, too long, not a single link, not `https`, contains credentials, uses a non-default port or a numeric address; a provider link is incomplete; a short link leads off the provider's hosts, loops, redirects too often or does not end at a playlist; a request or file URL is not acceptable. | Show `userMessage`; ask for the full playlist link. |
| `unsupportedProvider(host:)` | A well-formed link whose host no registered provider handles. | `detect` / `resolve` on a link from another site. | Tell the user which services are supported (`OpenShareClient.supportedProvidersDescription`). |
| `notAPlaylist(reason:)` | A supported provider's link that does not point to a playlist. | A track, artist, album (Spotify), station, Liked Songs and similar links. | Show `userMessage`; it explains what to share instead. |
| `authorizationRequired(provider:)` | The provider needs the user to sign in. | A custom provider that requires sign-in was called without authorization. The built-in providers never throw this: their `authorizationRequirement` is `.none`. | Call `OpenShareClient.authorize(_:using:)`, then retry. |
| `authorizationDenied(provider:)` | The user or the system refused access. | A custom provider's sign-in was declined by the user or the system. | Explain that access is needed; for a permission prompt, point to Settings. |
| `authorizationCancelled` | The user dismissed the sign-in. | The web authentication sheet was closed. | Do nothing; the official interface stays on the link screen without an error. |
| `providerUnavailable(provider:reason:)` | The provider cannot be used in this build or on this account. | The provider is not registered; a provider's page layout changed and it cannot read the link; a custom provider cannot be authorized in this build. | Show `reason` (it is the `userMessage`). Offer file import. |
| `rateLimited(retryAfterSeconds:)` | The service asked to slow down, for longer than the SDK waits. | HTTP 429 whose `Retry-After` exceeds the retry policy's limit or after retries ran out; a catalog adapter throws it. | Retry later; honour `retryAfterSeconds` when present. |
| `network(String)` | A transient network or server failure. | Offline, timeout, connection lost, HTTP 5xx, an unreadable response. | Retry. |
| `notFound(String)` | The named thing does not exist or is not served. | A playlist or album 404; a dead short link; a missing file; a playlist with no transferable track. | Show `userMessage`. |
| `privateOrInaccessible(String)` | The item exists but this account may not read it. | A private playlist page (Spotify answers 401/403 for a private or deleted playlist); a library playlist from another Apple Music account. | Use a file instead: a Spotify account-data export or an Apple Music XML export. |
| `unsupportedFormat(String)` | A file format the SDK cannot read or write, or an operation a provider does not offer. | Unrecognised file content; encoding a read-only format; `summary(for:)` on a provider without `.summaries`; a provider's page layout changed (the message names the service and offers file import). | Offer another format (see `OpenShareFileFormat`) or a playlist file. |
| `malformedFile(String)` | A file of a known format that cannot be parsed. | Truncated or damaged content; a folder instead of a file; an empty file. | Show `userMessage` ("The file couldn't be read: …"). |
| `fileTooLarge(limitBytes:)` | The input exceeds a size limit. | A playlist file over `OpenShareLimits.maxFileBytes`; a download larger than its limit. | Tell the user the limit. |
| `validationFailed([String])` | A document failed validation; each message names a problem. | Invalid documents; credential-looking metadata keys when encoding; too many playlists or tracks in a file; an integrity mismatch when `requiresValidIntegrity` is set. | Show the messages; fix the document. |
| `destination(String)` | The destination adapter reported a failure. | Any non-`OpenShareError` thrown by the adapter; a name conflict under `.fail`; the default `deletePlaylist(id:)`. | The message is the adapter's; fix the adapter or the library state. |
| `storage(String)` | The SDK could not read or write its own storage or the Keychain. | Checkpoint, journal, document or artwork writes fail; the Keychain refuses a request; an export file cannot be written. | Check free space and file permissions. |
| `transferNotFound(id:)` | No transfer with that identifier is stored. | `resumeTransfer` or `.transfer(id:)` for a deleted or unknown transfer. | Refresh the history list. |
| `invalidState(String)` | The operation is not valid in the transfer's current state. | Retrying while nothing failed, choosing a match while a run is active, starting a finished transfer, transferring the same playlist twice at once, a sign-in already in progress. | Usually a programming or timing issue; show `userMessage` and let the user try again. |
| `cancelled` | The operation was cancelled. | Task cancellation mapped by `OpenShareError.wrap`; unconverted files in a cancelled batch conversion. | No message is needed. |
| `unsupportedOperation(String)` | The destination does not offer what the feature needs. | The destination does not adopt `OpenSharePlaylistLibrary`; it adopts it but keeps the default `replaceTracks` or `updatePlaylist`; linking an album for sync. | Show `userMessage`; hide the feature for that destination. |
| `exportFailed(String)` | A playlist could not be exported. | Encoding fails, temporary share files cannot be written, the file exporter reports an error. | Show `userMessage`; other playlists in the same export are unaffected. |
| `syncLinkNotFound(id:)` | No sync link with that identifier. | The link was removed while a sheet was open. | Refresh the list. |
| `syncConflictsUnresolved(count:)` | Conflicts have no resolution. | `applySync` with a plan whose conflicts have neither a decision nor a policy suggestion. | Ask the user to choose. |
| `syncFailed(String)` | A sync write failed and the playlist is unchanged. | `replaceTracks` threw or the read-back did not match and the previous contents were restored or never changed. | Show `userMessage` ("The playlist wasn't changed. …"); retry later. |
| `destinationPlaylistMissing(name:)` | The linked playlist no longer exists. | The user deleted it in the host app. | Offer to unlink. |
| `mergeFailed(String)` | The merged playlist could not be saved. | Creating, filling or verifying the new playlist failed; the new playlist was deleted when the destination supports rollback. | Show `userMessage`. |
| `nothingToMerge` | There is nothing to save. | Fewer than two sources or no matched song. | Ask for more sources. |

Adding cases to `OpenShareError` is source-breaking for an exhaustive `switch` in an application;
include a `default` branch.

## `userMessage`

`userMessage` is a sentence that is safe to show to users and never contains credentials. It is
also the `errorDescription`, so `error.localizedDescription` returns it.

```swift
do {
    let document = try await client.read(fileURL)
    // …
} catch let error as OpenShareError {
    show(error.userMessage)
} catch {
    show(OpenShareError.wrap(error).userMessage)
}
```

Messages are written in English in the source. They are not localized by the package.

Examples: `.unsupportedProvider(host: "example.com")` gives "Links from example.com aren't
supported."; `.fileTooLarge(limitBytes: 52_428_800)` gives "The file is larger than the 50 MB
limit."; `.rateLimited(retryAfterSeconds: 12)` gives "The service asked to slow down. Try again in
12 seconds."

## `OpenShareError.wrap`

```swift
public static func wrap(
    _ error: any Error, fallback: (String) -> OpenShareError = { .network($0) }, includeUnderlyingDetail: Bool = false
) -> OpenShareError
```

Maps any error to an `OpenShareError`:

- An `OpenShareError` is returned unchanged.
- `CancellationError` and `URLError.cancelled` become `.cancelled`.
- Other `URLError`s become `.network` with a fixed message (offline, timed out, or "Couldn't reach
  the service. Try again."). The underlying error text is not echoed, because it can contain the
  request URL.
- Anything else goes to `fallback` with a generic message ("The operation couldn't be completed.")
  by default. The underlying error's text is never echoed unless the call site opts in with
  `includeUnderlyingDetail: true`, in which case it is passed through `OpenShareLogRedactor`
  first. The SDK uses `.destination` as the fallback for adapter errors, `.storage` for storage
  errors and `.malformedFile` for file errors.

Use the same pattern in an adapter or a provider to keep cancellation intact:

```swift
do {
    return try await service.search(text)
} catch {
    throw OpenShareError.wrap(error)   // cancellation stays cancellation; URL errors become .network
}
```

## Whole transfer or single track

**Errors that end the whole transfer** (status `failed`, `failureMessage` set, no further tracks
processed):

- Anything thrown while connecting to the provider or retrieving the playlist.
- A document that cannot be validated, written or read back.
- Errors from `playlists()` or `createPlaylist(_:)`, including the name conflict under `.fail`.
- Errors from `playlists()` or `trackIDs(inPlaylist:)` during recovery, and from
  `commit(playlistID:)`.
- `storage` errors from writing the checkpoint or journal.
- No track could be committed.

In the headless API these are not thrown from `transfer(...)`; they are reported in the result
(`outcome == .failed`, `failureMessage`). Only problems that prevent a transfer from starting are
thrown: link resolution errors, an invalid document, a duplicate running transfer.

**Errors that affect one track** (that track ends in the Error state; the transfer continues):

- A catalog search that keeps failing: `rateLimited` gives reason `providerRestriction`;
  `network` and other errors give `networkFailure`.
- A match that is not accepted: `notFound`, `ambiguousMatch`, `unavailable`, `unsupportedTrack`.
- An error from `insert(_:at:intoPlaylist:)`: `insertionFailed`, with the error's `userMessage`.

**Cancellation** ends the run with status `cancelled`, not `failed`.

See [Transfer lifecycle](TransferLifecycle.md#failures) and
[Transfer results](TransferResults.md#opensharetrackfailurereason).

## Limits

`OpenShareLimits` protects against oversized or hostile inputs.

| Constant | Value | Applies to |
| --- | --- | --- |
| `maxFileBytes` | 50 MB (`50 * 1024 * 1024`) | Largest playlist file read into memory. Larger files throw `fileTooLarge`. |
| `maxTracksPerPlaylist` | 20 000 | Most tracks in one playlist. Providers stop reading there; decoding a file with more throws `validationFailed`. |
| `maxPlaylistsPerFile` | 5 000 | Most playlists read from one file; more throws `validationFailed`. |
| `maxURLLength` | 2 048 | Longest input accepted as a playlist link, in UTF-8 bytes. |
| `maxRedirects` | 5 | Most redirects followed when expanding a short link or downloading artwork. |
| `maxArtworkDimension` | 1 024 | Longest edge, in pixels, of custom playlist artwork handed to a destination. |
| `maxSyncHistoryEntries` | 200 | Sync history entries kept; older ones are dropped. |
| `maxSyncLinks` | 500 | Sync links kept. |
| `maxMergeSources` | 20 | Playlists and links in one merge. |

Other fixed limits in the source: 30 seconds per HTTP request,
15 seconds per short-link request, 8 MB for a downloaded source cover, and at most 200 listed
validation issues.

## Sync outcomes

Sync failures are also stored on the link so they can be shown without an alert:
`OpenShareSyncLink.lastOutcome` (`OpenShareSyncOutcome`) and `lastMessage`.

| Outcome | From |
| --- | --- |
| `inaccessible` | `notFound`, `privateOrInaccessible`, `authorizationRequired`, `authorizationDenied`, `notAPlaylist`, `providerUnavailable` |
| `rateLimited` | `rateLimited` |
| `offline` | `network` |
| `destinationMissing` | `destinationPlaylistMissing` |
| `failed` | Everything else, including `syncFailed` |
