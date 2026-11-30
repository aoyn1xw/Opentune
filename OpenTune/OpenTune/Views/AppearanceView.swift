import OpenShare
import OpenTuneCore
import SwiftUI
import UIKit

/** Complete Settings screen for OpenTune (keeps `AppearanceView` symbol for existing navigation links). */
struct AppearanceView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var transfer: MusicTransferService
    @EnvironmentObject private var openShare: OpenShareCenter

    // General
    @AppStorage("general.language") private var language = Locale.current.language.languageCode?.identifier ?? "en"
    @AppStorage("general.region") private var region = Locale.current.region?.identifier ?? "US"
    @AppStorage("general.startupTab") private var startupTab = AppTab.home.rawValue
    @AppStorage("general.restoreSession") private var restoreSession = true

    // Appearance
    @AppStorage("appearance.colorScheme") private var colorSchemeSetting = "dark"
    @AppStorage(AppTheme.accentStorageKey) private var accentPresetRaw = AppTheme.AccentPreset.crimson.rawValue
    @AppStorage("appearance.artworkColors") private var artworkColors = true
    @AppStorage("player.animatedBackground") private var animatedBackgrounds = true
    @AppStorage(Haptics.enabledKey) private var hapticsEnabled = true
    @AppStorage("library.layoutGrid") private var libraryGrid = false
    @AppStorage("lyrics.fontSize") private var lyricsSize = LyricsFontSize.medium.rawValue
    @AppStorage("appearance.font") private var font = "system"
    @AppStorage("appearance.weight") private var weight = "medium"
    @AppStorage("player.background") private var playerBackground = "artwork"
    @AppStorage("player.lyricsPreview") private var lyricsPreview = true

    // Playback & Audio
    @AppStorage("player.defaultSleepMinutes") private var defaultSleepMinutes = 0
    @AppStorage(Library.recordHistoryKey) private var recordHistory = true

    // Downloads & Discovery
    @AppStorage("downloads.wifiOnly") private var wifiOnlyDownloads = false
    @AppStorage("discovery.personalizationEnabled") private var personalizationEnabled = true

    // UI State
    @State private var showAudioSettings = false
    @State private var storageBytes: Int64 = 0
    @State private var cleanupMessage: String?
    @State private var exportURL: URL?
    @State private var confirmClearDownloads = false
    @State private var confirmResetProfile = false
    @State private var confirmClearHistory = false
    @State private var confirmClearSearches = false
    @State private var confirmResetAll = false

    private let languages: [(code: String, name: String)] = [
        ("en", "English"),
        ("es", "Español"),
        ("fr", "Français"),
        ("de", "Deutsch"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("pt", "Português")
    ]

    private let regions: [(code: String, name: String)] = [
        ("US", "United States"),
        ("GB", "United Kingdom"),
        ("CA", "Canada"),
        ("AU", "Australia"),
        ("DE", "Germany"),
        ("FR", "France"),
        ("JP", "Japan"),
        ("KR", "South Korea"),
        ("BR", "Brazil")
    ]

    var body: some View {
        Form {
            generalSection
            appearanceSection
            playbackSection
            audioSection
            downloadsSection
            transferSection
            openShareSection
            discoverySection
            privacySection
            aboutSection
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showAudioSettings) {
            AudioSettingsSheet()
        }
        .sheet(item: Binding(
            get: { exportURL.map { ExportFile(url: $0) } },
            set: { if $0 == nil { exportURL = nil } }
        )) { item in
            ShareSheet(items: [item.url])
        }
        .confirmationDialog("Clear all downloaded songs?", isPresented: $confirmClearDownloads, titleVisibility: .visible) {
            Button("Clear Downloads", role: .destructive) {
                for download in library.downloads {
                    library.removeDownload(download.song.videoId)
                }
                refreshStorage()
            }
        }
        .confirmationDialog("Reset recommendation & skip profile?", isPresented: $confirmResetProfile, titleVisibility: .visible) {
            Button("Reset Profile", role: .destructive) {
                library.clearHistory()
                refreshStorage()
            }
        } message: {
            Text("This clears listening signals used for personalized mixes and recommendations.")
        }
        .confirmationDialog("Clear listening history?", isPresented: $confirmClearHistory, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) {
                library.clearHistory()
            }
        }
        .confirmationDialog("Clear recent searches?", isPresented: $confirmClearSearches, titleVisibility: .visible) {
            Button("Clear Searches", role: .destructive) {
                library.clearSearches()
            }
        }
        .confirmationDialog("Reset all OpenTune data?", isPresented: $confirmResetAll, titleVisibility: .visible) {
            Button("Reset Everything", role: .destructive) {
                resetAllData()
            }
        } message: {
            Text("This deletes your listening history, recent searches, downloads, and resets preferences to defaults.")
        }
        .task {
            refreshStorage()
        }
    }

    // MARK: - Sections

    private var generalSection: some View {
        Section("General") {
            Picker("Language", selection: $language) {
                ForEach(languages, id: \.code) { item in
                    Text(item.name).tag(item.code)
                }
            }
            .onChange(of: language) { newLang in
                Task { await Innertube.shared.setLocale(language: newLang, region: region) }
            }

            Picker("Region", selection: $region) {
                ForEach(regions, id: \.code) { item in
                    Text(item.name).tag(item.code)
                }
            }
            .onChange(of: region) { newRegion in
                Task { await Innertube.shared.setLocale(language: language, region: newRegion) }
            }

            Picker("Startup tab", selection: $startupTab) {
                ForEach(AppTab.primary) { tab in
                    Text(tab.title).tag(tab.rawValue)
                }
            }

            Toggle("Restore playback session", isOn: $restoreSession)
        }
    }

    private var appearanceSection: some View {
        Section("Appearance") {
            Picker("Theme", selection: $colorSchemeSetting) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            }

            Picker("Accent color", selection: $accentPresetRaw) {
                ForEach(AppTheme.AccentPreset.allCases) { preset in
                    Label {
                        Text(preset.displayName)
                    } icon: {
                        Image(systemName: "circle.fill")
                            .foregroundStyle(preset.color)
                    }
                    .tag(preset.rawValue)
                }
            }

            Toggle("Artwork-based colors", isOn: $artworkColors)
            Toggle("Animated backgrounds", isOn: $animatedBackgrounds)
            Toggle("Haptic feedback", isOn: $hapticsEnabled)

            Picker("Library layout", selection: $libraryGrid) {
                Text("List").tag(false)
                Text("Grid").tag(true)
            }

            Picker("Player background", selection: $playerBackground) {
                Text("Artwork blur").tag("artwork")
                Text("Gradient").tag("gradient")
                Text("AMOLED black").tag("amoled")
            }

            Picker("Lyrics text size", selection: $lyricsSize) {
                ForEach(LyricsFontSize.allCases) { size in
                    Text(size.displayName).tag(size.rawValue)
                }
            }

            Toggle("Lyrics preview", isOn: $lyricsPreview)

            Picker("Font", selection: $font) {
                Text("System sans").tag("system")
                Text("Rounded").tag("rounded")
                Text("Serif").tag("serif")
                Text("Monospace").tag("monospaced")
            }

            Picker("Text weight", selection: $weight) {
                Text("Regular").tag("regular")
                Text("Medium").tag("medium")
                Text("Bold").tag("bold")
            }
        }
    }

    private var playbackSection: some View {
        Section("Playback") {
            Toggle("Autoplay similar songs", isOn: $player.autoplay)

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
        }
    }

    private var audioSection: some View {
        Section("Audio") {
            Button {
                showAudioSettings = true
            } label: {
                HStack {
                    Label("Equalizer & Audio Effects", systemImage: "slider.vertical.3")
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

    private var downloadsSection: some View {
        Section("Downloads & Storage") {
            Toggle("Download over Wi-Fi only", isOn: $wifiOnlyDownloads)

            HStack {
                Text("Storage used")
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
                    .foregroundStyle(AppTheme.subtle)
                    .monospacedDigit()
            }

            HStack {
                Text("Downloaded songs")
                Spacer()
                Text("\(library.downloads.count)")
                    .foregroundStyle(AppTheme.subtle)
                    .monospacedDigit()
            }

            Button {
                let before = library.storageUsageBytes
                library.cleanupStorage()
                refreshStorage()
                let freed = max(0, before - storageBytes)
                cleanupMessage = freed == 0
                    ? String(localized: "No orphaned files found.")
                    : String(localized: "Freed \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)).")
            } label: {
                Label("Clean up orphaned files", systemImage: "sparkles")
            }

            if let cleanupMessage {
                Text(cleanupMessage)
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }

            Button(role: .destructive) {
                confirmClearDownloads = true
            } label: {
                Label("Clear all downloads", systemImage: "trash")
            }
            .disabled(library.downloads.isEmpty)
        }
    }

    /** OpenTune Transfer: import from other services, the Transfer Center, Unmatched Music, export, connections. */
    private var transferSection: some View {
        Section {
            NavigationLink {
                TransferHubView()
            } label: {
                Label("Transfer Music", systemImage: "arrow.left.arrow.right.circle")
            }
            NavigationLink {
                TransferCenterView()
            } label: {
                Label("Transfer Center", systemImage: "list.bullet.rectangle")
                    .badge(transfer.sessions.filter { $0.status == .running || $0.status == .awaitingReview || $0.status == .interrupted }.count)
            }
            NavigationLink {
                UnmatchedMusicView()
            } label: {
                Label("Unmatched Music", systemImage: "questionmark.square.dashed")
                    .badge(transfer.unmatched.count)
            }
            NavigationLink {
                TransferExportView()
            } label: {
                Label("Export Playlists", systemImage: "square.and.arrow.up")
            }
            ForEach(transfer.providers.filter { $0.id == .appleMusic || $0.id == .spotify }) { descriptor in
                LabeledContent(descriptor.displayName) {
                    Text(descriptor.accountName ?? descriptor.availability.badgeTitle)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
        } header: {
            Text("Transfer Music")
        } footer: {
            Text("Connected services can be disconnected in the Transfer Center.")
        }
    }

    /** OpenShare: start a playlist transfer, and the SDK's own history of transfers and generated files. */
    private var openShareSection: some View {
        Section {
            Button {
                openShare.present()
            } label: {
                Label(OpenShareEntry.title, systemImage: OpenShareEntry.symbol)
            }
            NavigationLink {
                OpenShareHistoryView(configuration: openShare.configuration)
            } label: {
                Label("OpenShare History", systemImage: "clock.arrow.circlepath")
                    .badge(openShare.interruptedCount)
            }
            LabeledContent("Playlist services") {
                Text(openShare.configuration.providers.map(\.displayName).formatted(.list(type: .and)))
                    .foregroundStyle(AppTheme.subtle)
            }
        } header: {
            Text("OpenShare")
        } footer: {
            Text("OpenShare rebuilds a playlist from its link: it reads the playlist, finds each song in OpenTune's catalog and creates the playlist for you.")
        }
    }

    private var discoverySection: some View {
        Section("Discovery & Intelligence") {
            Toggle("Personalized mixes & collections", isOn: $personalizationEnabled)

            Button(role: .destructive) {
                confirmResetProfile = true
            } label: {
                Label("Reset recommendation & skip profile", systemImage: "arrow.counterclockwise")
            }
        }
    }

    private var privacySection: some View {
        Section {
            Toggle("Record listening history", isOn: $recordHistory)
            Button {
                exportLibraryBackup()
            } label: {
                Label("Export library backup (JSON)", systemImage: "square.and.arrow.up")
            }

            Button(role: .destructive) {
                confirmClearHistory = true
            } label: {
                Label("Clear listening history", systemImage: "clock.arrow.circlepath")
            }
            .disabled(library.historyCount == 0)

            Button(role: .destructive) {
                confirmClearSearches = true
            } label: {
                Label("Clear recent searches", systemImage: "magnifyingglass")
            }
            .disabled(library.searches.isEmpty)

            Button(role: .destructive) {
                confirmResetAll = true
            } label: {
                Label("Reset history, downloads & settings", systemImage: "exclamationmark.triangle")
            }
        } header: {
            Text("Privacy")
        } footer: {
            Text("Listening history powers statistics, recommendations, smart playlists and collections. It stays on this device.")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            HStack {
                Text("Version")
                Spacer()
                Text(appVersionString)
                    .foregroundStyle(AppTheme.subtle)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Attribution")
                    .font(.subheadline.weight(.medium))
                Text("Powered by YouTube Music InnerTube & LRCLIB synced lyrics.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
            }

            NavigationLink("Open-source licenses & acknowledgments") {
                OpenSourceLicensesView()
            }

            NavigationLink("Provider privacy") {
                ProviderPrivacyView()
            }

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

            NavigationLink("Diagnostics") {
                DiagnosticsView(storageBytes: storageBytes)
            }
        }
    }

    // MARK: - Helpers

    private var appVersionString: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(version) (\(build))"
    }

    private func refreshStorage() {
        storageBytes = library.storageUsageBytes
    }

    private func exportLibraryBackup() {
        let data = library.exportBackup()
        let filename = "OpenTune-Backup-\(Int(Date().timeIntervalSince1970)).json"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        try? data.write(to: url, options: .atomic)
        exportURL = url
    }

    private func resetAllData() {
        library.clearHistory()
        library.clearSearches()
        for download in library.downloads {
            library.removeDownload(download.song.videoId)
        }
        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
        }
        refreshStorage()
        Haptics.notification(.warning)
    }
}

private struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
}

private struct OpenSourceLicensesView: View {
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
                Text("OpenTune ships no third-party packages. OpenTuneCore is written from scratch for this project.")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
            }
        }
        .navigationTitle("Licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ProviderPrivacyView: View {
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

private struct DiagnosticsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player
    let storageBytes: Int64

    @State private var networkStatus = NetworkStatus()

    var body: some View {
        List {
            Section("Network") {
                LabeledContent("Status", value: networkStatus.isConnected ? "Online" : "Offline")
                LabeledContent("Interface", value: networkStatus.connectionType.rawValue.capitalized)
                LabeledContent("Expensive", value: networkStatus.isExpensive ? "Yes" : "No")
                LabeledContent("Constrained", value: networkStatus.isConstrained ? "Yes" : "No")
            }

            Section("Library") {
                LabeledContent("Liked songs", value: "\(library.liked.count)")
                LabeledContent("Playlists", value: "\(library.playlists.count)")
                LabeledContent("Saved collections", value: "\(library.saved.count)")
                LabeledContent("Downloads", value: "\(library.downloads.count)")
                LabeledContent("History entries", value: "\(library.historyCount)")
                LabeledContent("Storage used", value: ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
            }

            Section("Audio") {
                LabeledContent("Output", value: player.diagnostics.outputRoute)
                LabeledContent("Codec", value: player.diagnostics.codec ?? String(localized: "Unknown"))
                LabeledContent("Bitrate", value: player.diagnostics.bitrateKbps.map { "\($0) kbps" } ?? String(localized: "Unknown"))
                LabeledContent("Source", value: player.diagnostics.isOffline ? String(localized: "Local file") : (player.diagnostics.isHLS ? "HLS stream" : String(localized: "Progressive stream")))
                LabeledContent("Pipeline", value: player.diagnostics.isOffline ? "AVAudioEngine" : "AVPlayer")
                LabeledContent("Equalizer processing", value: player.diagnostics.isEqualizerActive ? String(localized: "Active") : String(localized: "Inactive"))
                LabeledContent("Loudness", value: player.diagnostics.loudnessDb.map { String(format: "%+.1f dB", $0) } ?? String(localized: "Not reported"))
            }

            Section("Playback") {
                LabeledContent("Queue length", value: "\(player.queue.count)")
                LabeledContent("Speed", value: String(format: "%.2gx", player.speed))
                LabeledContent("Keep pitch", value: player.keepPitch ? "On" : "Off")
                LabeledContent("Autoplay", value: player.autoplay ? "On" : "Off")
            }

            Section("System") {
                LabeledContent("iOS", value: ProcessInfo.processInfo.operatingSystemVersionString)
                LabeledContent("Build", value: "\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                LabeledContent("Device", value: UIDevice.current.model)
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            networkStatus = await NetworkMonitor.shared.status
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
    @AppStorage("appearance.weight") private var weight = "medium"

    func body(content: Content) -> some View {
        if #available(iOS 16.1, *) {
            content.fontDesign(appFontDesign(font)).fontWeight(textWeight(weight))
        } else {
            content.font(.system(.body, design: appFontDesign(font))).fontWeight(textWeight(weight))
        }
    }
}
