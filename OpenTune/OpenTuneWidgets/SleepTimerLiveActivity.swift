import ActivityKit
import SwiftUI
import WidgetKit

/// Lock Screen + Dynamic Island presentation of the sleep-timer Live Activity started by the app's
/// `LiveActivityController`. The countdown is drawn by the system (`Text(timerInterval:)`).
@available(iOS 16.2, *)
struct SleepTimerLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PlaybackActivityAttributes.self) { context in
            SleepTimerLockScreenView(state: context.state)
                .padding(16)
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(context.state.accent)
                .widgetURL(OpenTuneDeepLink.nowPlaying.url)
        } dynamicIsland: { context in
            let state = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    WidgetArtwork(fileName: state.artworkFile, size: 44, cornerRadius: 10, accent: state.accent)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SleepCountdownLabel(state: state)
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: 80, alignment: .trailing)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 1) {
                        Text(state.title ?? "OpenTune")
                            .font(.headline)
                            .lineLimit(1)
                        Text(state.artist ?? "Sleep timer")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Label(state.sleepAtSongEnd ? "Stops after this song" : "Sleep timer", systemImage: "moon.zzz.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if #available(iOS 17.0, *) {
                            WidgetTransportControls(isPlaying: state.isPlaying, spacing: 22, font: .title3)
                        }
                    }
                }
            } compactLeading: {
                Image(systemName: "moon.zzz.fill")
                    .foregroundStyle(state.accent)
            } compactTrailing: {
                SleepCountdownLabel(state: state)
                    .font(.caption.monospacedDigit())
                    .frame(maxWidth: 48)
            } minimal: {
                Image(systemName: "moon.zzz.fill")
                    .foregroundStyle(state.accent)
            }
            .widgetURL(OpenTuneDeepLink.nowPlaying.url)
            .keylineTint(state.accent)
        }
    }
}

@available(iOS 16.1, *)
extension PlaybackActivityAttributes.ContentState {
    /// The user's accent preset for this activity, falling back to crimson
    /// when the activity predates the accent field or the preset couldn't be
    /// resolved — mirrors `WidgetStyle.accent(for:)` for widgets.
    var accent: Color {
        guard let rgb = accentRGB else { return WidgetStyle.accent }
        return Color(red: rgb.red, green: rgb.green, blue: rgb.blue)
    }
}

/// System-rendered countdown to the sleep time, or a static label for end-of-song timers.
@available(iOS 16.2, *)
struct SleepCountdownLabel: View {
    let state: PlaybackActivityAttributes.ContentState

    var body: some View {
        if let end = state.sleepEndsAt {
            let start = min(state.sleepStartedAt ?? Date(), end)
            Text(timerInterval: start...end, countsDown: true)
                .multilineTextAlignment(.trailing)
        } else {
            Image(systemName: "music.note")
        }
    }
}

@available(iOS 16.2, *)
struct SleepTimerLockScreenView: View {
    let state: PlaybackActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            WidgetArtwork(fileName: state.artworkFile, size: 56, cornerRadius: 12, accent: state.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.title ?? "OpenTune")
                    .font(.headline)
                    .lineLimit(1)
                Text(state.artist ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // The text reads in the primary color on the dark translucent
                // canvas; only the moon glyph keeps the accent.
                Label {
                    Text(state.sleepAtSongEnd ? "Stops after this song" : "Music stops in")
                        .foregroundStyle(.primary)
                } icon: {
                    Image(systemName: "moon.zzz.fill")
                        .foregroundStyle(state.accent)
                }
                .font(.caption)
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 8) {
                SleepCountdownLabel(state: state)
                    .font(.title2.monospacedDigit().weight(.semibold))
                    .frame(maxWidth: 96, alignment: .trailing)
                if #available(iOS 17.0, *) {
                    WidgetTransportControls(isPlaying: state.isPlaying, spacing: 16, font: .body)
                }
            }
        }
    }
}
