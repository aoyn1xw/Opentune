#if canImport(SwiftUI) && canImport(AuthenticationServices)
import AuthenticationServices
import Foundation
import OpenShareCore

/** Presents provider sign-in pages with `ASWebAuthenticationSession`, the system's web authentication sheet. */
final class OSWebAuthorizationContext: NSObject, OpenShareAuthorizationContext, ASWebAuthenticationPresentationContextProviding, @unchecked Sendable {
    @MainActor private var activeSession: ASWebAuthenticationSession?

    func authenticate(at url: URL, callbackURL: URL) async throws -> URL {
        try await present(url: url, callbackURL: callbackURL)
    }

    @MainActor
    private func present(url: URL, callbackURL: URL) async throws -> URL {
        guard activeSession == nil else {
            throw OpenShareError.invalidState("A sign-in is already in progress.")
        }
        defer { activeSession = nil }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, any Error>) in
            let completion: @Sendable (URL?, (any Error)?) -> Void = { callback, error in
                if let callback {
                    continuation.resume(returning: callback)
                } else if let error = error as? ASWebAuthenticationSessionError, error.code == .canceledLogin {
                    continuation.resume(throwing: OpenShareError.authorizationCancelled)
                } else {
                    continuation.resume(throwing: OpenShareError.authorizationCancelled)
                }
            }
            let session: ASWebAuthenticationSession
            let scheme = callbackURL.scheme?.lowercased()
            if scheme == "https", let host = callbackURL.host {
                if #available(iOS 17.4, macOS 14.4, visionOS 1.1, *) {
                    session = ASWebAuthenticationSession(url: url, callback: .https(host: host, path: callbackURL.path), completionHandler: completion)
                } else {
                    continuation.resume(throwing: OpenShareError.invalidState("Signing in with this app's web redirect needs a newer system version."))
                    return
                }
            } else if let scheme {
                session = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: completion)
            } else {
                continuation.resume(throwing: OpenShareError.invalidState("The sign-in redirect isn't configured."))
                return
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            activeSession = session
            if !session.start() {
                activeSession = nil
                continuation.resume(throwing: OpenShareError.invalidState("Sign-in couldn't start. Please try again."))
            }
        }
    }

    @MainActor
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        #if os(iOS) || os(visionOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap(\.windows)
        if let window = windows.first(where: \.isKeyWindow) ?? windows.first { return window }
        if let scene = scenes.first { return UIWindow(windowScene: scene) }
        return ASPresentationAnchor()
        #elseif os(macOS)
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }
}
#elseif canImport(SwiftUI)
import Foundation
import OpenShareCore

/** Platforms without AuthenticationServices can't present web sign-in. */
final class OSWebAuthorizationContext: OpenShareAuthorizationContext, Sendable {
    func authenticate(at url: URL, callbackURL: URL) async throws -> URL {
        throw OpenShareError.invalidState("Web sign-in isn't available on this platform.")
    }
}
#endif
