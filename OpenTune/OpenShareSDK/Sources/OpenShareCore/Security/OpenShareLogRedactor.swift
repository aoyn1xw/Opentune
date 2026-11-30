import Foundation

public enum OpenShareLogRedactor {
    public static let placeholder = "<redacted>"

    private static let sensitiveKeys = [
        "access_token", "refresh_token", "id_token", "token", "code", "client_secret", "code_verifier", "state", "password",
        "passwd", "secret", "api_key", "api-key", "apikey", "authorization", "cookie", "session", "sessionid", "auth",
    ]

    private struct Rule: @unchecked Sendable {
        let regex: NSRegularExpression
        let template: String
    }

    private static let rules: [Rule] = {
        let keys = sensitiveKeys.joined(separator: "|")
        let patterns: [(String, String)] = [
            (#"\b(authorization["']?\s*[:=]\s*["']?)((?:bearer|basic)\s+)?[^\s"',;]+"#, "$1$2\(placeholder)"),
            (#"\b(bearer)\s+[A-Za-z0-9\-._~+/]+=*"#, "$1 \(placeholder)"),
            (#"("(?:"# + keys + #")"\s*:\s*)"(?:[^"\\]|\\.)*""#, "$1\"\(placeholder)\""),
            (#"("(?:"# + keys + #")"\s*:\s*)[^"\s,}\]]+"#, "$1\"\(placeholder)\""),
            (#"(?<![A-Za-z0-9_])("# + keys + #")=[^&\s#"'<>]*"#, "$1=\(placeholder)"),
        ]
        return patterns.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { Rule(regex: $0, template: template) }
        }
    }()

    public static func redact(_ text: String) -> String {
        var result = text
        for rule in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = rule.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: rule.template)
        }
        return result
    }

    public static func redact(_ url: URL) -> String {
        var text = url.absoluteString
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false), components.user != nil || components.password != nil {
            components.user = nil
            components.password = nil
            text = components.string ?? "<unprintable URL>"
        }
        return redact(text)
    }
}
