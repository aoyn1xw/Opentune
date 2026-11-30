#if canImport(SwiftUI) && canImport(AuthenticationServices)
import AuthenticationServices
import Foundation
import OpenShareCore

final class OSWebAuthorizationContext: NSObject, OpenShareAuthorizationContext, ASWebAuthenticationPresentationContextProviding, @unchecked Sendable {
    @MainActor private var activeSession: ASWebAuthenticationSession?
    @MainActor private var activeAnchor: ASPresentationAnchor?

    func authenticate(at url: URL, callbackURL: URL) async throws -> URL {
        try await present(url: url, callbackURL: callbackURL)
    }

    @MainActor
    private func present(url: URL, callbackURL: URL) async throws -> URL {
        guard activeSession == nil else {
            throw OpenShareError.invalidState("A sign-in is already in progress.")
        }
        #if os(iOS) || os(visionOS)
        guard let anchor = Self.resolveAnchor() else {
            throw OpenShareError.invalidState("Sign-in couldn't start. Please try again.")
        }
        activeAnchor = anchor
        #endif
        defer {
            activeSession = nil
            activeAnchor = nil
        }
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
        if let activeAnchor { return activeAnchor }
        if let anchor = Self.resolveAnchor() { return anchor }
        preconditionFailure("Web sign-in requires a connected UIWindowScene.")
        #elseif os(macOS)
        return NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
        #else
        return ASPresentationAnchor()
        #endif
    }

    #if os(iOS) || os(visionOS)
    @MainActor
    private static func resolveAnchor() -> ASPresentationAnchor? {
        let connected = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let ordered = connected.sorted { lhs, rhs in
            scenePriority(lhs.activationState) < scenePriority(rhs.activationState)
        }
        let windows = ordered.flatMap(\.windows)
        if let window = windows.first(where: \.isKeyWindow) ?? windows.first { return window }
        if let scene = ordered.first { return UIWindow(windowScene: scene) }
        if let scene = UIApplication.shared.openSessions.compactMap({ $0.scene as? UIWindowScene }).first {
            return UIWindow(windowScene: scene)
        }
        return nil
    }

    @MainActor
    private static func scenePriority(_ state: UIScene.ActivationState) -> Int {
        switch state {
        case .foregroundActive: return 0
        case .foregroundInactive: return 1
        case .background: return 2
        case .unattached: return 3
        @unknown default: return 4
        }
    }
    #endif
}
#elseif canImport(SwiftUI)
import Foundation
import OpenShareCore

final class OSWebAuthorizationContext: OpenShareAuthorizationContext, Sendable {
    func authenticate(at url: URL, callbackURL: URL) async throws -> URL {
        throw OpenShareError.invalidState("Web sign-in isn't available on this platform.")
    }
}
#endif
