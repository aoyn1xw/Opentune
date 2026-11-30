import SwiftUI

/**
 * The Haptics section for Settings (owned by the Settings slice — embed
 * this in `AppearanceView` where the other playback sections live).
 *
 * The two rows are deliberately different features with different names:
 * "Music Haptics" is Apple's system feature (a haptic track Apple made
 * for the recording); "Audio-reactive haptics" is OpenTune's own fallback,
 * generated on-device from the audio of downloaded and imported tracks.
 * The status lines say honestly which one, if any, can run for the
 * current song — a recording with no ISRC or no Apple haptic track gets
 * no system haptics, and the UI says so instead of implying otherwise.
 */
struct HapticsSettingsSection: View {

    @ObservedObject var haptics: MusicHapticsManager

    var body: some View {
        Section {
            Toggle("Music Haptics", isOn: $haptics.isEnabled)
            systemStatusRow
            Toggle("Audio-reactive haptics", isOn: $haptics.isAudioReactiveEnabled)
            Text("Generated on-device from the audio of downloaded and imported tracks. This is not Apple Music Haptics, and it doesn't run for streamed songs.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("Haptics")
        } footer: {
            Text("Music Haptics is Apple's accessibility feature: iPhone taps along with the song using a haptic track made for that recording. It needs an iPhone 12 or later, and you turn it on in Settings → Accessibility → Music Haptics.")
        }
    }

    @ViewBuilder
    private var systemStatusRow: some View {
        if !haptics.isSupported {
            Label("This device doesn't support haptics.", systemImage: "waveform")
                .foregroundStyle(.secondary)
        } else if !haptics.systemSettingOn {
            Label("Turn on Music Haptics in Settings → Accessibility → Music Haptics.", systemImage: "waveform")
                .foregroundStyle(.secondary)
        } else if haptics.activeMode == .system {
            Label("Playing Apple's haptic track for this song.", systemImage: "waveform")
        } else if !haptics.currentTrackHasISRC {
            Label("This recording has no ISRC, so Apple can't match a haptic track to it.", systemImage: "waveform")
                .foregroundStyle(.secondary)
        } else if haptics.systemHapticTrackAvailable == false {
            Label("Apple has no haptic track for this recording.", systemImage: "waveform")
                .foregroundStyle(.secondary)
        } else if haptics.systemHapticTrackAvailable == true {
            Label("Apple has a haptic track for this song.", systemImage: "waveform")
        } else {
            Label("Checking for a haptic track…", systemImage: "waveform")
                .foregroundStyle(.secondary)
        }
    }
}
