import Foundation

public enum TransferExportFormat: String, CaseIterable, Sendable, Codable, Hashable {
    case csv, json, text, m3u, xspf

    public var displayName: String {
        switch self {
        case .csv: return "CSV"
        case .json: return "JSON"
        case .text: return "Text"
        case .m3u: return "M3U8"
        case .xspf: return "XSPF"
        }
    }
}

public enum TransferExporter {
    public static func fileExtension(for format: TransferExportFormat) -> String {
        switch format {
        case .csv: return "csv"
        case .json: return "json"
        case .text: return "txt"
        case .m3u: return "m3u8"
        case .xspf: return "xspf"
        }
    }

    public static func utTypeIdentifier(for format: TransferExportFormat) -> String {
        switch format {
        case .csv: return "public.comma-separated-values-text"
        case .json: return "public.json"
        case .text: return "public.plain-text"
        case .m3u: return "public.m3u-playlist"
        case .xspf: return "public.xml"
        }
    }

    public static func mimeType(for format: TransferExportFormat) -> String {
        switch format {
        case .csv: return "text/csv"
        case .json: return "application/json"
        case .text: return "text/plain"
        case .m3u: return "audio/x-mpegurl"
        case .xspf: return "application/xspf+xml"
        }
    }

    public static func supportsMultiplePlaylists(_ format: TransferExportFormat) -> Bool {
        switch format {
        case .csv, .json, .text: return true
        case .m3u, .xspf: return false
        }
    }

    public static func suggestedFilename(for playlists: [LocalPlaylist], format: TransferExportFormat) -> String {
        let base = playlists.count == 1 ? playlists[0].name : "OpenTune Playlists"
        let forbidden = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        var cleaned = String(base.unicodeScalars.map { forbidden.contains($0) ? "-" : Character($0) })
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix(".") { cleaned = "-" + cleaned.dropFirst() }
        if cleaned.isEmpty { cleaned = "Playlist" }
        return String(cleaned.prefix(120)) + "." + fileExtension(for: format)
    }

    public static func catalogURL(for song: Song) -> String? {
        guard !song.isLocalTrack, !song.videoId.isEmpty else { return nil }
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let id = song.videoId.addingPercentEncoding(withAllowedCharacters: allowed) ?? song.videoId
        return "https://music.youtube.com/watch?v=\(id)"
    }

    public static func export(_ playlists: [LocalPlaylist], format: TransferExportFormat) -> Data {
        switch format {
        case .csv: return Data(csv(playlists).utf8)
        case .json: return json(playlists)
        case .text: return Data(text(playlists).utf8)
        case .m3u: return Data(m3u(playlists).utf8)
        case .xspf: return Data(xspf(playlists).utf8)
        }
    }

    public static func export(_ playlist: LocalPlaylist, format: TransferExportFormat) -> Data {
        export([playlist], format: format)
    }

