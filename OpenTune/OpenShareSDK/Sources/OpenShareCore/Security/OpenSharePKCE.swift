import Foundation

/** PKCE (RFC 7636) values: the code verifier, its S256 challenge and the OAuth `state`. */
public enum OpenSharePKCE {
    /** RFC 7636 §4.1 "unreserved" characters: ALPHA / DIGIT / "-" / "." / "_" / "~". */
    public static let unreservedCharacters: [Character] = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    /** Legal verifier lengths (RFC 7636 §4.1). */
    public static let verifierLengthRange = 43...128

    /** A high-entropy verifier of [length] (clamped to 43...128) unreserved characters. */
    public static func makeCodeVerifier(length: Int = 64) -> String {
        var rng = SystemRandomNumberGenerator()
        return makeCodeVerifier(length: length, using: &rng)
    }

    /** As `makeCodeVerifier(length:)`, drawing from [rng] (for deterministic tests). */
    public static func makeCodeVerifier<R: RandomNumberGenerator>(length: Int = 64, using rng: inout R) -> String {
        let count = min(max(length, verifierLengthRange.lowerBound), verifierLengthRange.upperBound)
        var result = ""
        result.reserveCapacity(count)
        for _ in 0..<count {
            // `Int.random(in:using:)` is uniform (no modulo bias).
            result.append(unreservedCharacters[Int.random(in: 0..<unreservedCharacters.count, using: &rng)])
        }
        return result
    }

    /** True when [verifier] has a legal length and only unreserved characters. */
    public static func isValidCodeVerifier(_ verifier: String) -> Bool {
        verifierLengthRange.contains(verifier.count) && verifier.allSatisfy { unreservedCharacters.contains($0) }
    }

    /** BASE64URL(SHA256(ASCII(verifier))) without padding (RFC 7636 §4.2, method S256). */
    public static func codeChallenge(for verifier: String) -> String {
        base64URLEncoded(OpenShareSHA256.hash(verifier))
    }

    /** An unguessable `state` value: 32 random bytes, base64url (43 characters). */
    public static func makeState() -> String {
        var rng = SystemRandomNumberGenerator()
        return makeState(using: &rng)
    }

    /** As `makeState()`, drawing from [rng] (for deterministic tests). */
    public static func makeState<R: RandomNumberGenerator>(using rng: inout R) -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in bytes.indices { bytes[i] = UInt8.random(in: .min ... .max, using: &rng) }
        return base64URLEncoded(bytes)
    }

    /** Base64 with the URL-safe alphabet and no padding (RFC 4648 §5). */
    public static func base64URLEncoded(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /** Compares two strings in time that depends only on their lengths. */
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in a.indices { difference |= a[i] ^ b[i] }
        return difference == 0
    }
}
