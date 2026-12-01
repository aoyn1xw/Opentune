import OpenTuneCore
import SwiftUI

struct PlaybackSettingsView: View {
    @EnvironmentObject private var player: Player

    @AppStorage("player.background") private var playerBackground = "artwork"
    @AppStorage("player.defaultSleepMinutes") private var defaultSleepMinutes = 0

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
                NavigationLink(value: SettingsDestination.transitionStudio) {
                    LabeledContent {
                        Text(transitionSummary)
                    } label: {
                        Label("Transition Studio", systemImage: "arrow.triangle.merge")
                    }
                }
            } header: {
                Text("Transitions")
            } footer: {
                Text("Crossfade, overlap, fade curves, gapless playback and per-song transitions.")
            }

            IntelligentVolumeSection()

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
                NavigationLink(value: SettingsDestination.audioEffects) {
                    Label("Equalizer & Audio Effects", systemImage: "slider.vertical.3")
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
                        .accessibilityLabel("Playback speed")
                        .accessibilityValue(Text(String(format: "%.2gx", player.speed)))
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
            if playerBackground == "amoled" {
                playerBackground = "artwork"
            }
        }
    }

    private var transitionSummary: String {
        let profile = player.transitionProfile
        if profile.crossfades { return String(format: String(localized: "%.1f s crossfade"), profile.crossfadeDuration) }
        return profile.gapless ? String(localized: "Gapless") : String(localized: "Off")
    }
}
