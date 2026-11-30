import Foundation

final class OpenShareMemoCache<Key: Hashable & Sendable, Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private let generationLimit: Int
    private var current: [Key: Value]
    private var previous: [Key: Value] = [:]

    init(capacity: Int) {
        let half = max(16, capacity / 2)
        self.generationLimit = half
        self.current = Dictionary(minimumCapacity: half)
    }

    func value(for key: Key) -> Value? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = current[key] { return hit }
        guard let hit = previous[key] else { return nil }
        if current.count >= generationLimit {
            previous = current
            current = Dictionary(minimumCapacity: generationLimit)
        }
        current[key] = hit
        return hit
    }

    func insert(_ value: Value, for key: Key) {
        lock.lock()
        defer { lock.unlock() }
        if current.count >= generationLimit {
            previous = current
            current = Dictionary(minimumCapacity: generationLimit)
        }
        current[key] = value
    }
}

public enum OpenShareTrackNormalizer {
    private static let normalizeCache = OpenShareMemoCache<String, String>(capacity: 4_096)
    private static let parseTitleCache = OpenShareMemoCache<String, ParsedTitle>(capacity: 2_048)
    private static let splitArtistsCache = OpenShareMemoCache<String, [String]>(capacity: 2_048)
    private static let singleArtistKeyCache = OpenShareMemoCache<String, Set<String>>(capacity: 2_048)
    private static let artistKeySetCache = OpenShareMemoCache<[String], Set<String>>(capacity: 1_024)

    private static let inlineFeaturedRegex = try! NSRegularExpression(
        pattern: #"\s(feat\.?|ft\.?|featuring)\s+"#, options: [.caseInsensitive]
    )
    private static let leadingFeaturedRegex = try! NSRegularExpression(
        pattern: #"^\s*(feat\.?|ft\.?|featuring|with)\s+"#, options: [.caseInsensitive]
    )
    private static let separatorRegexes: [NSRegularExpression] = [
        #"\s+(feat\.?|ft\.?|featuring|with|vs\.?)\s+"#,
        #"\s+(feat\.|ft\.)"#,
        #"\s*[,;&\u00D7\uFF0C\u3001]\s*"#,
        #"\s+/\s+"#,
        #"\s+(x|and)\s+"#,
    ].map { try! NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
    private static let artistTrimCharacters = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]"))

    package static func normalizedTitle(_ title: String) -> String {
        parseTitle(title).core
    }

    package static func normalizedArtist(_ name: String) -> String {
        normalize(name)
    }

    public static func version(of title: String, isExplicit: Bool? = nil) -> OpenShareRecordingVersion {
        var version = parseTitle(title).version
        if isExplicit == true { version.insert(.explicit) }
        if isExplicit == false { version.insert(.clean) }
        return version
    }

    package static func featuredArtists(in title: String) -> [String] {
        parseTitle(title).featured
    }

    public static func normalizedISRC(_ isrc: String?) -> String? {
        guard let isrc else { return nil }
        var out = ""
        for scalar in isrc.unicodeScalars {
            if scalar == "-" || scalar.properties.isWhitespace { continue }
            guard scalar.isASCII, let ascii = UInt8(exactly: scalar.value) else { return nil }
            switch ascii {
            case 48...57, 65...90: out.unicodeScalars.append(scalar)
            case 97...122: out.unicodeScalars.append(Unicode.Scalar(ascii - 32))
            default: return nil
            }
        }
        return out.count == 12 ? out : nil
    }

