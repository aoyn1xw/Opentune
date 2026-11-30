import OpenTuneCore
import SwiftUI
import UIKit

/** Every transfer grouped by state, with the actions each state allows, and the connected services. */
struct TransferCenterView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @EnvironmentObject private var spotifyAuth: SpotifyAuthService
    @Environment(\.openURL) private var openURL

    @State private var confirmRemove: TransferSession?
    @State private var confirmSpotifySignOut = false
    @State private var errorMessage: String?

    private static let groups: [(TransferStatus, String)] = [
        (.running, String(localized: "Active")),
        (.pending, String(localized: "Pending")),
        (.paused, String(localized: "Paused")),
        (.interrupted, String(localized: "Interrupted")),
        (.awaitingReview, String(localized: "Awaiting Review")),
        (.failed, String(localized: "Failed")),
        (.completed, String(localized: "Completed")),
        (.cancelled, String(localized: "Cancelled")),
    ]

    var body: some View {
        List {
            if transfer.sessions.isEmpty {
                EmptyState(
                    systemImage: "arrow.left.arrow.right",
                    title: String(localized: "No transfers yet"),
                    message: String(localized: "Transfers you start appear here, so you can pause, resume and review them.")
                )
                .listRowBackground(Color.clear)
            }
            ForEach(Self.groups, id: \.0) { status, title in
                let sessions = transfer.sessions.filter { $0.status == status }
                if !sessions.isEmpty {
                    Section(title) {
                        ForEach(sessions) { session in
                            sessionRow(session)
                        }
                    }
                }
            }

            Section {
                Text(MusicTransferService.backgroundNotice)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }

            connectedProviders
        }
        .navigationTitle("Transfer Center")
        .refreshable {
            await transfer.reload()
            await transfer.refreshProviders()
        }
        .confirmationDialog(
            "Remove this transfer?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
            titleVisibility: .visible, presenting: confirmRemove
        ) { session in
            Button("Remove", role: .destructive) {
                Task {
                    do { try await transfer.remove(session.id) } catch { errorMessage = error.transferMessage }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("The record is deleted. Playlists it imported and its Unmatched Music stay in your library.")
        }
        .confirmationDialog("Disconnect Spotify?", isPresented: $confirmSpotifySignOut, titleVisibility: .visible) {
            Button("Disconnect", role: .destructive) {
                Task { await transfer.signOutOfSpotify() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("OpenTune deletes its Spotify sign-in from this device. Imported playlists stay.")
        }
        .alert("Couldn't Update", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func sessionRow(_ session: TransferSession) -> some View {
        NavigationLink {
            TransferSessionDetailView(sessionID: session.id)
        } label: {
            TransferSessionRow(session: session, progress: transfer.liveProgress[session.id])
        }
        .contextMenu { actions(for: session) }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                confirmRemove = session
            } label: {
                Label("Remove", systemImage: "trash")
            }
            if session.status == .running {
                Button {
                    Task { await transfer.pause(session.id) }
                } label: { Label("Pause", systemImage: "pause.fill") }
                    .tint(.orange)
            } else if session.status.isResumable {
                Button {
                    Task { await transfer.resume(session.id) }
                } label: { Label("Resume", systemImage: "play.fill") }
                    .tint(.green)
            }
        }
    }

    @ViewBuilder
    private func actions(for session: TransferSession) -> some View {
        switch session.status {
        case .running:
            Button { Task { await transfer.pause(session.id) } } label: { Label("Pause", systemImage: "pause.fill") }
            Button(role: .destructive) { Task { await transfer.cancel(session.id) } } label: { Label("Cancel", systemImage: "xmark.circle") }
        case .pending, .paused, .interrupted:
            Button { Task { await transfer.resume(session.id) } } label: { Label("Resume", systemImage: "play.fill") }
            Button(role: .destructive) { Task { await transfer.cancel(session.id) } } label: { Label("Cancel", systemImage: "xmark.circle") }
        case .failed:
            Button { Task { await transfer.retryFailed(session.id) } } label: { Label("Retry Failed Songs", systemImage: "arrow.clockwise") }
            Button(role: .destructive) { Task { await transfer.cancel(session.id) } } label: { Label("Cancel", systemImage: "xmark.circle") }
        case .awaitingReview:
            Button(role: .destructive) { Task { await transfer.cancel(session.id) } } label: { Label("Cancel", systemImage: "xmark.circle") }
        case .completed, .cancelled:
            EmptyView()
        }
        Button(role: .destructive) {
            confirmRemove = session
        } label: {
            Label("Remove", systemImage: "trash")
        }
    }

    @ViewBuilder
    private var connectedProviders: some View {
        Section {
            if let spotify = transfer.descriptor(for: .spotify) {
                HStack {
                    TransferProviderRow(descriptor: spotify)
                    Spacer(minLength: 0)
                }
                if spotifyAuth.isSignedIn {
                    Button(role: .destructive) {
                        confirmSpotifySignOut = true
                    } label: {
                        Label("Disconnect Spotify", systemImage: "person.crop.circle.badge.xmark")
                    }
                }
            }
            if let apple = transfer.descriptor(for: .appleMusic) {
                HStack {
                    TransferProviderRow(descriptor: apple)
                    Spacer(minLength: 0)
                }
                Text("Apple Music access is managed by iOS. To turn it off, open Settings › OpenTune and switch off Media & Apple Music.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Label("Open Settings", systemImage: "gear")
                }
            }
        } header: {
            Text("Connected Services")
        }
    }
}
