import OpenTuneCore
import SwiftUI

/** The one-time first-launch offer to bring music from another service. */
struct TransferOnboardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    let start: () -> Void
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
                    Text("Move playlists and liked songs from Apple Music, Spotify, a playlist link, a file or a pasted list into OpenTune. You review anything OpenTune isn't sure about before it's added.")
                        .font(.body)
                        .foregroundStyle(AppTheme.subtle)
                        .multilineTextAlignment(.center)
                    VStack(alignment: .leading, spacing: AppSpacing.sm) {
                        Label("Apple Music library playlists", systemImage: "music.note")
                        Label("Spotify sign-in or Spotify data export", systemImage: "archivebox")
                        Label("CSV, M3U, XSPF, JSON and text files", systemImage: "doc.text")
                        Label("Public playlist links", systemImage: "link")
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
                            start()
                        } label: {
                            Text("Transfer Music").frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton(prominent: true)
                        .keyboardShortcut(.defaultAction)
                        Button {
                            startOpenShare()
                        } label: {
                            Label(OpenShareEntry.title, systemImage: OpenShareEntry.symbol).frame(maxWidth: .infinity)
                        }
                        .liquidGlassButton()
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

/** Home's card while the library has no playlists: opens Transfer. */
struct TransferOnboardingCard: View {
    @EnvironmentObject private var transfer: MusicTransferService

    var body: some View {
        Button {
            Haptics.selection()
            transfer.presentation = .hub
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
        .accessibilityHint("Opens Transfer Music")
    }
}
