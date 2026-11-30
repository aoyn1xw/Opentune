import SwiftUI

/**
 * Settings › Haptics. Embeds the wave-3 Haptics slice's
 * `HapticsSettingsSection` (the two toggles and the live system status)
 * and adds the active-mode / coverage rows that read the same manager.
 * The manager itself is constructed in `OpenTuneApp` (as W3b's file
 * instructs) and injected as an environment object.
 *
 * The two features stay named differently on purpose: "Music Haptics" is
 * Apple's system feature (a haptic track Apple made for the recording);
 * "Audio-reactive haptics" is OpenTune's own fallback, generated
 * on-device from the audio of downloaded and imported tracks. The
 * fallback is never presented as Apple Music Haptics.
 */
struct HapticsSettingsView: View {
    @EnvironmentObject private var haptics: MusicHapticsManager
    @EnvironmentObject private var player: Player

    var body: some View {
        Form {
            HapticsSettingsSection(haptics: haptics)

            Section {
                LabeledContent("Active mode") {
                    Text(activeModeText)
                        .foregroundStyle(AppTheme.subtle)
                }

                if let reason = haptics.unavailableReason {
                    LabeledContent("Why no haptics") {
                        Text(reasonText(reason))
                            .foregroundStyle(AppTheme.subtle)
                    }
                }

                if player.current != nil {
                    LabeledContent("Current track ISRC") {
                        Text(haptics.currentTrackHasISRC ? "Has ISRC" : "No ISRC")
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            } header: {
                Text("Status")
            } footer: {
                Text("Apple matches haptic tracks by ISRC. Catalog tracks carry no ISRC today, so system haptics can't identify them — the section above says so rather than implying otherwise. The audio-reactive fallback covers downloaded tracks instead.")
            }
        }
        .navigationTitle("Haptics")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var activeModeText: String {
        switch haptics.activeMode {
        case .system: return String(localized: "System (Apple Music Haptics)")
        case .audioReactive: return String(localized: "On-device fallback")
        case .none: return String(localized: "None")
        }
    }

    private func reasonText(_ reason: MusicHapticsUnavailableReason) -> String {
        switch reason {
        case .deviceUnsupported: return String(localized: "This device doesn't support haptics.")
        case .appDisabled: return String(localized: "Music Haptics is off in OpenTune.")
        case .systemSettingOff: return String(localized: "Music Haptics is off in Settings → Accessibility.")
        case .noISRCOnTrack: return String(localized: "This recording has no ISRC.")
        case .noHapticTrackForRecording: return String(localized: "Apple has no haptic track for this recording.")
        case .noLocalAudio: return String(localized: "The fallback needs a downloaded track.")
        case .backgrounded: return String(localized: "Paused while the app is in the background.")
        }
    }
}
