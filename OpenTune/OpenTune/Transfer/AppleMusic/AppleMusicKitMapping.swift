import Foundation
import MusicKit
import OpenTuneCore

// MusicKit → OpenTuneCore mirrors, and MusicKit errors → `TransferError`.
// Read-only: nothing here adds to, edits or removes anything in the user's library.

enum AppleMusicKitMapping {
    static func rating(_ rating: ContentRating?) -> AppleMusicContentRating? {
        switch rating {
        case .explicit: return .explicit
        case .clean: return .clean
        default: return nil
        }
    }

    /**
     * The catalog id of a library item, read from its play parameters.
     * MusicKit doesn't document a `catalogID` property; the encoded play
     * parameters of library items carry "catalogId" when the item is also in
     * the catalog. Anything else (absent key, not a number) yields nil.
     */
    static func catalogID(_ parameters: PlayParameters?) -> String? {
        guard let parameters, let data = try? JSONEncoder().encode(parameters),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let raw = (object["catalogId"] as? String) ?? (object["catalogId"] as? NSNumber)?.stringValue
        guard let raw, AppleMusicNormalizer.isCatalogId(raw) else { return nil }
        return raw
    }

    static func record(_ song: MusicKit.Song) -> AppleMusicTrackRecord {
        AppleMusicTrackRecord(
            id: song.id.rawValue, title: song.title, artistName: song.artistName, albumTitle: song.albumTitle,
            durationSeconds: song.duration, isrc: song.isrc, releaseDate: song.releaseDate,
            contentRating: rating(song.contentRating), url: song.url, isMusicVideo: false,
            catalogId: catalogID(song.playParameters)
        )
    }

    static func record(_ video: MusicVideo) -> AppleMusicTrackRecord {
        AppleMusicTrackRecord(
            id: video.id.rawValue, title: video.title, artistName: video.artistName, albumTitle: video.albumTitle,
            durationSeconds: video.duration, isrc: video.isrc, releaseDate: video.releaseDate,
            contentRating: rating(video.contentRating), url: video.url, isMusicVideo: true,
            catalogId: catalogID(video.playParameters)
        )
    }

    static func record(_ track: Track) -> AppleMusicTrackRecord {
        switch track {
        case let .song(song): return record(song)
        case let .musicVideo(video): return record(video)
        @unknown default:
            return AppleMusicTrackRecord(
                id: track.id.rawValue, title: track.title, artistName: track.artistName, albumTitle: track.albumTitle,
                durationSeconds: track.duration, isrc: track.isrc, releaseDate: track.releaseDate,
                contentRating: rating(track.contentRating), url: track.url, catalogId: catalogID(track.playParameters)
            )
        }
    }

    static func record(_ entry: Playlist.Entry) -> AppleMusicTrackRecord {
        var isVideo = false
        var itemID = entry.id.rawValue
        var catalog = catalogID(entry.playParameters)
        switch entry.item {
        case let .song(song)?:
            itemID = song.id.rawValue
            catalog = catalog ?? catalogID(song.playParameters)
        case let .musicVideo(video)?:
            isVideo = true
            itemID = video.id.rawValue
            catalog = catalog ?? catalogID(video.playParameters)
        default:
            break
        }
        return AppleMusicTrackRecord(
            id: itemID, title: entry.title, artistName: entry.artistName, albumTitle: entry.albumTitle,
            durationSeconds: entry.duration, isrc: entry.isrc, releaseDate: entry.releaseDate,
            contentRating: rating(entry.contentRating), url: entry.url, isMusicVideo: isVideo, catalogId: catalog
        )
    }

    /** An http(s) artwork URL; library artwork can use a private scheme that only MusicKit's views can load. */
    static func artworkURL(_ artwork: MusicKit.Artwork?, size: Int = 600) -> String? {
        guard let url = artwork?.url(width: size, height: size), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        return url.absoluteString
    }

    static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    /** Every item of [first] and the batches after it, up to [cap] items, checking for cancellation. */
    static func collectAll<T>(_ first: MusicItemCollection<T>?, cap: Int, batchLimit: Int? = nil) async throws -> [T] {
        guard var page = first else { return [] }
        var items = Array(page.prefix(cap))
        while items.count < cap, page.hasNextBatch {
            try Task.checkCancellation()
            guard let next = try await page.nextBatch(limit: batchLimit), !next.isEmpty else { break }
            items.append(contentsOf: next.prefix(cap - items.count))
            page = next
        }
        return items
    }

    static let catalogServiceReason = String(localized: """
        Apple Music catalog requests aren't enabled for this build of OpenTune (the MusicKit app service must be \
        turned on for its App ID). You can still import from your library or from an exported playlist file.
        """)

    /** A readable `TransferError` for anything MusicKit threw. */
    static func transferError(_ error: Error, what: String = String(localized: "This item")) -> TransferError {
        if let error = error as? TransferError { return error }
        if error is CancellationError { return .cancelled }
        switch MusicAuthorization.currentStatus {
        case .denied, .restricted: return .authorizationDenied(provider: .appleMusic)
        case .notDetermined: return .notAuthorized(provider: .appleMusic)
        default: break
        }
        if let token = error as? MusicTokenRequestError {
            switch token {
            case .permissionDenied, .userTokenRevoked:
                return .authorizationDenied(provider: .appleMusic)
            case .userNotSignedIn:
                return .providerUnavailable(provider: .appleMusic, reason: String(localized: "Sign in to Apple Music in Settings, then try again."))
            case .privacyAcknowledgementRequired:
                return .providerUnavailable(provider: .appleMusic, reason: String(localized: "Open the Music app once and accept Apple Music's privacy notice, then try again."))
            case .developerTokenRequestFailed:
                return .providerUnavailable(provider: .appleMusic, reason: catalogServiceReason)
            default:
                return .network(String(localized: "Apple Music couldn't be reached. Try again shortly."))
            }
        }
        if let request = error as? MusicDataRequest.Error {
            switch request.status {
            case 401, 403: return .providerUnavailable(provider: .appleMusic, reason: catalogServiceReason)
            case 404: return .notFound(what)
            case 429: return .rateLimited(retryAfterSeconds: nil)
            default:
                let detail = nonEmpty(request.detailText) ?? nonEmpty(request.title) ?? ""
                return .network(String(localized: "Apple Music returned an error\(detail.isEmpty ? "" : ": \(detail)")."))
            }
        }
        if let url = error as? URLError {
            if url.code == .cancelled { return .cancelled }
            return .network(String(localized: "Couldn't reach Apple Music. Check your connection and try again."))
        }
        return .network(String(localized: "Apple Music couldn't finish the request: \(error.localizedDescription)"))
    }
}
