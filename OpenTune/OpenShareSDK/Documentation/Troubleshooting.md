# Troubleshooting

Each entry lists a symptom (usually the message the user sees), its cause and the fix. Messages
are quoted from the source.

Related pages: [Error handling](ErrorHandling.md), [Provider authorization](ProviderAuthorization.md),
[Transfer lifecycle](TransferLifecycle.md).

## Links

### "Links from example.com aren't supported."

**Cause.** `OpenShareError.unsupportedProvider(host:)`: the link is well formed, but no registered
provider handles its host. Either the service is not supported, or its provider was not passed in
`OpenShareConfiguration.providers`.

**Fix.** Check the providers array. For Spotify, confirm that the provider is actually registered:
OpenTune registers `SpotifyProvider` only when a valid client id is configured. The link screen's
caption ("Supports … playlist links.") lists what is registered.

### "Only secure (https) links are accepted."

**Cause.** The link starts with `http://`.

**Fix.** Paste the `https` link. Bare links such as `open.spotify.com/playlist/…` are accepted for
hosts of registered providers.

### "That doesn't look like a single link."

**Cause.** The pasted text contains whitespace, control characters or a backslash, for example a
sentence with a link in it.

**Fix.** Paste only the link.

### "That's a link to an album on Spotify, not a playlist. In Spotify, use Share › Copy link to playlist."

**Cause.** `OpenShareError.notAPlaylist`: Spotify album, track, artist, show and episode links are
not playlists. `SpotifyProvider` does not transfer albums.

**Fix.** Share a playlist. (Apple Music album links are supported by `AppleMusicProvider`.)

### "Spotify's Liked Songs can't be opened from a link. Add the songs to a playlist in Spotify and share that instead."

**Cause.** Liked Songs is not a playlist the Web API serves by link.

**Fix.** Copy the songs to a playlist in Spotify, or import `YourLibrary.json` from a Spotify
account data export (it becomes a "Liked Songs" playlist).

### A short link cannot be expanded

Messages:

- "That short link leads to a site that isn't supported, so it wasn't followed."
- "That short link doesn't lead to a playlist. Open it in a browser and copy the full playlist link instead."
- "That short link redirects too many times." / "That short link redirects in a loop."
- "The short link couldn't be opened (HTTP 403). Copy the full playlist link instead."
- "That short link couldn't be found."

**Cause.** Short links (`spotify.link`, `spotify.app.link`) are expanded by following redirects by
hand. Each hop must be https on a host the provider lists, at most five redirects are followed, and
the chain must end at a playlist link. No page content is parsed, so a short link that answers
with a web page instead of a redirect cannot be expanded.

**Fix.** Open the short link in a browser and paste the full `https://open.spotify.com/playlist/…`
link.

## Spotify

### "Spotify sign-in isn't set up in this app. You can import a Spotify account data export or a playlist file instead."

**Cause.** `OpenShareSpotifyConfiguration.isValid` is false: the client id is empty or not ASCII
letters and digits, or the redirect URI is `http`, `localhost` or malformed.

**Fix.** Supply your Spotify app's client id and a custom-scheme or https redirect URI. In
OpenTune, set the `SPOTIFY_CLIENT_ID`, `SPOTIFY_ACCESS_MODE` and (optionally)
`SPOTIFY_REDIRECT_URI` build settings.

### HTTP 403: "This app's Spotify access is in development mode, and this Spotify account isn't on the app's allowlist…"

**Cause.** The Spotify app is in development mode and the signed-in account is not one of its
allowlisted users. Spotify lets such a user log in but answers every API call with 403. The SDK
reports `OpenShareError.providerUnavailable`; when this happens during sign-in, it also discards
the new sign-in.

**Fix.** Add the account under the app's users in the Spotify developer dashboard, or obtain
extended quota for the app. Users can transfer from a Spotify account data export or a playlist
file meanwhile.

### HTTP 403: "This Spotify playlist is private or not available to this account."

**Cause.** `OpenShareError.privateOrInaccessible`. Spotify serves a playlist's tracks only to a
user who owns or collaborates on it. A public link does not guarantee API access.

**Fix.** Sign in with the account that owns the playlist, have the owner add the user as a
collaborator, or copy the songs into a playlist of the user's own. Otherwise use a file.

### HTTP 404: "This Spotify playlist (playlists made by Spotify may not be available to third-party apps; …) couldn't be found."

**Cause.** `OpenShareError.notFound`. Spotify answers 404 for some editorial and algorithmic
playlists, which the Web API no longer serves to third-party apps, even though the link opens in
Spotify. It also answers 404 for playlists that were deleted.

**Fix.** In Spotify, add the songs to a playlist of the user's own and share that, or import a
Spotify account data export or a playlist file.

### "Spotify sign-in couldn't be verified, so it was stopped for your safety. Please try again."

