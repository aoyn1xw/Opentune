import OpenTuneCore
import SwiftUI

/** Settings › Playback + Audio. Keys unchanged from the old single-page Settings. */
struct PlaybackSettingsView: View {
    @EnvironmentObject private var player: Player

    @AppStorage("player.background") private var playerBackground = "artwork"
    @AppStorage("player.defaultSleepMinutes") private var defaultSleepMinutes = 0

    @State private var showAudioSettings = false

    var body: some View {
        Form {
            Section("Player") {
                Picker("Player background", selection: $playerBackground) {
                    Text("Artwork blur").tag("artwork")
                    Text("Gradient").tag("gradient")
                }

                Toggle("Autoplay similar songs", isOn: $player.autoplay)
            }

            Section {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Crossfade")
                        Spacer()
                        Text(player.crossfadeDuration == 0 ? "Off" : "\(Int(player.crossfadeDuration))s")
                            .foregroundStyle(AppTheme.subtle)
                            .monospacedDigit()
                    }
                    Slider(value: $player.crossfadeDuration, in: 0...12, step: 1)
                        .accessibilityLabel("Crossfade duration")
                        .accessibilityValue(player.crossfadeDuration == 0 ? "Off" : "\(Int(player.crossfadeDuration)) seconds")
                }
                // Crossfade is a two-player stream hand-over; a local track plays
                // gaplessly on the engine instead.
                .disabled(player.diagnostics.isOffline)

                if player.crossfadeDuration > 0 {
                    Picker("Crossfade curve", selection: $player.crossfadeCurve) {
                        ForEach(CrossfadeCurve.allCases, id: \.self) { curve in
                            Text(curve.title).tag(curve)
                        }
                    }
                }

                Toggle(isOn: $player.gaplessEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Gapless playback")
                        Text("For downloaded and imported songs when crossfade is off.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }

                Toggle(isOn: $player.loudnessNormalization) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Loudness normalization")
                        Text("Uses ReplayGain tags in your files, or the loudness YouTube Music reports.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            } header: {
                Text("Transitions")
            } footer: {
                Text("Crossfade applies to streamed tracks. Gapless playback applies to downloaded and local tracks.")
            }

            Section {
                Picker("Default sleep timer", selection: $defaultSleepMinutes) {
                    Text("Off").tag(0)
                    Text("15 minutes").tag(15)
                    Text("30 minutes").tag(30)
                    Text("45 minutes").tag(45)
                    Text("60 minutes").tag(60)
                }

                Picker("Sleep timer fade-out", selection: $player.sleepFadeSeconds) {
                    ForEach(SleepFade.choices, id: \.self) { seconds in
                        Text(seconds == 0 ? String(localized: "None") : String(localized: "\(seconds) seconds")).tag(seconds)
                    }
                }
            } header: {
                Text("Sleep Timer")
            } footer: {
                Text("The default timer starts with a new listening session; you can still set a one-off timer from Now Playing.")
            }

            Section("Audio") {
                Button {
                    showAudioSettings = true
                } label: {
                    HStack {
                        Label("Equalizer & Audio Effects", systemImage: "slider.vertical.3")
                            .foregroundStyle(AppTheme.primaryText)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.subtle)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Playback speed")
                        Spacer()
                        Text(String(format: "%.2gx", player.speed))
                            .foregroundStyle(AppTheme.subtle)
                            .monospacedDigit()
                    }
                    Slider(value: $player.speed, in: 0.5...2.0, step: 0.05)
                }

                Toggle("Keep pitch when changing speed", isOn: $player.keepPitch)

                Picker("Wi-Fi quality", selection: $player.wifiOnlyQuality) {
                    Text("Auto").tag("auto")
                    Text("High").tag("high")
                    Text("Medium").tag("medium")
                    Text("Low").tag("low")
                }

                Picker("Cellular quality", selection: $player.cellularQuality) {
                    Text("Auto").tag("auto")
                    Text("High").tag("high")
                    Text("Medium").tag("medium")
                    Text("Low").tag("low")
                }
            }
        }
        .navigationTitle("Playback")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // The "AMOLED black" option was removed: the player follows the
            // Theme now, so a stored black-player choice has no picker row
            // anymore. Fall back to the artwork background once.
            if playerBackground == "amoled" {
                playerBackground = "artwork"
            }
        }
        .sheet(isPresented: $showAudioSettings) {
            AudioSettingsSheet()
        }
    }
}
