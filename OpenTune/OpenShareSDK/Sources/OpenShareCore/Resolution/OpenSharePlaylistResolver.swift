import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/** What the SDK makes of a pasted string, without I/O. */
public enum OpenShareLinkDetection: Hashable, Sendable {
    /** Nothing but whitespace. */
    case empty
    /** A playlist link; `reference.provider` says which provider reads it. */
    case playlist(OpenSharePlaylistReference)
    /** A provider's short link, which `OpenSharePlaylistResolver.resolve` must expand first. */
    case shortLink(provider: OpenShareProviderID, url: URL)
    /** Not usable: `.invalidURL`, `.unsupportedProvider(host:)` or `.notAPlaylist(reason:)`. */
    case invalid(OpenShareError)
}

/**
 * Turns pasted text into an `OpenSharePlaylistReference` using the registered providers.
 *
 * `detect` is purely syntactic. `resolve` additionally expands short links, following
 * redirects by hand so that every hop is checked: https, default port, no credentials, and a
 * host the provider that claimed the short link advertises in its `urlPatterns`.
 * No page content is ever parsed; only `Location` headers are read.
 */
public struct OpenSharePlaylistResolver: Sendable {
    private let registry: OpenShareProviderRegistry
    private let session: URLSession

    /** Seconds a single short-link request may take. */
    static let requestTimeout: TimeInterval = 15
    /** Most body bytes read when a short link has to be requested with GET. */
    static let maxProbeBytes = 4 * 1024

