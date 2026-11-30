import OpenShare
import OpenTuneCore
import SwiftUI
import UIKit

/** Every destination inside Settings. One enum so each category screen is a plain view. */
enum SettingsDestination: Hashable {
    /** The Settings screen itself, so it is pushed by value like its sections. */
    case hub
    case general
    case appearance
    case playback
    case downloads
    case library
    case lyrics
    case sing
    case haptics
    case openShare
    case privacy
    case about
    case diagnostics
    case openShareHistory
    case licenses
    case providerPrivacy
}

/**
 * Complete Settings screen for OpenTune. It is pushed by value
 * (`SettingsDestination.hub`, via `\.openSettings`) and its sections resolve
 * through the `navigationDestination` that `RoutedStack` registers at the
 * stack's root — never through one declared in here.
 *
 * The screen is a hub: each category is its own view under
 * `Views/Settings/`, and each category owns the `@AppStorage` keys it
 * edits (same keys as before — nothing was renamed or reset). Scroll
 * clearance comes from the tab-level `.bottomScrollClearance()` on the
 * `RoutedStack` (S1); `.contentMargins` propagate to pushed screens, so
 * the hub and every category list here deliberately carry no clearance
 * modifier of their own.
 */
struct AppearanceView: View {
    var body: some View {
        List {
            Section("General") {
                NavigationLink(value: SettingsDestination.general) {
                    Label("General", systemImage: "gearshape")
                }
                NavigationLink(value: SettingsDestination.appearance) {
                    Label("Appearance", systemImage: "paintpalette")
                }
            }

            Section("Music") {
                NavigationLink(value: SettingsDestination.playback) {
                    Label("Playback", systemImage: "play.fill")
                }
                NavigationLink(value: SettingsDestination.downloads) {
                    Label("Downloads & Storage", systemImage: "arrow.down.circle")
                }
                NavigationLink(value: SettingsDestination.library) {
                    Label("Library", systemImage: "music.note.list")
                }
                NavigationLink(value: SettingsDestination.lyrics) {
                    Label("Lyrics", systemImage: "text.quote")
                }
                NavigationLink(value: SettingsDestination.sing) {
                    Label("Sing", systemImage: "mic.fill")
                }
                NavigationLink(value: SettingsDestination.haptics) {
                    Label("Haptics", systemImage: "waveform")
                }
            }

            Section("Sharing") {
                NavigationLink(value: SettingsDestination.openShare) {
                    Label("Open Share", systemImage: "arrow.left.arrow.right")
                }
            }

            Section("Data") {
                NavigationLink(value: SettingsDestination.privacy) {
                    Label("Privacy", systemImage: "hand.raised")
                }
            }

            Section("App") {
                NavigationLink(value: SettingsDestination.about) {
                    Label("About", systemImage: "info.circle")
                }
                NavigationLink(value: SettingsDestination.diagnostics) {
                    Label("Diagnostics", systemImage: "stethoscope")
                }
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.automatic)
    }
}

/** The screen for one Settings destination. Registered once, at the root of every `RoutedStack`. */
struct SettingsDestinationView: View {
    @EnvironmentObject private var openShare: OpenShareCenter
    let destination: SettingsDestination

    var body: some View {
        switch destination {
        case .hub: AppearanceView()
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .playback: PlaybackSettingsView()
        case .downloads: DownloadsSettingsView()
        case .library: LibrarySettingsView()
        case .lyrics: LyricsSettingsView()
        case .sing: SingContentView()
        case .haptics: HapticsSettingsView()
        case .openShare: OpenShareSettingsView()
        case .privacy: PrivacySettingsView()
        case .about: AboutSettingsView()
        case .diagnostics: DiagnosticsSettingsView()
        case .openShareHistory: OpenShareHistoryView(configuration: openShare.configuration)
        case .licenses: OpenSourceLicensesView()
        case .providerPrivacy: ProviderPrivacyView()
        }
    }
}

// MARK: - Shared Readability Helpers

func appFontDesign(_ name: String) -> Font.Design {
    switch name {
    case "rounded": return .rounded
    case "serif": return .serif
    case "monospaced": return .monospaced
    default: return .default
    }
}

func textWeight(_ name: String) -> Font.Weight {
    switch name {
    case "bold": return .bold
    case "regular": return .regular
    default: return .medium
    }
}

struct AppReadability: ViewModifier {
    @AppStorage("appearance.font") private var font = "system"
    // Matches the registered default (S1): regular weight, not medium.
    @AppStorage("appearance.weight") private var weight = "regular"

    func body(content: Content) -> some View {
        content.fontDesign(appFontDesign(font)).fontWeight(textWeight(weight))
    }
}
