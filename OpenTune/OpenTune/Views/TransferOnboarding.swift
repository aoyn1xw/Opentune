import OpenTuneCore
import SwiftUI

/** The one-time first-launch offer to bring music from another service. */
struct TransferOnboardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let startOpenShare: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: AppSpacing.lg) {
                    Image(systemName: "arrow.left.arrow.right.circle.fill")
                        .font(.system(size: 64))
                        .foregroundStyle(AppTheme.accent)
                        .accessibilityHidden(true)
                    Text("Bring Your Music")
                        .font(.largeTitle.bold())
                        .multilineTextAlignment(.center)
                    Text("Move playlists from Spotify or Apple Music into OpenTune. Open Share reads the playlist from its link or a file, finds each song in OpenTune's catalog, and creates the playlist for you.")
                        .font(.body)
                        .foregroundStyle(AppTheme.subtle)
                        .multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        Label("Public playlist links", systemImage: "link")
                        Label("Playlist files: CSV, M3U, XSPF, JSON and text", systemImage: "doc.text")
                        Label("Open Share playlist files", systemImage: "square.and.arrow.down")
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(AppSpacing.lg)
            }
            .safeAreaInset(edge: .bottom) {
                LiquidGlassContainer {
                    VStack(spacing: AppSpacing.sm) {
                        Button {
                            startOpenShare()
                        } label: {
                            Label(OpenShareEntry.title, systemImage: OpenShareEntry.symbol).frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        Button {
                            dismiss()
                        } label: {
                            Text("Not Now").frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton()
                        .keyboardShortcut(.cancelAction)
                    }
                }
                .padding(AppSpacing.md)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

/** Empty-library transfer entry point: opens Open Share transfer. Shown from Library's creation menu, not on Home. */
struct TransferOnboardingCard: View {
    @EnvironmentObject private var openShare: OpenShareCenter

    var body: some View {
        Button {
            Haptics.selection()
            openShare.present()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "arrow.left.arrow.right.circle.fill")
                    .font(.title)
                    .foregroundStyle(AppTheme.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Bring your playlists to OpenTune")
                        .font(.headline)
                        .foregroundStyle(AppTheme.primaryText)
                    Text("Import from Apple Music, Spotify, a link or a file.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .accessibilityHidden(true)
            }
            .padding(AppSpacing.md)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous), interactive: true)
        .accessibilityHint("Opens Open Share transfer")
    }
}