    static func normalize(_ text: String) -> String {
        let cacheable = text.utf8.count <= 512
        if cacheable, let cached = normalizeCache.value(for: text) { return cached }
        var folded = String.UnicodeScalarView()
        for scalar in text.decomposedStringWithCompatibilityMapping.unicodeScalars {
            if isStrippedMark(scalar) { continue }
            if let mapped = letterFolds[scalar] {
                folded.append(contentsOf: mapped.unicodeScalars)
            } else if apostrophes.contains(scalar) {
                folded.append("'")
            } else if doubleQuotes.contains(scalar) {
                folded.append("\"")
            } else if dashes.contains(scalar) {
                folded.append("-")
            } else if scalar == "\u{FF06}" || scalar == "\u{FE60}" {
                folded.append("&")
            } else {
                folded.append(scalar)
            }
        }
        let lowered = Array(String(folded).precomposedStringWithCanonicalMapping.lowercased())

        var out = ""
        out.reserveCapacity(lowered.count)
        for (index, char) in lowered.enumerated() {
            let previous: Character? = index > 0 ? lowered[index - 1] : nil
            let next: Character? = index + 1 < lowered.count ? lowered[index + 1] : nil
            let previousIsWord = previous.map { $0.isLetter || $0.isNumber } ?? false
            let nextIsWord = next.map { $0.isLetter || $0.isNumber } ?? false
            if char.isLetter || char.isNumber {
                out.append(char)
            } else if char == "'" || char == "." {
                continue
            } else if char == "$" && previousIsWord && nextIsWord {
                out.append("s")
            } else if char == "!" && (previous?.isLetter ?? false) && (next?.isLetter ?? false) {
                out.append("i")
            } else if char == "&" {
                out.append(" and ")
            } else if char == "+" && !previousIsWord && !nextIsWord {
                out.append(" and ")
            } else {
                out.append(" ")
            }
        }
        let result = collapseWhitespace(out)
        if cacheable { normalizeCache.insert(result, for: text) }
        return result
    }

    struct ParsedTitle: Sendable, Hashable {
        var core: String
        var displayCore: String
        var version: OpenShareRecordingVersion
        var featured: [String]
    }