**Cause.** The sign-in callback did not reach the configured redirect URI, or its `state` was
missing or different. Usually the redirect URI in the Spotify dashboard and the one in
`OpenShareSpotifyConfiguration` do not match exactly.

**Fix.** Make the two redirect URIs identical (scheme, host, path).

### "Signing in with this app's web redirect needs a newer system version."

**Cause.** The redirect URI is `https` and the system is older than iOS 17.4 / macOS 14.4.

**Fix.** Use a custom-scheme redirect URI, or raise the deployment target.

### "The service asked to slow down. Try again in N seconds."

**Cause.** `OpenShareError.rateLimited`: Spotify answered 429 with a `Retry-After` longer than
the SDK waits (30 seconds), or the retries ran out. In development mode this can also be the
developer account's quota.

**Fix.** Wait and retry. From the results screen, **Retry Transfer** starts over from the
provider.

### "Connect Spotify to continue." after having signed in before

**Cause.** `OpenShareError.authorizationRequired`: the refresh token expired or was revoked, so
the stored sign-in was discarded.

**Fix.** Sign in again.

## Apple Music

### "Apple Music lookups need the MusicKit App Service enabled for this app's bundle identifier."

**Cause.** MusicKit could not obtain a developer token for the app (`developerTokenRequestFailed`,
or HTTP 401/403 naming the token).

**Fix.** In the Apple Developer account, open the App ID for the bundle identifier and enable
**MusicKit** under App Services. Make sure the build is signed with that bundle identifier.

### "This app hasn't declared why it needs Apple Music access (NSAppleMusicUsageDescription), so it can't ask for it."

**Cause.** The Info.plist has no `NSAppleMusicUsageDescription`. The SDK refuses to ask for
permission because the system terminates an app that asks without the key.

**Fix.** Add the key with a sentence that explains the use.

### "Apple Music access is turned off for this app. Turn it on in Settings."

**Cause.** The user denied the permission earlier.

**Fix.** The user enables Media & Apple Music access for the app in Settings. The app cannot ask
again.

### "Apple Music access is restricted on this device, for example by Screen Time or a device management profile."

**Cause.** MusicKit reports the restricted status.

**Fix.** Outside the app's control; the restriction must be lifted on the device.

### "This Apple Music playlist (shared from the GB store, whose catalog may differ from yours) couldn't be found."

**Cause.** The playlist or album is not in the user's storefront, or was removed.

**Fix.** None in the app; catalogs differ by region.

### "This playlist from a personal Apple Music library is private or not available to this account."

**Cause.** A `/library/playlist/p.…` link only works for the account whose library it came from.

**Fix.** Share the playlist publicly from Apple Music (which gives a `pl.u-…` link), or open the
library link on the owner's device.

### "Sign in to Apple Music in Settings, then try again." / "Open the Music app once and accept Apple Music's privacy notice, then try again."

**Cause.** MusicKit reports that no user is signed in, or that the privacy acknowledgement is
pending.

**Fix.** As the message says.

## Matching and results

### "None of the songs could be matched in <destination>." (Transfer Failed, no playlist created)

**Cause.** No track reached Done. Typical reasons: the adapter's `searchCatalog(_:)` returns
nothing for the queries, returns tracks with missing or unusable titles and artists, or every
result is capped (for example all marked `isUnofficial` with other disagreements).

**Fix.** Log what the adapter returns for a known song. Check that `title` and `artists` are
filled in, that `artists` contains individual names, and that `durationMs` is in milliseconds.
Print `OpenShareMatchingEngine.queries(for:)` for a source track to see the query text. Use
`OpenShareClient.match` to inspect classifications and reasons outside a transfer.

### Many songs fail with "Several versions were found and none was a reliable match."

**Cause.** `ambiguousMatch`: candidates exist, but none could be accepted automatically. Common
causes are missing durations in catalog results, or a catalog that returns several uploads of the
same song.

**Fix.** Supply `durationMs`, `isrc` and `album` from the adapter where the catalog has them. Mark
non-official uploads with `isUnofficial`. Users can resolve the remaining songs with
**Choose Match** (capability `.manualReview`).

### "A likely match was found and needs your confirmation."

**Cause.** The match is high confidence but the policy does not accept it
(`matchingPolicy.acceptsHighConfidence` is false, as in `.strict`).

**Fix.** Intended behaviour under a strict policy; the user confirms with **Choose Match**.

### "<destination> doesn't allow the same song twice in a playlist."

**Cause.** The source playlist repeats a song and the destination does not declare
`.duplicateTracks`.

**Fix.** Declare `.duplicateTracks` if the library can hold repeats; otherwise this is the correct
report.

### "<destination> didn't keep this song in the playlist."

**Cause.** `insert` returned without throwing, but `trackIDs(inPlaylist:)` did not include the
track at the end of the run.

