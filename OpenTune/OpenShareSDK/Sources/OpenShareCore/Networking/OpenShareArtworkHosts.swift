import Foundation

/**
 * Where playlist artwork may be downloaded from. Only the image hosts the providers use:
 * Spotify's image CDNs and Apple's artwork host. Anything else is refused, including on
 * redirect — a crafted playlist file can otherwise make the app GET an arbitrary public
 * https URL, and a redirect can carry the request off the original host. The suffix match
 * also bounds DNS-rebinding exposure: an attacker would need control of one of these
 * hosts' DNS to point it at a private address.
 */
public enum OpenShareArtworkHosts {
    /** Host suffixes artwork may be downloaded from (the host itself or any subdomain). */
    public static let allowedSuffixes: [String] = ["scdn.co", "spotifycdn.com", "mzstatic.com"]

    /** True when [host] is one of the artwork hosts, or a subdomain of one. */
    public static func isAllowed(host: String) -> Bool {
        let lower = host.lowercased()
        return allowedSuffixes.contains { lower == $0 || lower.hasSuffix("." + $0) }
    }
}
