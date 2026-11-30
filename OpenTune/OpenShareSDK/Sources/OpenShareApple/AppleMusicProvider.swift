// OpenShareApple previously held the MusicKit-based Apple Music provider
// (`AppleMusicProvider` + `MusicKitAuthenticator`). It was removed 2026-11-30 when
// the transfer flow went credential-free: Apple Music playlists are now read from
// their public page by `AppleMusicPageProvider` in OpenShareCore — no developer
// token, no MusicKit App Service, no user permission, no sign-in.
//
// This file stays (comment-only) so the `OpenShareApple` target still has a source
// and `Package.swift` keeps building unchanged. The product itself can be removed
// from `Package.swift` and the Xcode project at the Mac gate; nothing in the app
// imports it anymore (verified: `import MusicKit` existed only here, and playback
// is YouTube/Innertube-based, not MusicKit).
