import Foundation

/**
 * Text normalization for matching: folds titles and artist names from different
 * services into comparable forms, and reads the recording-version tags ("Live",
 * "Remix", "Remastered 2011"…) and featured artists out of titles. Public because
 * destination adapters and tests find the helpers useful. Pure functions; safe to
 * call from any thread.
 */
public enum OpenShareTrackNormalizer {

    // MARK: - Public helpers

    /**
     * The comparable "core" of [title]: folded (case, diacritics, punctuation) with featured
     * artists, recording-version tags and upload noise such as "(Official Video)" removed.
     * Unknown parentheticals stay: "(Taylor's Version)" names a different recording.
     */
    package static func normalizedTitle(_ title: String) -> String {
        parseTitle(title).core
    }

    /** A comparable form of an artist name: case, diacritics and punctuation folded ("Beyoncé" → "beyonce"). */
    package static func normalizedArtist(_ name: String) -> String {
        normalize(name)
    }

    /**
     * The recording-version flags named in [title] ("(Live)", " - Remastered 2011", "Kygo Remix"…),
     * plus `.explicit` / `.clean` when [isExplicit] says so.
     */
    public static func version(of title: String, isExplicit: Bool? = nil) -> OpenShareRecordingVersion {
        var version = parseTitle(title).version
        if isExplicit == true { version.insert(.explicit) }
        if isExplicit == false { version.insert(.clean) }
        return version
    }

    /** Artists a title credits as featured: "(feat. X)", "[ft. X & Y]", "featuring X", "(with X)". */
    package static func featuredArtists(in title: String) -> [String] {
        parseTitle(title).featured
    }

    /** An ISRC as 12 uppercase alphanumerics (hyphens and spaces dropped), or nil when it isn't one. */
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

    // MARK: - Strings

    /**
     * A comparable form of [text]: compatibility-decomposed (full-width → ASCII),
     * diacritics stripped ("é" → "e"), case-folded, curly quotes / dashes unified,
     * "&" and a free-standing "+" read as "and", apostrophes and periods dropped
     * ("Don't" → "dont", "R.E.M." → "rem"), "$" and "!" inside words read as
     * letters ("Ke$ha" → "kesha", "P!nk" → "pink"), any other punctuation turned
     * into a space, and whitespace collapsed. Only accents are stripped: marks that
     * spell a different word (kana voicing marks, Indic and Thai vowel signs) stay.
     */
    static func normalize(_ text: String) -> String {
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
        // Recompose what is left (Hangul syllables, voiced kana) so graphemes stay whole.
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
        return collapseWhitespace(out)
    }

    /** Title parse result, with the cleaned title in its original casing for building search queries. */
    struct ParsedTitle: Sendable, Hashable {
        var core: String
        var displayCore: String
        var version: OpenShareRecordingVersion
        var featured: [String]
    }

