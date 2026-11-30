import Foundation

// Helpers shared by the format codecs. Nothing here touches the network or opens a path
// found inside a playlist: locations are only ever kept as metadata.

enum OpenShareCodecSupport {
    static func trimmed(_ s: String?) -> String? {
        guard let s else { return nil }
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : t
    }

    static func fileExtension(_ filename: String?) -> String {
        guard let filename else { return "" }
        return ((filename as NSString).pathExtension).lowercased()
    }

    /** The file name without directories and extension; empty when there is no file name (a title is never invented). */
    static func playlistTitle(fromFilename filename: String?) -> String {
        guard let filename, !filename.isEmpty else { return "" }
        let base = (filename as NSString).lastPathComponent
        let stem = (base as NSString).deletingPathExtension
        return stem.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /** "C:\\Music\\Artist - Song.mp3" or "/a/b/Artist - Song.mp3" → "Artist - Song". */
    static func fileStem(_ path: String) -> String {
        let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? path
        return (last as NSString).deletingPathExtension
    }

    enum DurationUnit: Sendable {
        case automatic, milliseconds, seconds
    }

    /**
     * Parses a duration to milliseconds. "3:25", "1:02:03", "3:25.5" are clock times; bare numbers
     * use [unit] when known, otherwise numbers of 10 000 or more are milliseconds and smaller ones seconds.
     */
    static func durationMs(_ raw: String?, unit: DurationUnit = .automatic) -> Int64? {
        guard let raw = trimmed(raw) else { return nil }
        if raw.contains(":") {
            let parts = raw.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count <= 3, parts.count >= 2 else { return nil }
            var seconds = 0.0
            for part in parts {
                guard let v = Double(part.trimmingCharacters(in: .whitespaces)), v >= 0, v.isFinite else { return nil }
                seconds = seconds * 60 + v
            }
            return durationMs(number: seconds, unit: .seconds)
        }
        guard let value = Double(raw) else { return nil }
        return durationMs(number: value, unit: unit)
    }

    static func durationMs(number value: Double, unit: DurationUnit = .automatic) -> Int64? {
        guard value.isFinite, value > 0, value < 1e15 else { return nil }
        switch unit {
        case .milliseconds: return Int64(value.rounded())
        case .seconds: return Int64((value * 1000).rounded())
        case .automatic: return value >= 10_000 ? Int64(value.rounded()) : Int64((value * 1000).rounded())
        }
    }

    static func isClockTime(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: ":", omittingEmptySubsequences: false)
        return (parts.count == 2 || parts.count == 3) && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    /** Splits a credit on separators the caller knows the source uses; "Earth, Wind & Fire" stays whole unless commas are named. */
    static func splitArtists(_ raw: String?, separators: [String]) -> [String] {
        guard let raw = trimmed(raw) else { return [] }
        var parts = [raw]
        for sep in separators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        return parts.compactMap { trimmed($0) }
    }

    /** Exportify writes artist lists as "A, B" with commas inside a name escaped as "\,". */
    static func splitEscapedCommaList(_ raw: String?) -> [String] {
        guard let raw = trimmed(raw) else { return [] }
        var out: [String] = []
        var current = ""
        var escaped = false
        for ch in raw {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "," {
                if let t = trimmed(current) { out.append(t) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        if let t = trimmed(current) { out.append(t) }
        return out
    }

    static func isBase62(_ s: String) -> Bool {
        s.unicodeScalars.allSatisfy { ($0 >= "a" && $0 <= "z") || ($0 >= "A" && $0 <= "Z") || ($0 >= "0" && $0 <= "9") }
    }

    /** "spotify:track:ID" or "https://open.spotify.com/(intl-xx/)track/ID?…" → ID. */
    static func spotifyTrackID(_ value: String) -> String? {
        if value.hasPrefix("spotify:track:") {
            let id = String(value.dropFirst("spotify:track:".count))
            return isBase62(id) && !id.isEmpty ? id : nil
        }
        guard let url = URL(string: value), let host = url.host?.lowercased(), host == "open.spotify.com" else { return nil }
        let comps = url.pathComponents.filter { $0 != "/" }
        guard let i = comps.firstIndex(of: "track"), i + 1 < comps.count else { return nil }
        let id = comps[i + 1]
        return isBase62(id) && !id.isEmpty ? id : nil
    }

    static func spotifyTrackURL(id: String) -> URL? {
        URL(string: "https://open.spotify.com/track/\(id)")
    }

    /** A URL only when it is http(s) with a host; anything else (file:, javascript:, paths) is nil. */
    static func httpURL(_ raw: String?) -> URL? {
        guard let value = trimmed(raw), value.utf8.count <= 8 * 1024 else { return nil }
        let lower = value.lowercased()
        guard lower.hasPrefix("http://") || lower.hasPrefix("https://") else { return nil }
        guard let url = URL(string: value), let host = url.host, !host.isEmpty else { return nil }
        return url
    }

    static func isHTTP(_ url: URL) -> Bool {
        let scheme = url.scheme?.lowercased()
        return scheme == "http" || scheme == "https"
    }

    /** Uppercase without separators. A value that isn't 12 alphanumerics afterwards is kept as written. */
    static func normalizedISRC(_ raw: String?) -> String? {
        guard let value = trimmed(raw) else { return nil }
        let compact = String(value.unicodeScalars.filter { $0 != "-" && $0 != " " && $0 != "." }).uppercased()
        return isISRCShaped(compact) ? compact : value
    }

    static func isISRCShaped(_ s: String) -> Bool {
        s.utf8.count == 12 && isBase62(s)
    }

    /** Decodes data as text or throws a user-facing error. */
    static func decodeText(_ data: Data) throws -> String {
        guard let decoded = OpenShareTextDecoding.decode(data) else {
            throw OpenShareError.malformedFile("its text encoding isn't recognized.")
        }
        if OpenShareTextDecoding.looksBinary(decoded.text) {
            throw OpenShareError.malformedFile("it contains binary data, not text.")
        }
        return decoded.text
    }

    /** A decoded prefix of the data for sniffing (BOM and UTF-16 aware). */
    static func sniffText(_ data: Data, maxBytes: Int = 64 * 1024) -> String {
        OpenShareTextDecoding.decode(Data(data.prefix(maxBytes)))?.text ?? ""
    }

    /** Line breaks and other control characters become spaces, so a value can't start a new line or directive. */
    static func singleLine(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7F || $0.value == 0x85 || $0.value == 0x2028 || $0.value == 0x2029 })
        else { return s }
        var scalars = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            if u.value < 0x20 || u.value == 0x7F || u.value == 0x85 || u.value == 0x2028 || u.value == 0x2029 {
                scalars.append(" ")
            } else {
                scalars.append(u)
            }
        }
        return String(scalars).trimmingCharacters(in: .whitespaces)
    }

    /** Wraps a decoded playlist in a document, with positions matching array order. */
    static func document(_ playlist: OpenSharePlaylist) -> OpenShareDocument {
        OpenShareDocument(playlist: playlist.renumbered())
    }

    static func iso8601String(_ date: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f.string(from: date)
    }

    /** ISO-8601 date-times with or without fractional seconds, and plain "YYYY-MM-DD" dates (UTC). */
    static func parseISO8601(_ raw: String) -> Date? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: value) { return d }
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: value) { return d }
        f.formatOptions = [.withFullDate]
        if value.utf8.count == 10, let d = f.date(from: value) { return d }
        return nil
    }

    /** "Skipped 3 rows without a title (lines 14, 20, 31).", listing at most [cap] line numbers. */
    static func skippedLinesWarning(_ lines: [Int], singular: String, plural: String, cap: Int = 10) -> String? {
        guard !lines.isEmpty else { return nil }
        let listed = lines.prefix(cap).map(String.init).joined(separator: ", ")
        let more = lines.count > cap ? ", …" : ""
        return "Skipped \(lines.count) \(lines.count == 1 ? singular : plural) (line\(lines.count == 1 ? "" : "s") \(listed)\(more))."
    }

    /** A short, user-presentable reason for a `Codable` failure; never includes the document's values. */
    static func describe(_ error: any Error) -> String {
        func path(_ context: DecodingError.Context) -> String {
            let p = context.codingPath.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined()
            return p.hasPrefix(".") ? String(p.dropFirst()) : p
        }
        guard let decoding = error as? DecodingError else { return "its contents are malformed." }
        switch decoding {
        case let .keyNotFound(key, context):
            let at = path(context)
            return "the required key “\(key.stringValue)” is missing\(at.isEmpty ? "" : " at \(at)")."
        case let .typeMismatch(_, context), let .valueNotFound(_, context):
            let at = path(context)
            return "a value has the wrong type\(at.isEmpty ? "" : " at \(at)")."
        case let .dataCorrupted(context):
            let at = path(context)
            return at.isEmpty ? "its contents are malformed." : "the value at \(at) is malformed."
        @unknown default:
            return "its contents are malformed."
        }
    }

    /** JSON `true` / `false` bridge to NSNumber like numbers do; this tells them apart. */
    static func isJSONBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        #if canImport(Darwin)
        return CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        let type = String(cString: number.objCType)
        return type == "c" || type == "B"
        #endif
    }

    static func intValue(_ any: Any?) -> Int? {
        switch any {
        case let n as NSNumber:
            let d = n.doubleValue
            guard d.isFinite, abs(d) < 1e15 else { return nil }
            return Int(d.rounded())
        case let s as String:
            return Int(s.trimmingCharacters(in: .whitespaces))
        default:
            return nil
        }
    }

    static func positiveInt(_ raw: String?) -> Int? {
        guard let value = trimmed(raw), let n = Int(value), n > 0 else { return nil }
        return n
    }

    static func bool(_ raw: String?) -> Bool? {
        guard let value = trimmed(raw)?.lowercased() else { return nil }
        switch value {
        case "true", "yes", "y", "1", "explicit": return true
        case "false", "no", "n", "0", "clean": return false
        default: return nil
        }
    }
}

