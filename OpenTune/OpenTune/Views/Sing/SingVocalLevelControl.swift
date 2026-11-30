import OpenTuneCore
import SwiftUI

/**
 * The vocal-level control: a slider that mixes the separated vocals stem
 * against the instrumental stem while a song plays, plus the state around
 * it (separate / separating / ineligible). Used in the lyrics pane and on
 * the Sing screen — one control, one behaviour, two places.
 *
 * The slider is 0...1: 0 is instrumental only, 1 is the full mix (vocals
 * at full level). It is live: moving it changes `vocalsNode.volume` in the
 * audio engine with no restart. It only appears when stems are active;
 * every other state shows an action or a reason instead — never a dead
 * slider.
 *
 * [onOpenSingSettings] opens the Sing screen (model download/management).
 * The lyrics pane passes it; the Sing screen itself passes nil, since it
 * already shows model management.
 */
struct SingVocalLevelControl: View {
    @EnvironmentObject private var player: Player

    var onOpenSingSettings: (() -> Void)? = nil

    var body: some View {
        switch player.singState {
        case .ready where player.singStemsActive:
            sliderRow
        case .separating(let progress):
            separatingRow(progress: progress)
        case .failed(let error):
            failedRow(error: error)
        case .ready:
            // Stems exist but are not active for this playback (e.g. the
            // user chose the original mix). Offer to turn them back on.
            Button {
                player.activateSingStemsForCurrentSong()
            } label: {
                Label("Use Separated Vocals", systemImage: "music.mic")
            }
            .buttonStyle(.bordered)
        case .notSeparated:
            switch player.singEligibility {
            case .eligible:
                Button {
                    player.separateVocalsForCurrentSong()
                } label: {
                    Label("Separate Vocals", systemImage: "music.mic")
                }
                .buttonStyle(.bordered)
            case .noSong:
                Text("Play a song to separate its vocals.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            case .streamOnly:
                Label("Download this song to separate its vocals.", systemImage: "arrow.down.circle")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            case .localFileUnavailable:
                Label("This song's file couldn't be read for separation.", systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
    }

    private var sliderRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: "music.mic")
                    .foregroundStyle(AppTheme.accent)
                Text("Vocals")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(vocalLevelText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(AppTheme.subtle)
                    .accessibilityLabel("Vocals level \(vocalLevelText)")
            }
            Slider(
                value: Binding(
                    get: { player.singVocalLevel },
                    set: { player.setSingVocalLevel($0) }
                ),
                in: 0...1
            )
            .accessibilityLabel("Vocals level")
            .accessibilityValue(vocalLevelText)
            HStack {
                Text("Instrumental only")
                Spacer()
                Text("Full mix")
            }
            .font(.caption2)
            .foregroundStyle(AppTheme.subtle)
            Button("Play Original Mix") {
                player.disableSingForCurrentSong()
            }
            .font(.caption)
        }
    }

    private var vocalLevelText: String {
        if player.singVocalLevel <= 0 { return "Off" }
        if player.singVocalLevel >= 1 { return "Full" }
        return "\(Int((player.singVocalLevel * 100).rounded()))%"
    }

    private func separatingRow(progress: Double) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                ProgressView()
                Text("Separating vocals… \(Int((progress * 100).rounded()))%")
                    .font(.subheadline)
            }
            ProgressView(value: progress)
                .accessibilityLabel("Separating vocals")
                .accessibilityValue("\(Int((progress * 100).rounded())) percent")
        }
    }

    private func failedRow(error: SingError) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(error.localizedDescription, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .foregroundStyle(.red)
            if case .modelNotReady = error, let onOpenSingSettings {
                Button("Open Sing Settings") {
                    onOpenSingSettings()
                }
                .buttonStyle(.bordered)
            } else {
                Button("Try Again") {
                    player.separateVocalsForCurrentSong()
                }
                .buttonStyle(.bordered)
            }
        }
    }
}