**Fix.** Make `insert` persist before returning, and make `trackIDs(inPlaylist:)` return the same
identifiers as `OpenShareCatalogTrack.id`.

### The new playlist is called "Name (2)"

**Cause.** A playlist with that name already exists and the conflict policy is `.uniqueName` (the
default). Existing playlists are never modified.

**Fix.** Choose `.allowSameName` to create a second playlist with the same name, or let the user
type a different name.

### "A playlist named “Name” already exists."

**Cause.** The conflict policy is `.fail`.

**Fix.** The user types a different name, or use another conflict policy.

### "This playlist is already being transferred."

**Cause.** A transfer of the same playlist into the same destination is running.

**Fix.** Wait for it, or cancel it.

### "The transfer is finishing. Retry the failed songs when it is done."

**Cause.** Retry was pressed after matching had ended but before the run finished.

**Fix.** Retry from the results screen.

## Interrupted transfers

### A transfer stopped when the app was closed

**Cause.** Transfers run only while the app is running. Nothing continues in the background. When
the app is terminated, the transfer stops at its last checkpoint and journal entry.

**Fix.** Open the transfer interface or `OpenShareHistoryView`: the transfer is listed as
interrupted, and **Resume** continues with the songs that were not transferred yet, into the same
playlist. In code: `OpenShareClient.resumableTransfers()` and
`OpenShareTransferSource.transfer(id:)`.

### An interrupted transfer is not listed

**Causes.**

- The capability `.resumeInterrupted` is not enabled (link screen only).
- The transfer belongs to a different destination identity; the interface lists only transfers
  whose `destination` equals the configuration's `destination.identity`. Changing the identity's
  `id` or `displayName` between versions hides older transfers.
- The configuration uses a different `OpenShareStorage` root.
- The transfer stopped before its first checkpoint (before the document was generated; for a file
  transfer, before the playlist was created). Nothing was created in the destination; start it
  again.

### "That transfer no longer exists."

**Cause.** `OpenShareError.transferNotFound`: the transfer was deleted from history.

**Fix.** Refresh the list.

### The playlist was deleted before resuming

**Behaviour.** On resume the SDK notices that the playlist is gone, queues every song again and
creates a new playlist.

## Files and export

### "Export OpenShare File" is not shown

**Causes.**

- The capability `.documentExport` is not enabled.
- The generated document was not retained: `documentRetention` is `.deleteWhenFinished`, the
  provider's `metadataRetention` is `.transferOnly`, or the file was deleted
  (**Delete Generated File**, `deleteDocument(forTransfer:)`).

**Fix.** Use `.keep` and a provider that allows retention. If the action was shown and the file
disappeared meanwhile, the user sees "The OpenShare file for this transfer is no longer stored."

### "This file isn't a playlist format OpenShare can read."

**Cause.** `OpenShareError.unsupportedFormat`: no codec recognised the content.

**Fix.** Use one of the formats in [File formats](FileFormats.md). A Spotify data export is a zip;
extract it and open `Playlist1.json`.

### "The file couldn't be read: …"

**Cause.** `OpenShareError.malformedFile`: the format was recognised but the content is damaged,
truncated or empty; or an XML file declares entities, which are refused.

**Fix.** Export the file again from its source.

### "The file is larger than the 50 MB limit."

**Cause.** `OpenShareError.fileTooLarge`.

**Fix.** Split the file.

### An exported M3U or PLS file has fewer tracks

**Cause.** M3U and PLS entries need a media location. Tracks without a source URL are left out;
no URL is made up. The loss report says how many.

**Fix.** Use a format that does not require locations: `.openshare`, JSON, CSV, XSPF.

### "Documents must not contain credentials; remove this key."

**Cause.** Playlist or track `metadata` has a key that looks like a credential (`token`,
`password`, `apiKey`, …).

**Fix.** Remove the key. Documents must never carry credentials.

### "The file doesn't contain any songs."

**Cause.** The file was read, but its first playlist has no tracks.

## Build and integration

### `OpenShareTransferView` is not found

**Cause.** The target imports `OpenShareCore` instead of `OpenShare`, or links only
`OpenShareApple`.

**Fix.** Add the `OpenShare` product and `import OpenShare`.

### `AppleMusicProvider` is not found

**Cause.** `OpenShareApple` is not linked or imported, or the platform has no MusicKit.

**Fix.** Add the `OpenShareApple` product and `import OpenShareApple`.

### `onCompletion` is not called

**Causes.** The transfer has not reached a terminal state (it was interrupted and not resumed), or
its completion was already delivered in an earlier session; later changes arrive through
`onResultUpdated`.

### The playlist does not appear in the app after a transfer

**Cause.** The adapter wrote to the store, but the app's views read from a cache.

**Fix.** Refresh in `onCompletion` (and `onResultUpdated`), or implement `commit(playlistID:)` to
refresh derived state.