/** XML writing and safety checks shared by the XML-based codecs. */
enum OpenShareXMLSupport {
    /** True when the data declares entities (`<!ENTITY`), in UTF-8 or UTF-16. Such documents are refused. */
    static func declaresEntities(_ data: Data) -> Bool {
        let needle = Array("<!ENTITY".utf8)
        let utf16LE: [UInt8] = needle.flatMap { b -> [UInt8] in [b, 0] }
        let utf16BE: [UInt8] = needle.flatMap { b -> [UInt8] in [0, b] }
        return contains(data, needle) || contains(data, utf16LE) || contains(data, utf16BE)
    }

    static func contains(_ data: Data, _ needle: [UInt8]) -> Bool {
        guard let first = needle.first else { return true }
        return data.withUnsafeBytes { raw -> Bool in
            let bytes = raw.bindMemory(to: UInt8.self)
            guard bytes.count >= needle.count else { return false }
            var i = 0
            let last = bytes.count - needle.count
            while i <= last {
                if bytes[i] == first {
                    var match = true
                    for j in 1..<needle.count where bytes[i + j] != needle[j] {
                        match = false
                        break
                    }
                    if match { return true }
                }
                i += 1
            }
            return false
        }
    }

    /**
     * Escapes `& < > " '`, writes tab / LF / CR as character references when [attribute] (and CR always),
     * and drops characters XML 1.0 can't carry at all (other C0 controls, U+FFFE, U+FFFF).
     */
    static func escape(_ s: String, attribute: Bool = false) -> String {
        var out = String.UnicodeScalarView()
        for u in s.unicodeScalars {
            switch u.value {
            case 0x26: out.append(contentsOf: "&amp;".unicodeScalars)
            case 0x3C: out.append(contentsOf: "&lt;".unicodeScalars)
            case 0x3E: out.append(contentsOf: "&gt;".unicodeScalars)
            case 0x22: out.append(contentsOf: "&quot;".unicodeScalars)
            case 0x27: out.append(contentsOf: "&apos;".unicodeScalars)
            case 0x0D: out.append(contentsOf: "&#13;".unicodeScalars)
            case 0x09: if attribute { out.append(contentsOf: "&#9;".unicodeScalars) } else { out.append(u) }
            case 0x0A: if attribute { out.append(contentsOf: "&#10;".unicodeScalars) } else { out.append(u) }
            case 0x00...0x1F, 0xFFFE, 0xFFFF: continue
            default: out.append(u)
            }
        }
        return String(out)
    }

    /** `<name>escaped text</name>`. */
    static func element(_ name: String, _ text: String) -> String {
        "<\(name)>\(escape(text))</\(name)>"
    }

    /** The local part of a possibly prefixed element name. */
    static func localName(_ name: String) -> String {
        if let colon = name.lastIndex(of: ":") { return String(name[name.index(after: colon)...]) }
        return name
    }
}
