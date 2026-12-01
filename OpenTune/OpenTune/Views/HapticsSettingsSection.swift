import SwiftUI

struct HapticsSettingsSection: View {

    @ObservedObject var haptics: MusicHapticsManager

    var body: some View {
        Section {
            Toggle("Music Haptics", isOn: $haptics.isEnabled)
                .disabled(!haptics.isSupported)
            statusRow
        } footer: {
            Text("Feel the beat of the song through your iPhone while it plays.")
        }

        if haptics.isSupported, haptics.isEnabled {
            Section {
                Toggle("On-device haptics", isOn: $haptics.isAudioReactiveEnabled)
                if haptics.isAudioReactiveEnabled {
                    Toggle("Include streamed songs", isOn: $haptics.analyzesStreamedSongs)
                    Picker("Strength", selection: $haptics.strength) {
                        Text("Light").tag(MusicHapticsStrength.light)
                        Text("Medium").tag(MusicHapticsStrength.medium)
                        Text("Strong").tag(MusicHapticsStrength.strong)
                    }
                }
            } header: {
                Text("On-Device Haptics")
            } footer: {
                Text("OpenTune finds the beats in the song's audio on this device and taps along. Downloaded songs always work. Streamed songs are analyzed once on Wi-Fi, which uses about as much data as playing the song.")
            }

            Section {
                LabeledContent("Apple Music Haptics") {
                    Text(systemText)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            } header: {
                Text("Apple Music Haptics")
            } footer: {
                Text("When Music Haptics is on in Settings → Accessibility and Apple has a haptic track for the recording, it is used instead. To find it, OpenTune looks up the song's ISRC code in Deezer's public catalog using only the title and artist.")
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        if !haptics.isSupported {
            Label("This device doesn't support haptics.", systemImage: "apple.haptics.and.exclamationmark.triangle")
                .foregroundStyle(.secondary)
        } else if haptics.isEnabled {
            switch haptics.activeMode {
            case .system:
                Label("Playing Apple's haptic track for this song.", systemImage: "apple.haptics.and.music.note")
            case .audioReactive:
                Label("Tapping along with this song.", systemImage: "apple.haptics.and.music.note")
            case .none:
                Label(idleText, systemImage: idleSymbol)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var idleSymbol: String {
        switch haptics.unavailableReason {
        case .preparing, .nothingPlaying, .backgrounded, nil: return "apple.haptics.and.music.note"
        default: return "apple.haptics.and.music.note.slash"
        }
    }

    private var idleText: String {
        switch haptics.unavailableReason {
        case .deviceUnsupported: return String(localized: "This device doesn't support haptics.")
        case .appDisabled: return String(localized: "Music Haptics is off.")
        case .nothingPlaying: return String(localized: "Play a song to feel it.")
        case .preparing: return String(localized: "Getting haptics ready for this song…")
        case .backgrounded: return String(localized: "Paused while OpenTune is in the background.")
        case .streamingOnCellular: return String(localized: "Streamed songs are analyzed on Wi-Fi. Download this song to feel it now.")
        case .noLocalAudio: return String(localized: "Download this song, or include streamed songs below.")
        case .analysisFailed: return String(localized: "This song's audio couldn't be analyzed.")
        case .systemSettingOff, .noISRCOnTrack, .noHapticTrackForRecording:
            return String(localized: "Turn on On-device haptics below to feel this song.")
        case nil: return String(localized: "Ready — starts when the song plays.")
        }
    }

    private var systemText: String {
        if !haptics.systemSettingOn { return String(localized: "Off in Accessibility settings") }
        if haptics.activeMode == .system { return String(localized: "Playing") }
        if haptics.unavailableReason == .preparing, haptics.systemHapticTrackAvailable == nil { return String(localized: "Checking…") }
        if !haptics.currentTrackHasISRC { return String(localized: "Recording not identified") }
        switch haptics.systemHapticTrackAvailable {
        case true?: return String(localized: "Available for this song")
        case false?: return String(localized: "No haptic track for this song")
        case nil: return String(localized: "Checking…")
        }
    }
}