    /** No cookies, no cache, no stored credentials, 15-second timeouts. */
    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = requestTimeout
        configuration.timeoutIntervalForResource = requestTimeout * 2
        return URLSession(configuration: configuration)
    }()

    /** [session] nil uses an ephemeral session without cookies or cache and with 15-second timeouts. */
    public init(registry: OpenShareProviderRegistry, session: URLSession? = nil) {
        self.registry = registry
        self.session = session ?? Self.defaultSession
    }

    // MARK: Detection

    /**
     * Classifies [input] without I/O. Whitespace is trimmed; then the input must be a single
     * https link (or a URI form a provider recognizes, such as `spotify:playlist:…`) no longer
     * than `OpenShareLimits.maxURLLength`, without credentials, a non-default port or an
     * IP-literal host. A bare "host/path" is accepted for hosts a registered provider lists.
     */
    public func detect(_ input: String) -> OpenShareLinkDetection {
        let text = OpenShareLinkSyntax.trimmed(input)
        guard !text.isEmpty else { return .empty }
        let providers = registry.providers
        let hint = Self.hint(for: providers)
        if let problem = OpenShareLinkSyntax.precheck(text, hint: hint) { return .invalid(problem) }

        // Provider URI schemes ("spotify:playlist:…"): never anything that could be opened as a web or file URL.
        if let scheme = OpenShareLinkSyntax.scheme(of: text), !OpenShareLinkSyntax.neverProviderSchemes.contains(scheme),
           !text.contains("//"), let detection = Self.ask(providers, text, fallbackURL: nil) {
            return detection
        }

        let hosts = Set(providers.flatMap { $0.urlPatterns.flatMap(\.hosts) }.map { $0.lowercased() })
        switch OpenShareLinkSyntax.parseHTTPS(text, bareHosts: hosts, hint: hint) {
        case let .failure(error):
            return .invalid(error)
        case let .success(link):
            if let detection = Self.ask(providers, link.url.absoluteString, fallbackURL: link.url) { return detection }
            return .invalid(.unsupportedProvider(host: link.host))
        }
    }

    private static func ask(_ providers: [any OpenShareProvider], _ text: String, fallbackURL: URL?) -> OpenShareLinkDetection? {
        for provider in providers {
            switch provider.recognize(text) {
            case .notRecognized:
                continue
            case var .playlist(reference):
                if reference.canonicalURL == nil, let fallbackURL { reference.canonicalURL = strippingTracking(fallbackURL) }
                return .playlist(reference)
            case let .shortLink(url):
                return .shortLink(provider: provider.id, url: url)
            case let .rejected(error):
                return .invalid(error)
            }
        }
        return nil
    }

    // MARK: Resolution

    /**
     * `detect`, plus safe expansion of short links. At most `OpenShareLimits.maxRedirects`
     * redirects are followed, each validated before it is requested; the link the chain ends
     * on must be a playlist. Throws `OpenShareError`, or `CancellationError` when the task is cancelled.
     */
    public func resolve(_ input: String) async throws -> OpenSharePlaylistReference {
        switch detect(input) {
        case .empty:
            throw OpenShareError.invalidURL(reason: "Paste a playlist link first.")
        case let .invalid(error):
            throw error
        case let .playlist(reference):
            return reference
        case let .shortLink(provider, url):
            return try await expand(url, claimedBy: provider)
        }
    }

    private static let notAPlaylistLink = "That short link doesn't lead to a playlist. Open it in a browser and copy the full playlist link instead."

    private func expand(_ start: URL, claimedBy providerID: OpenShareProviderID) async throws -> OpenSharePlaylistReference {
        guard let provider = registry.provider(for: providerID) else {
            throw OpenShareError.unsupportedProvider(host: OpenShareLinkSyntax.normalizedHost(start) ?? "that site")
        }
        let allowedHosts = Set(provider.urlPatterns.flatMap(\.hosts).map { $0.lowercased() })
        var current = start
        try Self.validateHop(current, allowedHosts: allowedHosts)
        var seen: Set<String> = [current.absoluteString]

        for _ in 0..<OpenShareLimits.maxRedirects {
            try Task.checkCancellation()
            let response = try await probe(current)
            guard (300..<400).contains(response.statusCode) else {
                switch response.statusCode {
                case 200..<300: throw OpenShareError.invalidURL(reason: Self.notAPlaylistLink)
                case 404, 410: throw OpenShareError.notFound("That short link")
                case 429: throw OpenShareError.rateLimited(retryAfterSeconds: nil)
                default: throw OpenShareError.network("The short link couldn't be opened (HTTP \(response.statusCode)). Copy the full playlist link instead.")
                }
            }
            guard let location = response.value(forHTTPHeaderField: "Location"), !location.isEmpty,
                  location.utf8.count <= OpenShareLimits.maxURLLength,
                  let next = URL(string: location, relativeTo: current)?.absoluteURL else {
                throw OpenShareError.invalidURL(reason: Self.notAPlaylistLink)
            }
            try Self.validateHop(next, allowedHosts: allowedHosts)
            guard seen.insert(next.absoluteString).inserted else {
                throw OpenShareError.invalidURL(reason: "That short link redirects in a loop.")
            }
            switch detect(next.absoluteString) {
            case let .playlist(reference):
                return reference
            case .shortLink, .invalid(.unsupportedProvider):
                current = next
            case let .invalid(error):
                throw error
            case .empty:
                throw OpenShareError.invalidURL(reason: Self.notAPlaylistLink)
            }
        }
        throw OpenShareError.invalidURL(reason: "That short link redirects too many times.")
    }

    private static func validateHop(_ url: URL, allowedHosts: Set<String>) throws {
        if let problem = OpenShareLinkSyntax.hopProblem(url) {
            throw OpenShareError.invalidURL(reason: "That short link wasn't followed because \(problem).")
        }
        guard let host = OpenShareLinkSyntax.normalizedHost(url), allowedHosts.contains(host) else {
            throw OpenShareError.invalidURL(reason: "That short link leads to a site that isn't supported, so it wasn't followed.")
        }
    }

    /** The response headers for [url] without following redirects: HEAD, or GET when HEAD isn't allowed. */
    private func probe(_ url: URL) async throws -> HTTPURLResponse {
        let head = try await request(url, method: "HEAD")
        guard head.statusCode == 405 || head.statusCode == 501 else { return head }
        try Task.checkCancellation()
        return try await request(url, method: "GET")
    }

    private func request(_ url: URL, method: String) async throws -> HTTPURLResponse {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: Self.requestTimeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("*/*", forHTTPHeaderField: "Accept")
        do {
            return try await OpenShareTransport.data(for: request, session: session, limit: .truncate(Self.maxProbeBytes)).response
        } catch {
            if OpenShareTransport.isCancellation(error) { throw CancellationError() }
            throw OpenShareError.wrap(error)
        }
    }

    // MARK: Helpers

    static let trackingParameters: Set<String> = [
        "si", "feature", "pt", "nd", "context", "dl_branch", "_branch_match_id", "_branch_referrer", "ls", "app",
        "itsct", "itscg", "at", "ct", "mt", "uo", "pp", "go", "fbclid", "gclid", "igshid", "mc_cid", "mc_eid",
    ]

    /** [url] without tracking parameters (`si`, `utm_*`, `feature`, `itsct`, …) and without its fragment. */
    public static func strippingTracking(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        components.fragment = nil
        if let items = components.percentEncodedQueryItems {
            let kept = items.filter { item in
                let name = (item.name.removingPercentEncoding ?? item.name).lowercased()
                return !trackingParameters.contains(name) && !name.hasPrefix("utm_")
            }
            components.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        }
        return components.url ?? url
    }

    /** The registered providers as a phrase for UI, e.g. "Spotify and Apple Music playlist links". */
    public var supportedProvidersDescription: String {
        Self.describe(registry.providers)
    }

    private static func names(_ providers: [any OpenShareProvider], conjunction: String = "and") -> String? {
        let names = providers.map(\.displayName)
        switch names.count {
        case 0: return nil
        case 1: return names[0]
        default: return names.dropLast().joined(separator: ", ") + " \(conjunction) " + names[names.count - 1]
        }
    }

    private static func describe(_ providers: [any OpenShareProvider]) -> String {
        names(providers).map { "\($0) playlist links" } ?? "Playlist links"
    }

    private static func hint(for providers: [any OpenShareProvider]) -> String {
        names(providers, conjunction: "or").map { "Paste a \($0) playlist link." } ?? ""
    }
}
