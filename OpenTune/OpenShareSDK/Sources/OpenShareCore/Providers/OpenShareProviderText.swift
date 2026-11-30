import Foundation

/** Text clean-up shared by the built-in providers. Nothing here invents content. */
enum OpenShareProviderText {
    /** Trims and collapses whitespace; nil when nothing is left. */
    static func clean(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let collapsed = raw.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    /** "us-rc1-76-07839" → "USRC17607839"; nil unless it is 12 alphanumerics in ISRC shape. */
    static func normalizedISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = Array(raw.uppercased().unicodeScalars.filter { OpenShareLinkSyntax.isASCIILetter($0) || OpenShareLinkSyntax.isASCIIDigit($0) })
        guard cleaned.count == 12, raw.unicodeScalars.allSatisfy({ $0.isASCII }) else { return nil }
        guard cleaned[0...1].allSatisfy(OpenShareLinkSyntax.isASCIILetter), cleaned[5...11].allSatisfy(OpenShareLinkSyntax.isASCIIDigit) else { return nil }
        return String(String.UnicodeScalarView(cleaned))
    }

    /**
     * Plain text from a description that can contain HTML tags (`<a href=…>`) and entities
     * (`&amp;`, `&#x27;`). Tags are removed first, then entities decoded, so encoded markup
     * stays literal text.
     */
    static func cleanHTML(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        var stripped = ""
        stripped.reserveCapacity(raw.count)
        let chars = Array(raw)
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            // A tag starts with "<" followed by a letter, "/" or "!"; a lone "<" is text.
            if ch == "<", i + 1 < chars.count, chars[i + 1].isLetter || chars[i + 1] == "/" || chars[i + 1] == "!",
               let close = chars[(i + 1)...].firstIndex(of: ">") {
                stripped.append(" ")
                i = close + 1
                continue
            }
            stripped.append(ch)
            i += 1
        }
        return clean(decodeEntities(stripped))
    }

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ndash": "–", "mdash": "—", "hellip": "…", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "copy": "©", "reg": "®", "trade": "™",
    ]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let ch = text[index]
            guard ch == "&", let semicolon = text[index...].prefix(12).firstIndex(of: ";") else {
                result.append(ch)
                index = text.index(after: index)
                continue
            }
            let name = String(text[text.index(after: index)..<semicolon])
            if let decoded = decodeEntity(name) {
                result.append(decoded)
                index = text.index(after: semicolon)
            } else {
                result.append(ch)
                index = text.index(after: index)
            }
        }
        return result
    }

    private static func decodeEntity(_ name: String) -> String? {
        if let named = namedEntities[name.lowercased()] { return named }
        guard name.hasPrefix("#") else { return nil }
        let body = name.dropFirst()
        let value: UInt32?
        if body.first == "x" || body.first == "X" {
            value = UInt32(body.dropFirst(), radix: 16)
        } else {
            value = UInt32(body, radix: 10)
        }
        guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
        return String(Character(scalar))
    }
}
