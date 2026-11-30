import AuthenticationServices
import Foundation
import OpenTuneCore
import UIKit

/**
 * Spotify sign-in (Authorization Code + PKCE through ASWebAuthenticationSession)
 * and token custody. Tokens live only in the Keychain and are never logged.
 * Configuration comes from Info.plist (`OTSpotifyClientID`, `OTSpotifyRedirectURI`,
 * `OTSpotifyAccessMode`); nothing is hardcoded.
 */
@MainActor
final class SpotifyAuthService: NSObject, ObservableObject {
    enum State: Equatable {
        case signedOut
        case signingIn
        case signedIn(displayName: String?)
        case error(String)
    }

    static let shared = SpotifyAuthService()

    /** Spotify has no token revocation endpoint; signing out only forgets the tokens here. */
    static let signOutNote = "OpenTune has forgotten your Spotify sign-in. To remove its access completely, visit spotify.com/account/apps."
    static var manageAppsURL: URL { SpotifyEndpoints.manageAppsURL }

    private nonisolated static let tokenAccount = "spotify.token"
    private nonisolated static let profileAccount = "spotify.profile"

    @Published private(set) var state: State

    let configuration: SpotifyConfiguration
    private let keychain: KeychainStore
    private let session: URLSession
    private let tokenManager: SpotifyTokenManager
    private var webSession: ASWebAuthenticationSession?
    private var profile: SpotifyUser?

    /** The Web API client, authorized through this service's tokens. */
    private(set) lazy var api: SpotifyWebAPI = {
        let manager = tokenManager
        return SpotifyWebAPI(
            session: session,
            tokenProvider: { [weak self] in
                guard let self else { throw TransferError.notAuthorized(provider: .spotify) }
                return try await self.validAccessToken()
            },
            invalidateToken: { await manager.invalidateAccessToken() }
        )
    }()

    init(
        configuration: SpotifyConfiguration = SpotifyConfiguration(infoDictionary: Bundle.main.infoDictionary),
        keychain: KeychainStore = KeychainStore(),
        session: URLSession = .shared
    ) {
        self.configuration = configuration
        self.keychain = keychain
        self.session = session

        let storedToken = configuration.isEnabled ? (try? keychain.load(SpotifyToken.self, account: Self.tokenAccount)) ?? nil : nil
        let storedProfile = storedToken == nil ? nil : (try? keychain.load(SpotifyUser.self, account: Self.profileAccount)) ?? nil
        self.profile = storedProfile
        self.state = storedToken == nil ? .signedOut : .signedIn(displayName: storedProfile?.displayName ?? storedProfile?.id)

        let clientID = configuration.clientID
        let redirectURI = configuration.redirectURI
        self.tokenManager = SpotifyTokenManager(
            token: storedToken,
            refresher: { token in
                guard let clientID, let redirectURI else {
                    throw TransferError.providerUnavailable(provider: .spotify, reason: SpotifyConfiguration.unavailableMessage)
                }
                return try await SpotifyAuthClient(clientID: clientID, redirectURI: redirectURI, session: session).refresh(token)
            },
            persist: { token in
                if let token {
                    try? keychain.save(token, account: Self.tokenAccount)
                } else {
                    try? keychain.delete(account: Self.tokenAccount)
                }
            }
        )
        super.init()
    }

    var isSignedIn: Bool {
        if case .signedIn = state { return true }
        return false
    }

    var displayName: String? {
        if case let .signedIn(name) = state { return name }
        return nil
    }

    var availability: TransferAvailability { configuration.availability(isSignedIn: isSignedIn) }

    func descriptor() -> TransferProviderDescriptor {
        configuration.descriptor(isSignedIn: isSignedIn, accountName: displayName)
    }

    /** The API, once the build is configured and the user is signed in. */
    func authorizedAPI() throws -> SpotifyWebAPI {
        guard configuration.isEnabled else {
            throw TransferError.providerUnavailable(provider: .spotify, reason: SpotifyConfiguration.unavailableMessage)
        }
        guard isSignedIn else { throw TransferError.notAuthorized(provider: .spotify) }
        return api
    }

    /** A current access token, refreshed first when it's about to expire (one refresh at a time). */
    func validAccessToken() async throws -> String {
        do {
            return try await tokenManager.validAccessToken()
        } catch let error as TransferError {
            if case .notAuthorized = error { markSignedOut() }
            throw error
        }
    }

    // MARK: Sign in / out

