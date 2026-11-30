import Foundation

public enum OpenShareArtworkHosts {
    public static let allowedSuffixes: [String] = ["scdn.co", "spotifycdn.com", "mzstatic.com"]

    public static func isAllowed(host: String) -> Bool {
        let lower = host.lowercased()
        return allowedSuffixes.contains { lower == $0 || lower.hasSuffix("." + $0) }
    }
}
