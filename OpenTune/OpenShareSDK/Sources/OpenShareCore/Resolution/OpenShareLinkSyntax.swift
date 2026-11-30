import Foundation

struct OpenShareParsedLink: Hashable, Sendable {
    var url: URL
    var host: String
    var pathSegments: [String]
    var queryItems: [URLQueryItem]
}

enum OpenShareLinkSyntax {
    static let neverProviderSchemes: Set<String> = [
        "http", "https", "file", "javascript", "data", "ftp", "ftps", "sftp", "blob", "about", "vbscript", "ws", "wss",
        "mailto", "tel", "sms", "ssh", "smb", "chrome", "view-source", "intent", "content",
    ]

    static func trimmed(_ input: String) -> String {
        input.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func precheck(_ input: String, hint: String) -> OpenShareError? {
        guard input.utf8.count <= OpenShareLimits.maxURLLength else {
            return .invalidURL(reason: "That link is too long to be a playlist link.")
        }
        let forbidden = input.unicodeScalars.contains { scalar in
            CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
                || scalar == "\\" || scalar.properties.generalCategory == .format
        }
        guard !forbidden else {
            return .invalidURL(reason: joined("That doesn't look like a single link.", hint))
        }
        return nil
    }

    static func scheme(of input: String) -> String? {
        guard let colon = input.firstIndex(of: ":") else { return nil }
        let candidate = input[..<colon]
        guard let first = candidate.unicodeScalars.first, isASCIILetter(first) else { return nil }
        let legal = candidate.unicodeScalars.allSatisfy { isASCIILetter($0) || isASCIIDigit($0) || $0 == "+" || $0 == "-" || $0 == "." }
        return legal ? candidate.lowercased() : nil
    }

    static func parseHTTPS(_ input: String, bareHosts: Set<String>, hint: String = "") -> Result<OpenShareParsedLink, OpenShareError> {
        let text = trimmed(input)
        guard !text.isEmpty else { return .failure(.invalidURL(reason: "Paste a playlist link first.")) }
        if let problem = precheck(text, hint: hint) { return .failure(problem) }

        let lowered = text.lowercased()
        let withScheme: String
        if !lowered.contains("://"), bareHosts.contains(where: { lowered == $0 || lowered.hasPrefix($0 + "/") || lowered.hasPrefix($0 + "?") }) {
            withScheme = "https://" + text
        } else {
            withScheme = text
        }

        let invalid = OpenShareError.invalidURL(reason: joined("That isn't a valid link.", hint))
        guard let scheme = scheme(of: withScheme) else { return .failure(invalid) }
        guard scheme == "https" else {
            if scheme == "http" {
                return .failure(.invalidURL(reason: joined("Only secure (https) links are accepted.", hint)))
            }
            return .failure(.invalidURL(reason: joined("Links starting with “\(scheme):” aren't supported.", hint)))
        }
        guard withScheme.lowercased().hasPrefix("https://"), let components = URLComponents(string: withScheme) else { return .failure(invalid) }
        guard components.user == nil, components.password == nil else {
            return .failure(.invalidURL(reason: joined("That link contains sign-in details, so it won't be opened.", hint)))
        }
        if let port = components.port, port != 443 {
            return .failure(.invalidURL(reason: joined("That link uses an unexpected port.", hint)))
        }
        guard let rawHost = components.host, !rawHost.isEmpty else { return .failure(invalid) }
        var host = rawHost.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !isIPLiteral(host) else {
            return .failure(.invalidURL(reason: joined("Links to numeric addresses aren't accepted.", hint)))
        }
        guard isDNSName(host) else { return .failure(invalid) }

        var normalized = components
        normalized.scheme = "https"
        normalized.host = host
        normalized.port = nil
        guard let url = normalized.url else { return .failure(invalid) }
        let segments = components.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        return .success(OpenShareParsedLink(url: url, host: host, pathSegments: segments, queryItems: components.queryItems ?? []))
    }

    static func hopProblem(_ url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return "it isn't a valid URL" }
        guard components.scheme?.lowercased() == "https" else { return "it isn't a secure (https) address" }
        guard components.user == nil, components.password == nil else { return "it contains sign-in details" }
        if let port = components.port, port != 443 { return "it uses an unexpected port" }
        guard let host = normalizedHost(url), !isIPLiteral(host), isDNSName(host) else { return "its host isn't a plain domain name" }
        return nil
    }

    static func normalizedHost(_ url: URL) -> String? {
        guard var host = URLComponents(url: url, resolvingAgainstBaseURL: true)?.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    static func isIPLiteral(_ host: String) -> Bool {
        if host.contains(":") || host.hasPrefix("[") { return true }
        guard let last = host.split(separator: ".").last else { return false }
        if last.unicodeScalars.allSatisfy(isASCIIDigit) { return true }
        let lowered = last.lowercased()
        if lowered.hasPrefix("0x") {
            return lowered.dropFirst(2).unicodeScalars.allSatisfy { isASCIIDigit($0) || ("a"..."f").contains($0) }
        }
        return false
    }

    static func isDNSName(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.count <= 253 else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return labels.allSatisfy { label in
            !label.isEmpty && label.utf8.count <= 63 && !label.hasPrefix("-") && !label.hasSuffix("-")
                && label.unicodeScalars.allSatisfy { isASCIILetter($0) || isASCIIDigit($0) || $0 == "-" }
        }
    }

    static func isASCIILetter(_ scalar: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
    }

    static func isASCIIDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("0"..."9").contains(scalar)
    }

    static func isAlphanumeric(_ text: String) -> Bool {
        !text.isEmpty && text.unicodeScalars.allSatisfy { isASCIILetter($0) || isASCIIDigit($0) }
    }

    private static func joined(_ message: String, _ hint: String) -> String {
        hint.isEmpty ? message : "\(message) \(hint)"
    }
}