    static func parseTitle(_ title: String) -> ParsedTitle {
        let cacheable = title.utf8.count <= 512
        if cacheable, let cached = parseTitleCache.value(for: title) { return cached }
        var version: OpenShareRecordingVersion = []
        var featured: [String] = []
        let text = unifyStructure(title)

        let pipeParts = text.split(separator: "|", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        var base = pipeParts.first ?? ""
        for extra in pipeParts.dropFirst() where !extra.isEmpty {
            if let names = featuredNames(in: extra) {
                featured += names
            } else {
                version.formUnion(detectVersion(in: extra))
            }
        }
        if base.isEmpty, let firstNonEmpty = pipeParts.first(where: { !$0.isEmpty }) { base = firstNonEmpty }

        var kept = ""
        for piece in bracketPieces(base) {
            switch piece {
            case let .text(value):
                kept += value
            case let .bracketed(content):
                if let names = featuredNames(in: content) {
                    featured += names
                    kept += " "
                    continue
                }
                let detected = detectVersion(in: content)
                if !detected.isEmpty || isNoise(content) {
                    version.formUnion(detected)
                    kept += " "
                } else {
                    kept += " \(content) "
                }
            }
        }

        let dashParts = kept.components(separatedBy: " - ")
        var remaining = dashParts.first ?? ""
        for part in dashParts.dropFirst() {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if let names = featuredNames(in: trimmed) {
                featured += names
                continue
            }
            let detected = detectVersion(in: trimmed)
            if !detected.isEmpty || isNoise(trimmed) {
                version.formUnion(detected)
            } else {
                remaining += " - " + trimmed
            }
        }

        if mayNameFeature(remaining),
           let range = firstMatchRange(inlineFeaturedRegex, in: remaining) {
            let names = String(remaining[range.upperBound...])
            featured += splitArtists(names)
            remaining = String(remaining[..<range.lowerBound])
        }

        var tokens = remaining.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var stripped = true
        while stripped {
            stripped = false
            let normalizedTokens = tokens.map(normalize)
            for (tail, flag) in trailingTags where tokens.count > tail.count {
                let suffix = normalizedTokens.suffix(tail.count).flatMap { $0.split(separator: " ").map(String.init) }
                if suffix == tail {
                    tokens.removeLast(tail.count)
                    version.formUnion(flag)
                    stripped = true
                    break
                }
            }
        }
        remaining = tokens.joined(separator: " ")

        var displayCore = collapseWhitespace(remaining)
        while let last = displayCore.last, "-–—:,;".contains(last) {
            displayCore.removeLast()
            displayCore = collapseWhitespace(displayCore)
        }
        var core = normalize(displayCore)
        if core.isEmpty {
            displayCore = collapseWhitespace(title)
            core = normalize(title)
            if core.isEmpty { core = displayCore.lowercased() }
        }
        let parsed = ParsedTitle(core: core, displayCore: displayCore, version: version, featured: dedupeNames(featured))
        if cacheable { parseTitleCache.insert(parsed, for: title) }
        return parsed
    }

    public static func splitArtists(_ credit: String) -> [String] {
        let cacheable = credit.utf8.count <= 512
        if cacheable, let cached = splitArtistsCache.value(for: credit) { return cached }
        var text = unifyStructure(credit)
        if !maySplit(text) {
            let name = text.trimmingCharacters(in: artistTrimCharacters)
            let single = normalize(name).isEmpty ? [] : [name]
            if cacheable { splitArtistsCache.insert(single, for: credit) }
            return single
        }
        if let range = firstMatchRange(leadingFeaturedRegex, in: text) {
            text.removeSubrange(range)
        }
        let sentinel = "\u{1F}"
        for regex in separatorRegexes {
            text = replaceMatches(regex, in: text, with: sentinel)
        }
        let names = text.components(separatedBy: sentinel).map {
            $0.trimmingCharacters(in: artistTrimCharacters)
        }.filter { !$0.isEmpty }
        let deduped = dedupeNames(names)
        if cacheable { splitArtistsCache.insert(deduped, for: credit) }
        return deduped
    }

    static func artistKeySet(_ artists: [String]) -> Set<String> {
        if artists.isEmpty { return [] }
        if artists.count == 1 { return singleArtistKeySet(artists[0]) }
        let cacheable = artists.count <= 16 && artists.allSatisfy { $0.utf8.count <= 256 }
        if cacheable, let cached = artistKeySetCache.value(for: artists) { return cached }
        var keys = Set<String>()
        for credit in artists {
            keys.formUnion(singleArtistKeySet(credit))
        }
        if cacheable { artistKeySetCache.insert(keys, for: artists) }
        return keys
    }

    private static func singleArtistKeySet(_ credit: String) -> Set<String> {
        let cacheable = credit.utf8.count <= 512
        if cacheable, let cached = singleArtistKeyCache.value(for: credit) { return cached }
        var keys = artistKeys(credit)
        for name in splitArtists(credit) {
            keys.formUnion(artistKeys(name))
        }
        if cacheable { singleArtistKeyCache.insert(keys, for: credit) }
        return keys
    }

    static func artistKeys(_ name: String) -> Set<String> {
        let normalized = normalize(name)
        guard !normalized.isEmpty else { return [] }
        var keys: Set<String> = [normalized]
        if normalized.hasPrefix("the "), normalized.count > 4 {
            keys.insert(String(normalized.dropFirst(4)))
        }
        keys.insert(normalized.replacingOccurrences(of: " ", with: ""))
        return keys
    }

    public static func similarity(_ lhs: String, _ rhs: String) -> Double {
        if lhs == rhs { return lhs.isEmpty ? 0 : 1 }
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let leftTokens = lhs.split(separator: " ").map(String.init)
        let rightTokens = rhs.split(separator: " ").map(String.init)
        let sortedLeft = leftTokens.sorted().joined(separator: " ")
        let sortedRight = rightTokens.sorted().joined(separator: " ")
        if sortedLeft == sortedRight { return 0.98 }
        var best = levenshteinRatio(lhs, rhs)
        best = max(best, levenshteinRatio(sortedLeft, sortedRight))
        let leftSet = Set(leftTokens)
        let rightSet = Set(rightTokens)
        let shared = leftSet.intersection(rightSet).count
        best = max(best, 2 * Double(shared) / Double(leftSet.count + rightSet.count))
        let (shorter, longer) = leftSet.count <= rightSet.count ? (leftSet, rightSet) : (rightSet, leftSet)
        if !shorter.isEmpty, shorter.isSubset(of: longer) {
            best = max(best, 0.75 + 0.2 * Double(shorter.count) / Double(longer.count))
        }
        return min(1, best)
    }

    static func levenshteinRatio(_ lhs: String, _ rhs: String) -> Double {
        let a = Array(lhs)
        let b = Array(rhs)
        let longest = max(a.count, b.count)
        guard longest > 0 else { return 1 }
        return 1 - Double(levenshtein(a, b)) / Double(longest)
    }

    static func levenshtein(_ a: [Character], _ b: [Character]) -> Int {
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var previous = Array(0...b.count)
        var current = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            current[0] = i
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
            }
            swap(&previous, &current)
        }
        return previous[b.count]
    }

    static func detectVersion(in segment: String) -> OpenShareRecordingVersion {
        let normalized = normalize(segment)
        let tokens = normalized.split(separator: " ").map(String.init)
        guard !tokens.isEmpty else { return [] }
        let tokenSet = Set(tokens)
        let padded = " \(normalized) "
        func has(_ phrase: String) -> Bool { padded.contains(" \(phrase) ") }

        var version: OpenShareRecordingVersion = []
        if tokenSet.contains("live") || tokenSet.contains("unplugged") || has("en vivo") || has("ao vivo") || has("en directo") {
            version.insert(.live)
        }
        if !tokenSet.isDisjoint(with: ["remix", "remixed", "rmx", "rework", "reworked", "bootleg", "flip"]) {
            version.insert(.remix)
        }
        for (index, token) in tokens.enumerated() where token == "mix" {
            let before = index > 0 ? tokens[index - 1] : ""
            if !["original", "extended", "radio", "album", "single", "main"].contains(before) {
                version.insert(.remix)
            }
        }
        if !tokenSet.isDisjoint(with: ["acoustic", "unplugged", "acustico", "acustica"]) { version.insert(.acoustic) }
        if tokenSet.contains("instrumental") || has("off vocal") || tokens == ["inst"] { version.insert(.instrumental) }
        if tokens.contains(where: { $0.hasPrefix("remaster") }) { version.insert(.remaster) }
        if tokenSet.contains("explicit") || tokenSet.contains("dirty") { version.insert(.explicit) }
        if tokenSet.contains("clean") || tokenSet.contains("censored") { version.insert(.clean) }
        if has("radio edit") || has("radio version") || has("radio mix") || has("single edit") || has("short edit")
            || tokens == ["edit"] {
            version.insert(.radioEdit)
        }
        if tokenSet.contains("extended") { version.insert(.extended) }
        if tokenSet.contains("cover") || has("covered by") { version.insert(.cover) }
        if tokenSet.contains("karaoke") || has("backing track") || has("sing along") || tokenSet.contains("singalong") {
            version.insert(.karaoke)
        }
        if has("sped up") || has("speed up") || tokenSet.contains("spedup") || tokenSet.contains("nightcore") {
            version.insert(.spedUp)
        }
        if tokenSet.contains("slowed") { version.insert(.slowed) }
        if tokenSet.contains("demo") { version.insert(.demo) }
        return version
    }

    static func isNoise(_ segment: String) -> Bool {
        let normalized = normalize(segment)
        guard !normalized.isEmpty else { return true }
        if normalized.hasPrefix("from ") || normalized.hasPrefix("taken from ") || normalized.hasPrefix("theme from ") {
            return true
        }
        let tokens = normalized.split(separator: " ").map(String.init)
        if tokens.contains("soundtrack") || tokens.contains("ost") || normalized.contains("motion picture") {
            return true
        }
        return tokens.allSatisfy { token in
            noiseWords.contains(token) || (token.count == 4 && token.allSatisfy(\.isNumber))
        }
    }

    private enum Piece {
        case text(String)
        case bracketed(String)
    }

    private static func bracketPieces(_ text: String) -> [Piece] {
        var pieces: [Piece] = []
        var plain = ""
        var inner = ""
        var depth = 0
        for char in text {
            if "([{".contains(char) {
                if depth == 0 {
                    if !plain.isEmpty { pieces.append(.text(plain)) }
                    plain = ""
                } else {
                    inner.append(char)
                }
                depth += 1
            } else if ")]}".contains(char), depth > 0 {
                depth -= 1
                if depth == 0 {
                    pieces.append(.bracketed(inner.trimmingCharacters(in: .whitespaces)))
                    inner = ""
                } else {
                    inner.append(char)
                }
            } else if depth > 0 {
                inner.append(char)
            } else {
                plain.append(char)
            }
        }
        if depth > 0, !inner.isEmpty { pieces.append(.bracketed(inner.trimmingCharacters(in: .whitespaces))) }
        if !plain.isEmpty { pieces.append(.text(plain)) }
        return pieces
    }

    private static func featuredNames(in segment: String) -> [String]? {
        guard let range = firstMatchRange(leadingFeaturedRegex, in: segment) else { return nil }
        let names = splitArtists(String(segment[range.upperBound...]))
        return names.isEmpty ? nil : names
    }

    private static func firstMatchRange(_ regex: NSRegularExpression, in text: String) -> Range<String.Index>? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, options: [], range: range) else { return nil }
        return Range(match.range, in: text)
    }

    private static func replaceMatches(_ regex: NSRegularExpression, in text: String, with replacement: String) -> String {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: replacement)
    }

    private static func unifyStructure(_ text: String) -> String {
        var out = ""
        for scalar in text.precomposedStringWithCompatibilityMapping.unicodeScalars {
            if dashes.contains(scalar) {
                out.append("-")
            } else if apostrophes.contains(scalar) {
                out.append("'")
            } else if doubleQuotes.contains(scalar) {
                out.append("\"")
            } else if scalar == "\u{FF5C}" || scalar == "\u{2502}" {
                out.append("|")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out.replacingOccurrences(of: "\t", with: " ")
    }

    private static func isStrippedMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0300...0x036F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F:
            return true
        case 0x0591...0x05BD, 0x05BF, 0x05C1...0x05C2, 0x05C4...0x05C5, 0x05C7:
            return true
        case 0x0640, 0x064B...0x065F, 0x0670:
            return true
        case 0x00AD, 0x200B...0x200F, 0x2060, 0xFE00...0xFE0F, 0xFEFF:
            return true
        default:
            return false
        }
    }

    private static func maySplit(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar {
            case ",", ";", "&", "/", "\u{00D7}", "\u{3001}", ".": return true
            default: continue
            }
        }
        for token in text.split(whereSeparator: { $0.isWhitespace }) where token.utf8.count <= 9 {
            if splitWords.contains(token.lowercased()) { return true }
        }
        return false
    }

    private static func mayNameFeature(_ text: String) -> Bool {
        text.range(of: "feat", options: .caseInsensitive) != nil || text.range(of: "ft", options: .caseInsensitive) != nil
    }

    private static let splitWords: Set<String> = ["feat", "ft", "featuring", "with", "vs", "x", "and"]

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    private static func dedupeNames(_ names: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for name in names {
            let key = normalize(name)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(name)
        }
        return out
    }

    private static let apostrophes: Set<Unicode.Scalar> = ["\u{2018}", "\u{2019}", "\u{201A}", "\u{201B}", "\u{2032}", "\u{00B4}", "\u{0060}", "\u{02BC}", "\u{FF07}"]
    private static let doubleQuotes: Set<Unicode.Scalar> = ["\u{201C}", "\u{201D}", "\u{201E}", "\u{201F}", "\u{2033}", "\u{00AB}", "\u{00BB}", "\u{FF02}"]
    private static let dashes: Set<Unicode.Scalar> = ["\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{2014}", "\u{2015}", "\u{2212}", "\u{FE58}", "\u{FE63}", "\u{FF0D}"]

    private static let letterFolds: [Unicode.Scalar: String] = [
        "ø": "o", "Ø": "O", "æ": "ae", "Æ": "AE", "œ": "oe", "Œ": "OE", "ß": "ss", "ẞ": "SS",
        "đ": "d", "Đ": "D", "ð": "d", "Ð": "D", "þ": "th", "Þ": "TH", "ł": "l", "Ł": "L",
        "ı": "i", "ħ": "h", "Ħ": "H", "ŧ": "t", "Ŧ": "T",
    ]

    private static let trailingTags: [([String], OpenShareRecordingVersion)] = [
        (["slowed", "and", "reverb"], .slowed),
        (["slowed", "reverb"], .slowed),
        (["karaoke", "version"], .karaoke),
        (["acoustic", "version"], .acoustic),
        (["live", "version"], .live),
        (["radio", "edit"], .radioEdit),
        (["extended", "mix"], .extended),
        (["sped", "up"], .spedUp),
        (["slowed"], .slowed),
        (["nightcore"], .spedUp),
        (["remix"], .remix),
        (["cover"], .cover),
        (["karaoke"], .karaoke),
        (["instrumental"], .instrumental),
    ]

    private static let noiseWords: Set<String> = [
        "official", "oficial", "music", "musical", "video", "videoclip", "clip", "audio", "lyric", "lyrics", "letra",
        "visualizer", "visualiser", "hd", "hq", "4k", "1080p", "720p", "mv", "m", "v", "topic", "original", "version",
        "album", "single", "mono", "stereo", "bonus", "track", "full", "explicit", "clean", "mix", "deluxe", "edition",
        "expanded", "anniversary", "special", "standard", "remastered", "remaster", "the", "with", "and", "in", "of",
        "a", "new", "vevo", "premiere", "animated", "color", "coded", "subtitled", "sub", "esp", "eng",
    ]
}
