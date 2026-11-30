import OpenTuneCore
import SwiftUI

/** Settings › About. */
struct AboutSettingsView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("Version") {
                    Text(appVersionString)
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }

                NavigationLink("Open-source licenses & acknowledgments", value: SettingsDestination.licenses)

                NavigationLink("Provider privacy", value: SettingsDestination.providerPrivacy)

                if let feedback = URL(string: "https://github.com/dylans2010/Opentune/issues") {
                    Link(destination: feedback) {
                        Label("Send feedback", systemImage: "envelope")
                    }
                }

                if let releases = URL(string: "https://github.com/dylans2010/Opentune/commits/main") {
                    Link(destination: releases) {
                        Label("Release notes", systemImage: "doc.text")
                    }
                }
            } footer: {
                Text("Powered by YouTube Music InnerTube & LRCLIB synced lyrics.")
            }
        }
        .navigationTitle("About")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private var appVersionString: String {
    let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    return "\(version) (\(build))"
}

struct OpenSourceLicensesView: View {
    var body: some View {
        List {
            Section("OpenTune") {
                Text("OpenTune for iOS — built with Swift, SwiftUI, AVFoundation, and OpenTuneCore.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
            Section("LRCLIB") {
                Text("Synchronized and plain lyrics provided by LRCLIB (lrclib.net), a community lyrics database. Lyrics remain the property of their respective rights holders and are shown for personal use only.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
            Section("Apple frameworks") {
                Text("SwiftUI, AVFoundation, MediaPlayer, WidgetKit, ActivityKit, App Intents, Core Spotlight, Swift Charts and the Translation framework.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
            Section("Third-party code") {
                Text("OpenTune ships no third-party Swift packages. OpenTuneCore is written from scratch for this project. Vocal-separation models are downloaded separately and listed below.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
            Section("Vocal separation models") {
                Text(SingModelCatalog.attributionText)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct ProviderPrivacyView: View {
    var body: some View {
        List {
            Section("YouTube Music") {
                Text("Search, browsing, radio and streaming requests go directly from this device to YouTube Music's servers through unofficial web endpoints. They include your search terms, the tracks you open, your language and region, and a visitor identifier YouTube issues. OpenTune does not sign you in and sends no account data. These endpoints can change or stop working without notice; YouTube's own terms and privacy policy apply to these requests.")
            }
            Section("LRCLIB") {
                Text("To find lyrics, the title, artist and duration of the playing track are sent to lrclib.net. Reporting incorrect lyrics lets you pick another LRCLIB version, fix the timing, or open lrclib.net to correct them there; OpenTune itself sends no report.")
            }
            Section("On this device") {
                Text("Your library, playlists, listening history, statistics, equalizer presets and settings are stored only in OpenTune's app container on this device. Recommendations, smart playlists and listening statistics are computed on-device. OpenTune has no analytics, tracking or advertising SDKs. Translation and on-device intelligence features use Apple frameworks that run locally where the system supports it.")
            }
        }
        .font(.footnote)
        .foregroundStyle(AppTheme.subtle)
        .navigationTitle("Provider privacy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
