# Privacy and security

This page states what data leaves the device when the SDK is used, what stays on it, how
credentials are stored, and how the SDK treats untrusted input (links, redirects, files).

Related pages: [Provider authorization](ProviderAuthorization.md), [File formats](FileFormats.md),
[Error handling](ErrorHandling.md).

## What leaves the device

The SDK makes network requests only for the following purposes.

| Request | Destination | Contents |
| --- | --- | --- |
| Spotify playlist retrieval | The public embed page (`open.spotify.com/embed/playlist/{id}`) and oEmbed (`open.spotify.com/oembed`) | No credentials; a plain browser request with a browser user agent. The playlist identifier only. |
| Apple Music retrieval | The public playlist page (`music.apple.com/…`) and the keyless iTunes Search API (`itunes.apple.com/search`) | No credentials. The playlist identifier; per-track search terms (title, artist, album) for enrichment. |
| Short-link expansion | The short link's host and the hosts it redirects to, restricted to hosts the claiming provider lists | A `HEAD` (or `GET`) request without cookies. Only the `Location` header is read. |
| Source cover download | The artwork URL the provider returned | A `GET` over https without cookies, credentials or an `Authorization` header, only from the artwork hosts (`*.scdn.co`, `*.spotifycdn.com`, `*.mzstatic.com`). |
| Artwork display in the interface | Artwork URLs from the provider and from the destination's catalog results | https image loads by SwiftUI's `AsyncImage`. |
| Catalog search | Whatever the host application's adapter contacts | Performed by the application's own code. The SDK passes the query text and the source track to the adapter. |

Catalog searches are the host application's requests: the SDK does not know or control where the
adapter sends them. Query text is built from track titles and artist names.

## What does not leave the device

- **No analytics or telemetry.** The package contains no analytics, crash reporting or usage
  tracking, and no request to any OpenShare-operated server. There is no such server.
- **No AI services.** Matching is done on the device with deterministic rules. No track data is
  sent to a machine-learning or language-model service.
- **No logging.** The package writes no log output. `OpenShareLogRedactor` is provided for
  applications that log on their own.
- **Transfer state** (documents, checkpoints, journals, history, picked covers) is stored only in
  `OpenShareStorage` on the device.
- **Third-party code.** The package has no dependencies.

## Credential storage

