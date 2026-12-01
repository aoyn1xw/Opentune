import OpenShare
import OpenTuneCore
import SwiftUI
import UIKit

enum SettingsDestination: Hashable {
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
    case cacheStorage
    case privacy
    case about
    case diagnostics
    case openShareHistory
    case licenses
    case providerPrivacy
    case musicMemory
    case transitionStudio
    case audioEffects
    case intelligentDownloads
    case openShareExport
    case openShareSync
    case openShareMerge
}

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
                NavigationLink(value: SettingsDestination.musicMemory) {
                    Label("Music Memory", systemImage: "brain")
                }
            }

            Section("Sharing") {
                NavigationLink(value: SettingsDestination.openShare) {
                    Label("Open Share", systemImage: "arrow.left.arrow.right")
                }
            }

            Section("Data") {
                NavigationLink(value: SettingsDestination.cacheStorage) {
                    Label("Cache & Storage", systemImage: "internaldrive")
                }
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
        case .cacheStorage: SettingsCacheStorageView()
        case .privacy: PrivacySettingsView()
        case .about: AboutSettingsView()
        case .diagnostics: DiagnosticsSettingsView()
        case .openShareHistory: OpenShareHistoryView(configuration: openShare.configuration)
        case .licenses: OpenSourceLicensesView()
        case .providerPrivacy: ProviderPrivacyView()
        case .musicMemory: MusicMemorySettingsView()
        case .transitionStudio: TransitionStudioView()
        case .audioEffects: AudioEffectsView()
        case .intelligentDownloads: IntelligentDownloadsSettingsView()
        case .openShareExport: OpenShareExportView(configuration: openShare.configuration)
        case .openShareSync: OpenShareSyncView(configuration: openShare.configuration)
        case .openShareMerge: OpenShareMergeView(configuration: openShare.configuration)
        }
    }
}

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

struct AppAccentTint: ViewModifier {
    func body(content: Content) -> some View {
        content.tint(AppTheme.accent)
    }
}

struct AppReadability: ViewModifier {
    @AppStorage("appearance.font") private var font = "system"
    @AppStorage("appearance.weight") private var weight = "regular"

    func body(content: Content) -> some View {
        content.fontDesign(appFontDesign(font)).fontWeight(textWeight(weight))
    }
}
