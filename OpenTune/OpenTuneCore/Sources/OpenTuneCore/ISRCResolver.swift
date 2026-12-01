import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public actor ISRCResolver {
    public static let shared = ISRCResolver()

    private struct Entry: Codable {
        var isrc: String?
        var resolvedAt: Date
    }

    private static let positiveLifetime: TimeInterval = 180 * 86_400
    private static let negativeLifetime: TimeInterval = 7 * 86_400
    private static let maxEntries = 4_000
    private static let durationToleranceSeconds = 3

    private let session: URLSession
    private let fileURL: URL
    private var entries: [String: Entry] = [:]
    private var loaded = false
    private var inFlight: [String: Task<String?, Never>] = [:]

    public init(session: URLSession = OpenTuneNetwork.apiSession, directory: URL? = nil) {
        self.session = session
        let root = directory ?? OpenTuneCacheLocations.disposableRoot
        self.fileURL = root.appendingPathComponent("isrc.json")
    }

    public func cachedISRC(for song: Song) -> String? {
        loadIfNeeded()
        return entries[song.videoId]?.isrc
    }

    public func isrc(for song: Song) async -> String? {
        guard !song.isLocalTrack, !song.videoId.isEmpty else { return nil }
        loadIfNeeded()
        if let entry = entries[song.videoId] {
            let lifetime = entry.isrc == nil ? Self.negativeLifetime : Self.positiveLifetime
            if Date().timeIntervalSince(entry.resolvedAt) < lifetime { return entry.isrc }
        }
        if let running = inFlight[song.videoId] { return await running.value }
        let task = Task<String?, Never> { [session] in
            await Self.lookup(song, session: session)
        }
        inFlight[song.videoId] = task
        let result = await task.value
        inFlight[song.videoId] = nil
        guard !Task.isCancelled else { return result }
        entries[song.videoId] = Entry(isrc: result, resolvedAt: Date())
        persist()
        return result
    }

    public func clear() {
        entries.removeAll()
        loaded = true
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func loadIfNeeded() {
        guard !loaded else { return }
        loaded = true
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) else { return }
        entries = decoded
    }

    private func persist() {
        if entries.count > Self.maxEntries {
            let oldest = entries.sorted { $0.value.resolvedAt < $1.value.resolvedAt }.prefix(entries.count - Self.maxEntries)
            for (key, _) in oldest { entries[key] = nil }
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    private static func lookup(_ song: Song, session: URLSession) async -> String? {
        let cleaned = TrackNameCleaner.clean(title: song.title, artist: song.artist)
        let primaryArtist = cleaned.artist
            .components(separatedBy: CharacterSet(charactersIn: ",&"))
            .first?
            .trimmingCharacters(in: .whitespaces) ?? cleaned.artist
        guard !cleaned.title.isEmpty, !primaryArtist.isEmpty else { return nil }
        var components = URLComponents(string: "https://api.deezer.com/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: "artist:\"\(primaryArtist)\" track:\"\(cleaned.title)\""),
            URLQueryItem(name: "limit", value: "10"),
        ]
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = JSON.parse(data) else { return nil }
        let wantedTitle = key(cleaned.title)
        let wantedArtist = key(primaryArtist)
        let wantedSeconds = Int(song.durationMs / 1000)
        for candidate in root.a("data") ?? [] {
            let item = Optional(candidate)
            guard let isrc = RecordingMetadataVerifier.normalizedISRC(item.s("isrc")),
                  let title = item.s("title"),
                  let artist = item.o("artist").s("name") else { continue }
            let candidateTitle = key(TrackNameCleaner.clean(title: title, artist: artist).title)
            guard candidateTitle == wantedTitle else { continue }
            let candidateArtist = key(artist)
            guard candidateArtist.contains(wantedArtist) || wantedArtist.contains(candidateArtist) else { continue }
            if wantedSeconds > 0, let seconds = candidate["duration"]?.doubleValue.map({ Int($0) }),
               abs(seconds - wantedSeconds) > durationToleranceSeconds {
                continue
            }
            return isrc
        }
        return nil
    }

    private static func key(_ text: String) -> String {
        FuzzyMatcher.normalize(text).filter { $0.isLetter || $0.isNumber }
    }
}
