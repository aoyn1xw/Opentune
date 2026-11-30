import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * A small InnerTube (youtubei) client, the same calls the Android app makes:
 * pages and search as the music.youtube.com web client, streams from the
 * device clients that answer with plain URLs (no player JavaScript, no
 * signature to solve).
 */
public actor Innertube {
    public static let shared = Innertube()

    public struct PlayerClient: Sendable {
        let name: String
        let version: String
        let id: String
        let userAgent: String
        var osName: String?
        var osVersion: String?
        var deviceMake: String?
        var deviceModel: String?
        var androidSdkVersion: Int?

        /** iPhone YouTube: answered without a login, a token or a signature, and it serves AAC. */
        static let iosLegacy = PlayerClient(
            name: "IOS", version: "20.10.4", id: "5",
            userAgent: "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            osName: "iPhone", osVersion: "18.3.2.22D82", deviceMake: "Apple", deviceModel: "iPhone16,2"
        )
        static let ios = PlayerClient(
            name: "IOS", version: "21.26.4", id: "5",
            userAgent: "com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)",
            osName: "iPhone", osVersion: "18.3.2.22D82", deviceMake: "Apple", deviceModel: "iPhone16,2"
        )
        static let iosRecent = PlayerClient(
            name: "IOS", version: "21.29.1", id: "5",
            userAgent: "com.google.ios.youtube/21.29.1 (iPhone16,2; U; CPU iOS 18_5 like Mac OS X;)",
            osName: "iPhone", osVersion: "18.5.22F70", deviceMake: "Apple", deviceModel: "iPhone16,2"
        )
        /** The Quest's YouTube app: unciphered too. Must stay at 1.65.x or older (newer ones are SABR-only). */
        static let androidVR = PlayerClient(
            name: "ANDROID_VR", version: "1.65.10", id: "28",
            userAgent: "com.google.android.apps.youtube.vr.oculus/1.65.10 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip",
            osName: "Android", osVersion: "12L", deviceMake: "Oculus", deviceModel: "Quest 3", androidSdkVersion: 32
        )
        static let android = PlayerClient(
            name: "ANDROID", version: "20.10.38", id: "3",
            userAgent: "com.google.android.youtube/20.10.38 (Linux; U; Android 14) gzip",
            osName: "Android", osVersion: "14", androidSdkVersion: 34
        )
    }

    /** A stream ready for AVPlayer: where it is and the headers its fetch must repeat. */
    public struct Stream: Sendable {
        public let url: URL
        public let headers: [String: String]
        public let isHLS: Bool
        public let mimeType: String?
        public let bitrate: Int?
        /** YouTube's loudness measure, for normalisation. */
        public let loudnessDb: Double?
        public let durationMs: Int64?
        /** The file's size in bytes, where YouTube says; downloads fetch it in pieces. */
        public var contentLength: Int64? = nil
    }

    public enum Failure: Error, CustomStringConvertible, Sendable {
        case unplayable(String)
        case badResponse(Int)
        case noStream
        /** HTTP 429 that didn't pass after retrying; how long the server asked to wait, if it said. */
        case rateLimited(retryAfterSeconds: Int?)

        public var description: String {
            switch self {
            case let .unplayable(r): return r
            case let .rateLimited(seconds): return seconds.map { "YouTube asked to wait \($0) seconds" } ?? "YouTube is limiting requests"
            case let .badResponse(code): return "YouTube answered \(code)"
            case .noStream: return "No stream this phone can play"
            }
        }
    }

    static let webRemixVersion = "1.20260707.12.00"
    static let webUserAgent = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 Safari/537.36"
    static let musicBase = "https://music.youtube.com/youtubei/v1"
    static let youtubeBase = "https://www.youtube.com/youtubei/v1"

    private let session: URLSession
    private var visitorData: String?
    public var language = "en"
    public var region = "US"

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func setLocale(language: String, region: String) {
        self.language = language
        self.region = region
    }

    // MARK: Pages

    public func home() async throws -> JSON { try await postMusic("browse", ["browseId": "FEmusic_home"]) }

    public func browse(_ browseId: String, params: String? = nil) async throws -> JSON {
        var body: [String: Any] = ["browseId": browseId]
        if let params { body["params"] = params }
        return try await postMusic("browse", body)
    }

    public func continuation(_ token: String) async throws -> JSON {
        try await postMusic("browse", ["continuation": token], query: ["ctoken": token, "continuation": token, "type": "next"])
    }

    public func search(_ query: String, params: String? = nil, retry: RetryPolicy = .default) async throws -> JSON {
        var body: [String: Any] = ["query": query]
        if let params { body["params"] = params }
        return try await postMusic("search", body, retry: retry)
    }

    /** The next page of a search, from the token its previous page ended with. */
    public func searchContinuation(_ token: String, retry: RetryPolicy = .default) async throws -> JSON {
        try await postMusic("search", [:], query: ["ctoken": token, "continuation": token, "type": "next"], retry: retry)
    }

    public func searchSuggestions(_ input: String) async throws -> JSON {
        try await postMusic("music/get_search_suggestions", ["input": input])
    }

    /** The radio mix YouTube Music would play after [videoId]. */
    public func next(_ videoId: String) async throws -> JSON {
        try await postMusic("next", ["videoId": videoId, "playlistId": "RDAMVM\(videoId)", "isAudioOnly": true])
    }

    // MARK: Streams

    /**
     * A stream for [videoId], walking the device clients until one answers.
     * AVPlayer can't play WebM/Opus, so an AAC (`audio/mp4`) format is taken,
     * the best one offered; failing that, the HLS manifest the iOS client sends.
     *
     * The walk is bounded: a 429 means the backend is throttling this device,
     * so trying the next client would only deepen it — the error is thrown
     * at once instead of walking the remaining clients. Other failures wait
     * briefly before the next client, so a burst of resolutions doesn't
     * arrive as one volley.
     */
    public func stream(_ videoId: String) async throws -> Stream {
        var lastError: Error = Failure.noStream
        for (index, client) in [PlayerClient.iosLegacy, .ios, .androidVR, .android].enumerated() {
            if index > 0 {
                try await Task.sleep(nanoseconds: 250_000_000)
                try Task.checkCancellation()
            }
            do {
                let response = try await postPlayer(videoId, client)
                let status = response.o("playabilityStatus").s("status")
                if let status, status != "OK" {
                    throw Failure.unplayable(response.o("playabilityStatus").s("reason") ?? status)
                }
                if let stream = Self.pickStream(response, client: client) { return stream }
                lastError = Failure.noStream
            } catch let error as Failure {
                if case .rateLimited = error { throw error }
                lastError = error
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /** The best AAC audio format with a plain URL, or the HLS manifest. */
    static func pickStream(_ response: JSON, client: PlayerClient) -> Stream? {
        let data = response.o("streamingData")
        let loudness = response.o("playerConfig").o("audioConfig")?["loudnessDb"]?.doubleValue
        let durationMs = response.o("videoDetails").s("lengthSeconds").flatMap { Int64($0) }.map { $0 * 1000 }
        let headers = ["User-Agent": client.userAgent]
        let audio = (data.a("adaptiveFormats") ?? []).filter { f in
            let mime = Optional(f).s("mimeType") ?? ""
            return mime.hasPrefix("audio/mp4") && Optional(f).s("url") != nil
        }
        if let best = audio.max(by: { ($0["bitrate"]?.doubleValue ?? 0) < ($1["bitrate"]?.doubleValue ?? 0) }),
           let s = Optional(best).s("url"), let url = URL(string: s) {
            return Stream(url: url, headers: headers, isHLS: false, mimeType: Optional(best).s("mimeType"),
                          bitrate: best["bitrate"]?.doubleValue.map { Int($0) }, loudnessDb: loudness, durationMs: durationMs,
                          contentLength: Optional(best).s("contentLength").flatMap { Int64($0) })
        }
        if let hls = data.s("hlsManifestUrl"), let url = URL(string: hls) {
            return Stream(url: url, headers: headers, isHLS: true, mimeType: "application/x-mpegURL", bitrate: nil, loudnessDb: loudness, durationMs: durationMs)
        }
        return nil
    }

    // MARK: Requests

    private func postMusic(
        _ endpoint: String, _ extras: [String: Any], query: [String: String] = [:], retry: RetryPolicy = .default
    ) async throws -> JSON {
        var client: [String: Any] = ["clientName": "WEB_REMIX", "clientVersion": Self.webRemixVersion, "hl": language, "gl": region]
        if let visitorData { client["visitorData"] = visitorData }
        var body = extras
        body["context"] = ["client": client, "user": ["lockedSafetyMode": false]]
        var headers = [
            "Origin": "https://music.youtube.com",
            "Referer": "https://music.youtube.com/",
            "X-Origin": "https://music.youtube.com",
            "User-Agent": Self.webUserAgent,
            "X-YouTube-Client-Name": "67",
            "X-YouTube-Client-Version": Self.webRemixVersion,
        ]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        let json = try await post("\(Self.musicBase)/\(endpoint)", body: body, headers: headers, query: query, retry: retry)
        if visitorData == nil { visitorData = json.o("responseContext").s("visitorData") }
        return json
    }

    private func postPlayer(_ videoId: String, _ c: PlayerClient) async throws -> JSON {
        var client: [String: Any] = ["clientName": c.name, "clientVersion": c.version, "hl": language, "gl": region]
        if let v = c.osName { client["osName"] = v }
        if let v = c.osVersion { client["osVersion"] = v }
        if let v = c.deviceMake { client["deviceMake"] = v }
        if let v = c.deviceModel { client["deviceModel"] = v }
        if let v = c.androidSdkVersion { client["androidSdkVersion"] = v }
        if let visitorData { client["visitorData"] = visitorData }
        let body: [String: Any] = ["context": ["client": client], "videoId": videoId, "contentCheckOk": true, "racyCheckOk": true]
        var headers = ["User-Agent": c.userAgent, "X-YouTube-Client-Name": c.id, "X-YouTube-Client-Version": c.version]
        if let visitorData { headers["X-Goog-Visitor-Id"] = visitorData }
        return try await post("\(Self.youtubeBase)/player", body: body, headers: headers, query: [:], timeout: 8, retry: .quick)
    }

    private func post(
        _ url: String,
        body: [String: Any],
        headers: [String: String],
        query: [String: String],
        timeout: TimeInterval = 15,
        retry: RetryPolicy = .default
    ) async throws -> JSON {
        guard var components = URLComponents(string: url) else { throw Failure.badResponse(0) }
        components.queryItems = [URLQueryItem(name: "prettyPrint", value: "false")] + query.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let requestURL = components.url else { throw Failure.badResponse(0) }
        var request = URLRequest(url: requestURL, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("\(language)-\(region),\(language);q=0.9", forHTTPHeaderField: "Accept-Language")
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        // Throttling, server trouble and dropped connections usually pass: back off and try again.
        var attempt = 0
        while true {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch {
                attempt += 1
                guard retry.isRetryable(error: error), let wait = retry.delay(forAttempt: attempt) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                continue
            }
            let http = response as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            if retry.isRetryable(status: code) {
                attempt += 1
                let retryAfter = RetryPolicy.parseRetryAfter(http?.value(forHTTPHeaderField: "Retry-After"))
                if let wait = retry.delay(forAttempt: attempt, retryAfter: retryAfter) {
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    continue
                }
                if code == 429 { throw Failure.rateLimited(retryAfterSeconds: retryAfter.map { Int($0.rounded(.up)) }) }
            }
            guard (200..<300).contains(code) else { throw Failure.badResponse(code) }
            guard let json = JSON.parse(data) else { throw Failure.badResponse(code) }
            return json
        }
    }
}

/** The calls the screens make, already parsed. */
public enum MusicRepository {
    private static let collectionCache = ResponseCache<String, CollectionPage>(capacity: 48, ttl: 600)
    private static let artistCache = ResponseCache<String, ArtistPage>(capacity: 32, ttl: 600)
    private static let searchCache = ResponseCache<String, [SearchResult]>(capacity: 40, ttl: 180)
    private static let suggestionCache = ResponseCache<String, [String]>(capacity: 80, ttl: 300)
    private static let collectionRequests = AsyncRequestDeduplicator<String, CollectionPage>()
    private static let artistRequests = AsyncRequestDeduplicator<String, ArtistPage>()
    private static let searchRequests = AsyncRequestDeduplicator<String, [SearchResult]>()

    /** Forgets cached pages, e.g. after the locale changes or on memory pressure. */
    public static func clearCaches() async {
        await collectionCache.removeAll()
        await artistCache.removeAll()
        await searchCache.removeAll()
        await suggestionCache.removeAll()
    }

    public static func home() async throws -> (shelves: [HomeShelf], continuation: String?) {
        let json = try await Innertube.shared.home()
        return (InnertubeParser.parseHome(json), InnertubeParser.sectionListContinuation(json))
    }

    public static func moreHome(_ token: String) async throws -> (shelves: [HomeShelf], continuation: String?) {
        let json = try await Innertube.shared.continuation(token)
        return (InnertubeParser.parseHomeContinuation(json), InnertubeParser.sectionListContinuation(json))
    }

    public static func search(_ query: String, retry: RetryPolicy = .default) async throws -> [SearchResult] {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return try await searchCache.value(for: key) {
            try await searchRequests.execute(key: key) {
                InnertubeParser.parseSearch(try await Innertube.shared.search(query, retry: retry))
            }
        }
    }

    /**
     * A filtered search page (songs, albums, …) and the token for the page after it.
     * Only filtered pages continue; the mixed "top results" page doesn't.
     */
    public static func searchPage(_ query: String, params: String, retry: RetryPolicy = .default) async throws -> (results: [SearchResult], continuation: String?) {
        let json = try await Innertube.shared.search(query, params: params, retry: retry)
        return (InnertubeParser.parseSearch(json), InnertubeParser.searchContinuation(json))
    }

    /** The page after [token], and the token after that. */
    public static func moreSearch(_ token: String, retry: RetryPolicy = .default) async throws -> (results: [SearchResult], continuation: String?) {
        let json = try await Innertube.shared.searchContinuation(token, retry: retry)
        return (InnertubeParser.parseSearch(json), InnertubeParser.searchContinuation(json))
    }

    public static func suggestions(_ input: String) async throws -> [String] {
        let key = input.lowercased()
        return try await suggestionCache.value(for: key) {
            InnertubeParser.parseSearchSuggestions(try await Innertube.shared.searchSuggestions(input))
        }
    }

    public static func collection(_ browseId: String) async throws -> CollectionPage {
        try await collectionCache.value(for: browseId) {
            try await collectionRequests.execute(key: browseId) {
                InnertubeParser.parseCollection(try await Innertube.shared.browse(browseId))
            }
        }
    }

    /**
     * A playlist's header and every one of its own tracks, following continuations to the end
     * (or [limit]), with repeated songs kept in place — what a transfer needs, unlike
     * `collection`, which shows a deduplicated first page.
     */
    public static func playlistAllTracks(_ browseId: String, limit: Int = 20_000) async throws -> (page: CollectionPage, songs: [Song]) {
        let first = try await Innertube.shared.browse(browseId)
        let page = InnertubeParser.parseCollection(first)
        let credit = InnertubeParser.pageCredit(first)
        var (songs, token) = InnertubeParser.playlistTrackPage(first, credit: credit)
        if songs.isEmpty { songs = page.songs }
        var seenTokens = Set<String>()
        while let next = token, songs.count < limit, seenTokens.insert(next).inserted {
            try Task.checkCancellation()
            let json = try await Innertube.shared.continuation(next)
            let more = InnertubeParser.playlistTrackPage(json, credit: credit)
            guard !more.songs.isEmpty else { break }
            songs.append(contentsOf: more.songs)
            token = more.continuation
        }
        return (page, Array(songs.prefix(limit)))
    }

    public static func artist(_ browseId: String) async throws -> ArtistPage {
        try await artistCache.value(for: browseId) {
            try await artistRequests.execute(key: browseId) {
                InnertubeParser.parseArtist(try await Innertube.shared.browse(browseId))
            }
        }
    }

    /** More songs like [song], for the queue once it runs out. */
    public static func radio(after song: Song) async throws -> [Song] {
        let queue = InnertubeParser.parseWatchQueue(try await Innertube.shared.next(song.videoId))
        // Catalogue tracks after a catalogue track; a mix of only uploads is still better than silence.
        let music = queue.filter { !$0.isVideo || song.isVideo }
        return music.isEmpty ? queue : music
    }
}