The built-in providers keep no credentials: they read public pages with plain browser requests,
so there is nothing to store. `OpenShareCredentialStore` exists for custom providers that need
sign-in. On Apple platforms the default is `OpenShareKeychainCredentialStore`:
generic-password Keychain items under the service `org.openshare.sdk.credentials`, accessible
after first unlock, this device only (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`), never
synchronized.

- Where the Security framework is unavailable (Linux), `OpenShareCredentialStores.platformDefault()`
  returns `OpenShareInMemoryCredentialStore`; credentials are then lost when the process ends.
- Credentials are never written to `OpenShareStorage`, to `.openshare` documents or to transfer
  checkpoints.
- Keychain errors report only the status code, never the item's contents.

The adapter's `OpenShareCatalogTrack.payload` **is** persisted in checkpoints and journals. Do not
put credentials or signed URLs in it.

## PKCE and state validation (custom providers only)

The built-in providers never sign in, so this section applies only to a custom provider that
implements OAuth Authorization Code with PKCE (RFC 7636), with no client secret:

- The code verifier is 64 characters drawn uniformly from the unreserved set using the system
  random number generator; the challenge is `BASE64URL(SHA256(verifier))` (method S256).
- `state` is 32 random bytes, base64url-encoded.
- The callback is accepted only when its scheme, host, port and path match the configured redirect
  URI, it carries no credentials, and its `state` equals the one sent, compared in constant time
  (`OpenSharePKCE.constantTimeEquals`). A missing or mismatching `state`, or an unexpected
  redirect, stops the sign-in.
- Authorization codes and tokens never appear in thrown errors or in descriptions of the internal
  request and token types.
- Token requests go only to the provider's own token endpoint and are never retried. API requests
  carrying the token go only to that provider's API host: a `next` page URL that is not https on
  that host is not followed.

## URL validation

A pasted string is accepted as a link only when all of the following hold (see
`OpenSharePlaylistResolver.detect(_:)`):

- After trimming, it is at most `OpenShareLimits.maxURLLength` (2 048) UTF-8 bytes.
- It contains no whitespace, control characters, backslashes or invisible format characters
  ("That doesn't look like a single link.").
- It is an `https` URL, or a provider URI such as `spotify:playlist:…`. `http` links are refused
  ("Only secure (https) links are accepted."). Schemes such as `file`, `javascript`, `data`,
  `ftp`, `blob`, `intent` and `content` are never passed to providers as URIs.
- It has no user name or password ("That link contains sign-in details, so it won't be opened.").
- It uses the default port (none, or 443).
- Its host is a plain DNS name, not an IP literal ("Links to numeric addresses aren't accepted.").
- A registered provider recognises it. Otherwise it is `unsupportedProvider(host:)`.

A bare "host/path" without a scheme is accepted only for hosts a registered provider lists.
Tracking parameters (`si`, `utm_*`, `feature`, `itsct`, `fbclid`, …) and the fragment are removed
from the stored link (`OpenSharePlaylistResolver.strippingTracking(_:)`). Detection is purely
syntactic: nothing is fetched while the user types.

## Redirect handling and host allow-listing

- **Short links** are expanded by hand, never by `URLSession`'s automatic redirects. At most
  `OpenShareLimits.maxRedirects` (5) redirects are followed. Each hop is validated before it is
  requested: https, default port, no credentials, a DNS host name, and a host that the provider
  which claimed the short link advertises in its `urlPatterns`. Loops are detected. The chain must
  end at a playlist link. No page content is parsed; only `Location` headers are read, and at most
  4 KB of a body is read when a `GET` is needed. The session used has no cookies, cache or stored
  credentials.
- **Authorized requests** (`OpenShareHTTPClient.send(_:allowedHosts:)`) must be https, on the
  default port, without credentials in the URL, to a host in the caller's allow-list. Redirects
  are never followed automatically: a 3xx response is returned to the caller, so an
  `Authorization` header cannot be forwarded to another host.
- **Downloads** (`OpenShareHTTPClient.fetch(_:maxBytes:allowedHostSuffixes:)`, used for source covers) are https only,
  send no cookies, credentials or `Authorization` header, follow redirects by hand with each hop
  validated, and return only a 2xx body within the size limit. Every hop must be on an artwork
  host (`OpenShareArtworkHosts`: `*.scdn.co`, `*.spotifycdn.com`, `*.mzstatic.com`); anything else
  is refused before it is requested.

## Timeouts

| Operation | Limit |
| --- | --- |
| Any request through `OpenShareHTTPClient` | 30 seconds (`maxRequestTimeout`) |
| A short-link request | 15 seconds per request |
| Retry backoff | Per `OpenShareRetryPolicy`; a `Retry-After` longer than `maxRetryAfter` (30 s) is not waited out |

## File size and count limits

| Limit | Value |
| --- | --- |
| Playlist file read into memory (`OpenShareLimits.maxFileBytes`) | 50 MB; the read itself is capped as well as the size check |
| Tracks per playlist (`maxTracksPerPlaylist`) | 20 000 |
| Playlists per file (`maxPlaylistsPerFile`) | 5 000 |
| Source cover download | 8 MB |
| Cover file picked from Files | 60 MB before decoding; the result is scaled to at most 1 024 pixels |
| Cover photo picked from Photos | 60 MB before decoding; the result is scaled to at most 1 024 pixels |

## Safe XML parsing

XML-based formats (OpenShare XML, XSPF) are read with `XMLParser` with external entity resolution
off, and any document that declares entities (`<!ENTITY`) is refused before parsing. Neither
external entities (XXE) nor entity-expansion attacks are processed. Apple Music library XML and
property lists are read with `PropertyListSerialization`.

## Path traversal prevention

- Files inside `OpenShareStorage` are addressed by SDK-generated names. A name that is empty,
  starts with a dot, or contains a path separator is refused.
- `OpenShareFileIO.write(_:toDirectory:filename:)` sanitizes the file name (no path separators,
  control characters, bidirectional overrides, leading dots or dashes, or reserved device names;
  length-capped), verifies that the final path is directly inside the chosen directory, writes to
  a temporary name first and never replaces an existing file.
- `OpenShareFileIO.read(_:)` accepts file URLs only and refuses directories.

## Imported documents

Reading a playlist file is parsing, nothing more:

- Documents contain no executable content, and nothing in a document is evaluated.
- The decoders (`OpenShareSerialization`, `OpenShareFileIO`, `OpenShareClient.read`) never open or
  fetch the URLs and file paths found in a file: track locations in M3U, PLS and XSPF, `Location`
  in an Apple Music library, artwork and source URLs. They are kept as metadata; only http(s)
  URLs are kept as URLs at all, and local paths are dropped.
- Validation rejects URLs that are not http or https or that contain credentials.
- Every decoded document is validated, not just `.openshare` ones: structure, URLs and
  credentials are checked at decode time, and a document that fails is refused. Nesting deeper
  than 64 levels is refused before parsing.
- The credential check covers free-text fields as well as metadata keys: a title, description,
  owner name or metadata value shaped like a credential (a credential key carrying a value, a
  bearer token, a JWT or a known token prefix) is refused, and the value never appears in the
  message.
- Importing a file does not start a transfer on its own; the user starts it from the link screen.
- The one place where a URL from a file is loaded is artwork display: when a file is opened in the
  official interface, the playlist's and tracks' artwork URLs are shown as images, loaded over
  https only. If the transfer is started and the destination stores covers, the playlist's cover
  is downloaded over https with the rules above. Track source URLs are never requested.

## Log redaction

The SDK does not log. For applications that log requests or errors themselves,
`OpenShareLogRedactor` removes secrets from text:

```swift
logger.debug("\(OpenShareLogRedactor.redact(responseText))")
logger.debug("\(OpenShareLogRedactor.redact(callbackURL))")
```

`redact(_:)` replaces bearer tokens, `Authorization` header values, and the values of
`access_token`, `refresh_token`, `id_token`, `token`, `code`, `client_secret`, `code_verifier`,
`state`, `password`, `secret`, `api_key`, `cookie`, `session` and `auth` in query strings, form bodies and JSON with
`OpenShareLogRedactor.placeholder` (`<redacted>`). The URL overload also removes a user name and
password. It errs on the side of removing too much.

`OpenShareError.wrap` never echoes an underlying error's text by default — the fallback receives
a generic message — and only a call site that opts in with `includeUnderlyingDetail: true` gets
the redacted detail (see [Error handling](ErrorHandling.md)).

`OpenShareError.userMessage` is safe to show and log: it never contains credentials, and messages
derived from network failures do not echo the underlying error text, which can contain a URL.

## Metadata retention and deleting history

Two settings decide how long playlist metadata from a provider is kept on the device:

- `OpenShareMetadataRetention` (per provider, `OpenShareProvider.metadataRetention`): `.allowed`
  means the generated document may be kept in SDK storage and exported by the user;
  `.transferOnly` means the document is only a working file, deleted when the transfer ends, and
  export is not offered. With `.transferOnly`, the checkpoint and history of a fully successful
  transfer are also removed when its interface is dismissed. The built-in providers use
  `.allowed`.
- `OpenShareDocumentRetention` (per application, `OpenShareTransferOptions.documentRetention`):
  `.keep` or `.deleteWhenFinished`.

Users and applications can delete what is stored:

- In `OpenShareHistoryView`: **Delete Generated File**, **Remove from History**, and **Clear**
  (all history and generated files).
- In code: `OpenShareClient.deleteDocument(forTransfer:)` and `deleteTransfer(id:)`.
- Signing out of Spotify: `OpenShareClient.signOut(of: .spotify)` removes the stored tokens.

Deleting history never changes playlists in the destination application.

Storage is also capped automatically: at most 200 history entries and 50 finished transfer
sessions are kept (sessions that can still resume are never pruned), and generated documents and
picked covers with no session or history entry left are removed when a transfer finishes and
when a client starts.

## What access control does not do

Swift access control keeps the transfer engine, the view models and the internal screens out of
reach of code that links against the package as built. It is an API boundary, not a security
boundary: anyone who has the source can modify the SDK and build a variant that behaves
differently. The protections on this page defend users against hostile input and accidental
leaks; they do not make a modified build trustworthy.
