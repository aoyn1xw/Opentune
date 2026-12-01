import OpenTuneCore
import SwiftUI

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

struct AppearanceSettingsView: View {
    @AppStorage("appearance.colorScheme") private var colorSchemeSetting = "system"
    @AppStorage("appearance.artworkColors") private var artworkColors = true
    @AppStorage("player.animatedBackground") private var animatedBackgrounds = true
    @AppStorage(Haptics.enabledKey) private var hapticsEnabled = true
    @AppStorage("appearance.font") private var font = "system"
    @AppStorage("appearance.weight") private var weight = "regular"
    @AppStorage(MotionArtworkPreference.storageKey) private var motionArtwork = MotionArtworkPreference.standard.rawValue

    private var motionArtworkEnabled: Binding<Bool> {
        Binding(
            get: { MotionArtworkPreference(stored: motionArtwork).isEnabled },
            set: { motionArtwork = ($0 ? MotionArtworkPreference.standard : .off).rawValue }
        )
    }

    var body: some View {
        Form {
            Section {
                Picker("Theme", selection: $colorSchemeSetting) {
                    Text("System").tag("system")
                    Text("Light").tag("light")
                    Text("Dark").tag("dark")
                }

                Toggle("Artwork-based colors", isOn: $artworkColors)
                Toggle("Animated backgrounds", isOn: $animatedBackgrounds)
            }

            Section {
                Toggle("Motion artwork", isOn: motionArtworkEnabled)
                    .onChange(of: motionArtwork) {
                        MotionArtworkManager.shared.preferenceChanged()
                    }
            } footer: {
                Text("Plays a short, silent video loop in place of the cover on album pages and in Now Playing, and offers it to the system Now Playing display. The catalogue OpenTune browses has no animated covers, so motion artwork comes only from a video or animated image you add from an album's More menu, or from a video track inside a file you imported. It stays on this device and needs no network. Apple Music's animated covers aren't offered to other apps through Apple's public APIs. Loops pause with Reduce Motion, Auto-Play Video Previews off, Low Power Mode, or when the device is hot.")
            }

            Section {
                AccentSwatchGrid()
                    .listRowInsets(EdgeInsets(top: AppSpacing.sm, leading: AppSpacing.md, bottom: AppSpacing.sm, trailing: AppSpacing.md))
            } header: {
                HStack {
                    Text("Accent Color")
                    Spacer()
                    Text(AppTheme.currentPreset.displayName)
                        .foregroundStyle(AppTheme.textAccent)
                }
            } footer: {
                Text("The accent applies across the app, widgets and Live Activities as soon as you pick it.")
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

private struct AccentSwatchGrid: View {
    private let columns = [GridItem(.adaptive(minimum: 44), spacing: AppSpacing.sm)]

    var body: some View {
        let selected = AppTheme.currentPreset
        LazyVGrid(columns: columns, spacing: AppSpacing.sm) {
            ForEach(AppTheme.AccentPreset.allCases) { preset in
                Button {
                    Haptics.selection()
                    withAnimation(.snappy(duration: 0.25)) { AccentStore.shared.select(preset) }
                } label: {
                    ZStack {
                        Circle()
                            .fill(preset.color.gradient)
                            .frame(width: 36, height: 36)
                        if preset == selected {
                            Circle()
                                .strokeBorder(preset.color, lineWidth: 2.5)
                                .frame(width: 46, height: 46)
                            Image(systemName: "checkmark")
                                .font(.footnote.weight(.bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(preset.displayName)
                .accessibilityAddTraits(preset == selected ? [.isSelected] : [])
            }
        }
    }
}