    func signIn() async throws {
        guard let request = configuration.makeAuthorizationRequest() else {
            throw TransferError.providerUnavailable(provider: .spotify, reason: SpotifyConfiguration.unavailableMessage)
        }
        guard webSession == nil else { return }
        let previous = state
        state = .signingIn
        do {
            let callback = try await authenticate(url: request.url)
            let code: String
            do {
                code = try request.authorizationCode(from: callback)
            } catch {
                throw error.transferError
            }
            let client = SpotifyAuthClient(clientID: request.clientID, redirectURI: request.redirectURI, session: session)
            let token = try await client.exchange(code: code, codeVerifier: request.codeVerifier)
            await tokenManager.setToken(token)
            state = .signedIn(displayName: nil)
            do {
                let user = try await api.currentUser()
                profile = user
                try? keychain.save(user, account: Self.profileAccount)
                state = .signedIn(displayName: user.displayName ?? user.id)
            } catch let error as TransferError {
                // A development-mode build answers 403 for accounts that aren't allowlisted.
                if case .providerUnavailable = error {
                    await forgetTokens()
                    throw error
                }
                // Other profile failures (e.g. offline) leave the sign-in in place.
            }
        } catch {
            let transferError = Self.map(error)
            if transferError == .authorizationCancelled {
                if case .signedIn = previous { state = previous } else { state = .signedOut }
            } else {
                state = .error(transferError.userMessage)
            }
            throw transferError
        }
    }

    /** Forgets the tokens on this device. See `signOutNote` for removing access at Spotify. */
    func signOut() async {
        webSession?.cancel()
        webSession = nil
        await forgetTokens()
    }

    /** Clears a shown error without signing out. */
    func dismissError() {
        if case .error = state { state = isSignedInStored ? .signedIn(displayName: profile?.displayName ?? profile?.id) : .signedOut }
    }

    private var isSignedInStored: Bool { profile != nil }

    private func forgetTokens() async {
        await tokenManager.setToken(nil)
        try? keychain.delete(account: Self.profileAccount)
        profile = nil
        state = .signedOut
    }

    private func markSignedOut() {
        try? keychain.delete(account: Self.profileAccount)
        profile = nil
        state = .signedOut
    }

    private static func map(_ error: Error) -> TransferError {
        if let transfer = error as? TransferError { return transfer }
        if let auth = error as? ASWebAuthenticationSessionError, auth.code == .canceledLogin { return .authorizationCancelled }
        if error is CancellationError { return .authorizationCancelled }
        if let urlError = error as? URLError, urlError.code == .cancelled { return .authorizationCancelled }
        return .providerUnavailable(provider: .spotify, reason: "Spotify sign-in couldn't start. Please try again.")
    }

    // MARK: Web authentication

    private func authenticate(url: URL) async throws -> URL {
        defer { webSession = nil }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let completion: @Sendable (URL?, (any Error)?) -> Void = { callback, error in
                    if let callback {
                        continuation.resume(returning: callback)
                    } else {
                        continuation.resume(throwing: error ?? TransferError.authorizationCancelled)
                    }
                }
                let authSession: ASWebAuthenticationSession
                switch configuration.redirectKind {
                case let .customScheme(scheme):
                    authSession = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: completion)
                case let .https(host, path):
                    if #available(iOS 17.4, *) {
                        authSession = ASWebAuthenticationSession(url: url, callback: .https(host: host, path: path), completionHandler: completion)
                    } else {
                        continuation.resume(throwing: TransferError.providerUnavailable(
                            provider: .spotify, reason: "Signing in to Spotify in this build needs iOS 17.4 or later. You can import a Spotify data export instead."))
                        return
                    }
                case .loopback, .invalid:
                    continuation.resume(throwing: TransferError.providerUnavailable(provider: .spotify, reason: SpotifyConfiguration.unavailableMessage))
                    return
                }
                authSession.presentationContextProvider = self
                authSession.prefersEphemeralWebBrowserSession = false
                webSession = authSession
                if !authSession.start() {
                    webSession = nil
                    continuation.resume(throwing: TransferError.providerUnavailable(provider: .spotify, reason: "Spotify sign-in couldn't start. Please try again."))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.webSession?.cancel() }
        }
    }
}

extension SpotifyAuthService: ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        if let key = windows.first(where: \.isKeyWindow) ?? windows.first { return key }
        if let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first {
            return UIWindow(windowScene: scene)
        }
        return ASPresentationAnchor()
    }
}