    /**
     * Splits [title] into its core (normalized, without featured artists, version
     * tags or upload noise like "(Official Music Video)" / " - Lyric Video" /
     * "| Topic"), the recording-version tags it carried, and the featured artists
     * it named ("(feat. X)", "[ft. X]", "featuring X", "(with X)").
     * Unknown parentheticals stay part of the core: "(Taylor's Version)" or
     * "(I Can't Get No) Satisfaction" name a different recording or the title itself.
     */
    static func parseTitle(_ title: String) -> ParsedTitle {
        var version: OpenShareRecordingVersion = []
        var featured: [String] = []
        let text = unifyStructure(title)

        // "Song | Topic", "Song | Official Video", "Song | Artist": pipes carry metadata.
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

        // Bracketed segments.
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

        // " - Remastered 2011", " - Live at Wembley", " - From \"Movie\"".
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

        // Inline "Song feat. X" / "Song ft. X" / "Song featuring X".
        if mayNameFeature(remaining),
           let range = remaining.range(of: #"\s(feat\.?|ft\.?|featuring)\s+"#, options: [.regularExpression, .caseInsensitive]) {
            let names = String(remaining[range.upperBound...])
            featured += splitArtists(names)
            remaining = String(remaining[..<range.lowerBound])
        }

        // Bare trailing tags: "Song Remix", "Song Sped Up", "Song Slowed + Reverb".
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
            // A title that is only a tag ("Live") or only symbols ("?", "🔥") is still a title.
            displayCore = collapseWhitespace(title)
            core = normalize(title)
            if core.isEmpty { core = displayCore.lowercased() }
        }
        return ParsedTitle(core: core, displayCore: displayCore, version: version, featured: dedupeNames(featured))
    }

    // MARK: - Artists

    /**
     * The individual names in an artist credit, in order: split on ",", ";", "&",
     * "×", " / ", and the words "x", "and", "feat.", "ft.", "featuring", "with",
     * "vs."; "A, B & C feat. D" → ["A", "B", "C", "D"]. Splitting is deliberately
     * eager, so a band such as "Simon & Garfunkel" is split too; the matcher keeps
     * such names intact by also comparing every credit unsplit.
     */
    public static func splitArtists(_ credit: String) -> [String] {
        var text = unifyStructure(credit)
        if !maySplit(text) {
            let name = text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]")))
            return normalize(name).isEmpty ? [] : [name]
        }
        let leading = #"^\s*(feat\.?|ft\.?|featuring|with)\s+"#
        if let range = text.range(of: leading, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(range)
        }
        // Credit words first, so "Lil Nas X feat. …" doesn't read "X" as a separator.
        let separators = [
            #"\s+(feat\.?|ft\.?|featuring|with|vs\.?)\s+"#,
            #"\s+(feat\.|ft\.)"#,
            #"\s*[,;&\u00D7\uFF0C\u3001]\s*"#,
            #"\s+/\s+"#,
            #"\s+(x|and)\s+"#,
        ]
        let sentinel = "\u{1F}"
        for pattern in separators {
            text = text.replacingOccurrences(of: pattern, with: sentinel, options: [.regularExpression, .caseInsensitive])
        }
        let names = text.components(separatedBy: sentinel).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "()[]")))
        }.filter { !$0.isEmpty }
        return dedupeNames(names)
    }

    /**
     * Every comparable key for [artists]: each full credit and each split name,
     * normalized, plus the same without a leading "the " ("The Weeknd" ↔ "Weeknd").
     */
    static func artistKeySet(_ artists: [String]) -> Set<String> {
        var keys = Set<String>()
        for credit in artists {
            keys.formUnion(artistKeys(credit))
            for name in splitArtists(credit) {
                keys.formUnion(artistKeys(name))
            }
        }
        return keys
    }

    /** Normalized keys for one name: itself and without a leading "the ". */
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

    // MARK: - Similarity

    /**
     * Fuzzy similarity of two already-normalized strings in 0...1 (a heuristic for
     * ordering and thresholds, not a probability): the best of a
     * Levenshtein ratio on the text, the same on its sorted tokens, token overlap
     * (Dice), and token containment (one side's words all present in the other).
     */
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

    /** 1 − edit distance / longer length. */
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

    // MARK: - Version tags

    /** Version tags named in a bracketed or dash-separated title segment. */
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

    /** True for segments that only describe the upload or release, e.g. "(Official Music Video)", "(From \"Frozen\")". */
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

    // MARK: - Private helpers

    private enum Piece {
        case text(String)
        case bracketed(String)
    }

    /** Splits text into plain runs and top-level (…) / […] / {…} contents; an unclosed bracket runs to the end. */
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

    /** Featured names when [segment] starts with feat./ft./featuring/with; otherwise nil. */
    private static func featuredNames(in segment: String) -> [String]? {
        let pattern = #"^\s*(feat\.?|ft\.?|featuring|with)\s+"#
        guard let range = segment.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let names = splitArtists(String(segment[range.upperBound...]))
        return names.isEmpty ? nil : names
    }

    /** NFKC (full-width brackets → ASCII) with dashes and quotes unified, case kept. */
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

    /** True for marks that are accents on a base letter (and for invisible format characters). */
    private static func isStrippedMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x0300...0x036F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F:
            return true // combining diacritical marks
        case 0x0591...0x05BD, 0x05BF, 0x05C1...0x05C2, 0x05C4...0x05C5, 0x05C7:
            return true // Hebrew points
        case 0x0640, 0x064B...0x065F, 0x0670:
            return true // Arabic tatweel and vowel marks
        case 0x00AD, 0x200B...0x200F, 0x2060, 0xFE00...0xFE0F, 0xFEFF:
            return true // soft hyphen, zero-width and variation selectors
        default:
            return false
        }
    }

    /** Cheap test for whether a credit could contain a separator, so plain names skip the regular expressions. */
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

    /** Cheap test for an inline "feat." / "ft." / "featuring". */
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

    /** Trailing unbracketed tags, longest first. */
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