    static func csvField(_ s: String) -> String {
        var value = s
        if let first = value.unicodeScalars.first, "=+@".unicodeScalars.contains(first), value.count > 1 {
            value = "'" + value
        }
        if value.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == ";" || $0 == "\t" }) || value != value.trimmingCharacters(in: .whitespaces) {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    static func csv(_ playlists: [LocalPlaylist]) -> String {
        var out = "Playlist,Title,Artist,Album,Duration,Source ID\r\n"
        for p in playlists {
            for song in p.songs {
                let row = [
                    p.name, song.title, song.artist, song.albumName ?? "", song.durationText ?? "",
                    song.isLocalTrack ? "" : song.videoId,
                ]
                out += row.map(csvField).joined(separator: ",") + "\r\n"
            }
        }
        return out
    }

    private struct JSONExport: Encodable {
        var exportedBy = "OpenTune"
        var version = 1
        var playlists: [JSONPlaylist]
    }

    private struct JSONPlaylist: Encodable {
        var name: String
        var description: String?
        var tracks: [JSONTrack]

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(name, forKey: .name)
            try c.encode(description, forKey: .description)
            try c.encode(tracks, forKey: .tracks)
        }

        enum CodingKeys: String, CodingKey { case name, description, tracks }
    }

    private struct JSONTrack: Encodable {
        var title: String
        var artist: String
        var album: String?
        var durationMs: Int64?
        var youtubeMusicVideoId: String?
        var isLocal: Bool

        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(title, forKey: .title)
            try c.encode(artist, forKey: .artist)
            try c.encode(album, forKey: .album)
            try c.encode(durationMs, forKey: .durationMs)
            try c.encode(youtubeMusicVideoId, forKey: .youtubeMusicVideoId)
            try c.encode(isLocal, forKey: .isLocal)
        }

        enum CodingKeys: String, CodingKey { case title, artist, album, durationMs, youtubeMusicVideoId, isLocal }
    }

    static func json(_ playlists: [LocalPlaylist]) -> Data {
        let doc = JSONExport(playlists: playlists.map { p in
            JSONPlaylist(name: p.name, description: p.description, tracks: p.songs.map { s in
                JSONTrack(
                    title: s.title, artist: s.artist, album: s.albumName, durationMs: s.durationMs > 0 ? s.durationMs : nil,
                    youtubeMusicVideoId: s.isLocalTrack ? nil : s.videoId, isLocal: s.isLocalTrack
                )
            })
        })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(doc)) ?? Data("{}".utf8)
    }

    static func line(_ song: Song) -> String {
        let title = song.title.replacingOccurrences(of: "\n", with: " ")
        let artist = song.artist.replacingOccurrences(of: "\n", with: " ")
        return artist.isEmpty ? title : "\(artist) - \(title)"
    }

    static func text(_ playlists: [LocalPlaylist]) -> String {
        var out = ""
        for (i, p) in playlists.enumerated() {
            if i > 0 { out += "\n" }
            if playlists.count > 1 { out += "# \(p.name.replacingOccurrences(of: "\n", with: " "))\n" }
            for song in p.songs { out += line(song) + "\n" }
        }
        return out
    }

    static func m3u(_ playlists: [LocalPlaylist]) -> String {
        var out = "#EXTM3U\n"
        for p in playlists {
            out += "#PLAYLIST:\(p.name.replacingOccurrences(of: "\n", with: " "))\n"
            for song in p.songs {
                let seconds = song.durationMs > 0 ? String(song.durationMs / 1000) : "-1"
                if let url = catalogURL(for: song) {
                    out += "#EXTINF:\(seconds),\(line(song))\n"
                    if let album = song.albumName, !album.isEmpty { out += "#EXTALB:\(album.replacingOccurrences(of: "\n", with: " "))\n" }
                    out += url + "\n"
                } else {
                    out += "# Local file in OpenTune (not included): \(line(song))\n"
                }
            }
        }
        return out
    }

    static func xmlEscape(_ s: String) -> String {
        var out = ""
        out.reserveCapacity(s.count)
        for scalar in s.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default:
                let v = scalar.value
                if v < 0x20, v != 0x09, v != 0x0A, v != 0x0D { continue }
                if v == 0xFFFE || v == 0xFFFF { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    static func xspf(_ playlists: [LocalPlaylist]) -> String {
        let title = playlists.count == 1 ? playlists[0].name : playlists.map(\.name).joined(separator: ", ")
        var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<playlist version=\"1\" xmlns=\"http://xspf.org/ns/0/\">\n"
        out += "  <title>\(xmlEscape(title))</title>\n"
        out += "  <creator>OpenTune</creator>\n"
        if playlists.count == 1, let d = playlists[0].description, !d.isEmpty { out += "  <annotation>\(xmlEscape(d))</annotation>\n" }
        out += "  <trackList>\n"
        for p in playlists {
            for song in p.songs {
                out += "    <track>\n"
                if let url = catalogURL(for: song) {
                    out += "      <location>\(xmlEscape(url))</location>\n"
                    out += "      <identifier>\(xmlEscape(url))</identifier>\n"
                }
                out += "      <title>\(xmlEscape(song.title))</title>\n"
                if !song.artist.isEmpty { out += "      <creator>\(xmlEscape(song.artist))</creator>\n" }
                if let album = song.albumName, !album.isEmpty { out += "      <album>\(xmlEscape(album))</album>\n" }
                if song.durationMs > 0 { out += "      <duration>\(song.durationMs)</duration>\n" }
                if song.isLocalTrack { out += "      <annotation>Local file in OpenTune (not included)</annotation>\n" }
                out += "    </track>\n"
            }
        }
        out += "  </trackList>\n</playlist>\n"
        return out
    }
}
