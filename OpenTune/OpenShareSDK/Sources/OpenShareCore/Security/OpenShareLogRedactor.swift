import Foundation

/**
 * Removes secrets from text destined for logs and diagnostics: bearer tokens, Authorization
 * headers, and the values of OAuth parameters (`access_token`, `refresh_token`, `code`,
 * `client_secret`, `code_verifier`, `state`…) in query strings, form bodies and JSON. It also
 * covers API keys, cookies, sessions and bare `secret`/`password`/`auth` values.
 * It errs on the side of removing too much.
 */
public enum OpenShareLogRedactor {
    /** What replaces a secret. */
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
            // Authorization: Bearer abc / "Authorization": "Basic abc" / authorization=abc
            (#"\b(authorization["']?\s*[:=]\s*["']?)((?:bearer|basic)\s+)?[^\s"',;]+"#, "$1$2\(placeholder)"),
            // A bearer token anywhere else.
            (#"\b(bearer)\s+[A-Za-z0-9\-._~+/]+=*"#, "$1 \(placeholder)"),
            // JSON string values: "access_token": "abc"
            (#"("(?:"# + keys + #")"\s*:\s*)"(?:[^"\\]|\\.)*""#, "$1\"\(placeholder)\""),
            // JSON non-string values: "code": 1234
            (#"("(?:"# + keys + #")"\s*:\s*)[^"\s,}\]]+"#, "$1\"\(placeholder)\""),
            // Query strings, fragments and form bodies: code=abc&state=def
            (#"(?<![A-Za-z0-9_])("# + keys + #")=[^&\s#"'<>]*"#, "$1=\(placeholder)"),
        ]
        return patterns.compactMap { pattern, template in
            (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])).map { Rule(regex: $0, template: template) }
        }
    }()

    /** [text] with every recognized secret replaced by `placeholder`. */
    public static func redact(_ text: String) -> String {
        var result = text
        for rule in rules {
            let range = NSRange(result.startIndex..., in: result)
            result = rule.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: rule.template)
        }
        return result
    }

    /** [url] as text, without its user/password and with secret query or fragment values replaced. */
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
