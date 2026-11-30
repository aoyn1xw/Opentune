import OpenTuneCore
import SwiftUI

/** Settings › General. Keys unchanged from the old single-page Settings. */
struct GeneralSettingsView: View {
    @AppStorage("general.language") private var language = Locale.current.language.languageCode?.identifier ?? "en"
    @AppStorage("general.region") private var region = Locale.current.region?.identifier ?? "US"
    @AppStorage("general.startupTab") private var startupTab = AppTab.home.rawValue
    @AppStorage("general.restoreSession") private var restoreSession = true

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
            Section {
                Picker("Language", selection: $language) {
                    ForEach(languages, id: \.code) { item in
                        Text(item.name).tag(item.code)
                    }
                }
                .onChange(of: language) { _, newLang in
                    Task { await Innertube.shared.setLocale(language: newLang, region: region) }
                }

                Picker("Region", selection: $region) {
                    ForEach(regions, id: \.code) { item in
                        Text(item.name).tag(item.code)
                    }
                }
                .onChange(of: region) { _, newRegion in
                    Task { await Innertube.shared.setLocale(language: language, region: newRegion) }
                }

                Picker("Startup tab", selection: $startupTab) {
                    ForEach(AppTab.primary) { tab in
                        Text(tab.title).tag(tab.rawValue)
                    }
                }

                Toggle("Restore playback session", isOn: $restoreSession)
            } footer: {
                Text("Language and region pick the catalogue OpenTune searches and browses.")
            }
        }
        .navigationTitle("General")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/** Settings › Appearance. */
struct AppearanceSettingsView: View {
    // Matches the registered defaults (S1): follow the system appearance,
    // regular weight. The old inline defaults ("dark" / "medium") shadowed
    // the registered ones and are gone.
    @AppStorage("appearance.colorScheme") private var colorSchemeSetting = "system"
    @AppStorage(AppTheme.accentStorageKey) private var accentPresetRaw = AppTheme.AccentPreset.crimson.rawValue
    @AppStorage("appearance.artworkColors") private var artworkColors = true
    @AppStorage("player.animatedBackground") private var animatedBackgrounds = true
    @AppStorage(Haptics.enabledKey) private var hapticsEnabled = true
    @AppStorage("appearance.font") private var font = "system"
    @AppStorage("appearance.weight") private var weight = "regular"

    var body: some View {
        Form {
            Section {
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
            }

            Section("Text") {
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

            Section {
                Toggle("Tap & selection feedback", isOn: $hapticsEnabled)
            } footer: {
                Text("Tap and selection feedback. Music Haptics — feeling the music while it plays — has its own section.")
            }
        }
        .navigationTitle("Appearance")
        .navigationBarTitleDisplayMode(.inline)
    }
}
