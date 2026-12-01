import AVFoundation
import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

struct AudioEffectsView: View {
    var body: some View {
        AudioEffectsForm()
            .navigationTitle("Audio Effects")
            .navigationBarTitleDisplayMode(.inline)
    }
}

struct AudioEffectsForm: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @ObservedObject private var profiles = AudioProfileStore.shared

    @State private var showingSavePreset = false
    @State private var showingSaveProfile = false
    @State private var newName = ""
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDocument: EqualizerPresetDocument?
    @State private var alertMessage: String?

    static let bandLabels = ["32 Hz", "64 Hz", "125 Hz", "250 Hz", "500 Hz", "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"]

    private var effects: Binding<AudioEffectsProfile> {
        Binding(get: { player.audioEffects }, set: { player.audioEffects = $0 })
    }

    private var activeSavedProfile: AudioEffectsProfile? {
        profiles.library.profile(player.audioEffects.id)
    }

    var body: some View {
        Form {
            statusSection
            profileSection
            equalizerSection
            presetsSection
            toneSection
            stereoSection
            dynamicsSection
            reverbSection
            IntelligentVolumeSection()
            Section {
                Button(role: .destructive) {
                    Haptics.impact(.light)
                    player.resetAllEffects()
                } label: {
                    Label("Reset All Effects", systemImage: "arrow.counterclockwise")
                }
                .disabled(player.audioEffects.isNeutral && !player.effectsBypassed)
            }
        }
        .task { await profiles.loadIfNeeded() }
        .alert("Save Equalizer Preset", isPresented: $showingSavePreset) {
            TextField("Preset name", text: $newName)
            Button("Save") { saveCustomPreset() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves your current preamp and 10-band EQ curve.")
        }
        .alert("Save Audio Profile", isPresented: $showingSaveProfile) {
            TextField("Profile name", text: $newName)
            Button("Save") {
                if let saved = profiles.save(player.audioEffects, name: newName) {
                    player.applySavedEffectsProfile(saved)
                    Haptics.notification(.success)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves every effect on this page so you can switch back to it or tie it to an output device.")
        }
        .alert("Audio Effects", isPresented: Binding(get: { alertMessage != nil }, set: { if !$0 { alertMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .fileImporter(isPresented: $showingImporter, allowedContentTypes: [.json], allowsMultipleSelection: false) { result in
            handleImport(result)
        }
        .fileExporter(isPresented: $showingExporter, document: exportDocument, contentType: .json, defaultFilename: currentPresetFilename) { result in
            if case let .failure(error) = result {
                alertMessage = "Couldn't export the preset: \(error.localizedDescription)"
            }
        }
    }

    private var statusSection: some View {
        Section {
            HStack(alignment: .firstTextBaseline, spacing: AppSpacing.sm) {
                Image(systemName: statusSymbol)
                    .foregroundStyle(statusProcesses ? AppTheme.textAccent : AppTheme.subtle)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(statusTitle)
                        .font(.subheadline.weight(.semibold))
                    Text(player.effectsPipeline.summary)
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .accessibilityElement(children: .combine)
            Toggle("Bypass All Effects", isOn: $player.effectsBypassed)
                .tint(AppTheme.accent)
        } footer: {
            Text("Downloaded and imported songs run through the audio engine. Progressive streams are processed with an audio tap; adaptive (HLS) streams can't be processed.")
        }
    }

    private var statusProcesses: Bool { player.effectsAreProcessing }

    private var statusSymbol: String {
        if player.effectsBypassed { return "slash.circle" }
        if statusProcesses { return "waveform.badge.checkmark" }
        return player.effectsPipeline.processes || player.effectsPipeline == .none || player.effectsPipeline == .streamPending
            ? "waveform" : "exclamationmark.triangle"
    }

    private var statusTitle: String {
        if player.effectsBypassed { return String(localized: "Bypassed") }
        if player.audioEffects.isNeutral { return String(localized: "No effects are turned on") }
        if statusProcesses { return String(localized: "Processing this track") }
        return player.effectsPipeline == .none ? String(localized: "Ready") : String(localized: "Not processing this track")
    }

    private var profileSection: some View {
        Section {
            Menu {
                ForEach(profiles.library.profiles) { profile in
                    Button {
                        Haptics.selection()
                        player.applySavedEffectsProfile(profile)
                    } label: {
                        if profile.id == player.audioEffects.id {
                            Label(profile.name, systemImage: "checkmark")
                        } else {
                            Text(profile.name)
                        }
                    }
                }
                if profiles.library.profiles.isEmpty {
                    Text("No saved profiles")
                }
            } label: {
                LabeledContent("Profile") {
                    Text(activeSavedProfile.map { profile in
                        profile.sameSound(as: player.audioEffects) ? profile.name : String(localized: "\(profile.name) (edited)")
                    } ?? String(localized: "Unsaved"))
                }
            }
            .tint(AppTheme.primaryText)

            if let active = activeSavedProfile, !active.sameSound(as: player.audioEffects) {
                Button {
                    profiles.update(active.id, with: player.audioEffects)
                    Haptics.notification(.success)
                } label: {
                    Label(String(localized: "Update “\(active.name)”"), systemImage: "square.and.arrow.down")
                }
            }
            Button {
                newName = ""
                showingSaveProfile = true
            } label: {
                Label("Save as New Profile…", systemImage: "plus.circle")
            }
            .disabled(!profiles.isLoaded)
            NavigationLink(value: AudioDestination.outputProfiles) {
                Label("Profiles & Output Devices", systemImage: "hifispeaker.2")
            }
        } header: {
            Text("Profile")
        } footer: {
            Text("A profile assigned to an output device is applied automatically when audio moves to that device.")
        }
    }

    private var equalizerSection: some View {
        Section {
            Toggle("Equalizer", isOn: effects.equalizerEnabled)
                .tint(AppTheme.accent)
            if player.audioEffects.equalizerEnabled {
                EffectSlider(title: "Preamp", value: effects.preampDb, range: AudioEffectsProfile.bandGainRange, step: 0.5, text: Self.decibels)
                ForEach(0..<Self.bandLabels.count, id: \.self) { index in
                    EffectSlider(
                        title: Self.bandLabels[index],
                        value: Binding(
                            get: { player.audioEffects.bands.indices.contains(index) ? player.audioEffects.bands[index] : 0 },
                            set: { value in
                                var bands = player.audioEffects.bands
                                guard bands.indices.contains(index) else { return }
                                bands[index] = value
                                player.audioEffects.bands = bands
                            }
                        ),
                        range: AudioEffectsProfile.bandGainRange,
                        step: 0.5,
                        compact: true,
                        text: Self.decibels
                    )
                }
                HStack {
                    Button {
                        Haptics.impact(.light)
                        player.resetEqualizer()
                    } label: {
                        Label("Flat", systemImage: "arrow.counterclockwise")
                    }
                    Spacer()
                    Button {
                        newName = ""
                        showingSavePreset = true
                    } label: {
                        Label("Save Preset", systemImage: "plus.circle")
                    }
                }
                .buttonStyle(.borderless)
            }
        } header: {
            Text("Equalizer")
        }
    }

    private var presetsSection: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: AppSpacing.xs)], spacing: AppSpacing.xs) {
                ForEach(library.equalizerPresets) { preset in
                    let isSelected = player.selectedPresetId == preset.id
                    Button {
                        Haptics.selection()
                        var profile = player.audioEffects.applying(preset)
                        profile.equalizerEnabled = true
                        player.audioEffects = profile
                    } label: {
                        HStack(spacing: 4) {
                            Text(preset.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            if !preset.isBuiltIn {
                                Image(systemName: "person.fill")
                                    .font(.caption2)
                                    .opacity(0.75)
                                    .accessibilityLabel("Custom")
                            }
                        }
                        .foregroundStyle(isSelected ? Color(.systemBackground) : AppTheme.primaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, AppSpacing.xs)
                        .padding(.vertical, AppSpacing.xs)
                        .background(
                            isSelected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(AppTheme.elevatedSurface.opacity(0.7)),
                            in: RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .contextMenu {
                        if !preset.isBuiltIn {
                            Button(role: .destructive) {
                                library.deleteEqualizerPreset(preset.id)
                            } label: {
                                Label("Delete Preset", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            Button {
                showingImporter = true
            } label: {
                Label("Import Preset…", systemImage: "square.and.arrow.down")
            }
            Button {
                prepareExport()
            } label: {
                Label("Export Current Preset", systemImage: "square.and.arrow.up")
            }
        } header: {
            Text("Equalizer Presets")
        }
    }

    private var toneSection: some View {
        Section {
            EffectSlider(title: "Bass", value: effects.bassDb, range: AudioEffectsProfile.shelfRange, step: 0.5, text: Self.decibels)
            EffectSlider(title: "Treble", value: effects.trebleDb, range: AudioEffectsProfile.shelfRange, step: 0.5, text: Self.decibels)
            EffectSlider(title: "Vocal Presence", value: effects.vocalPresenceDb, range: AudioEffectsProfile.presenceRange, step: 0.5, text: Self.decibels)
        } header: {
            Text("Tone")
        } footer: {
            Text("Bass and treble are shelving filters at 110 Hz and 8 kHz. Vocal Presence lifts the 3 kHz range of the centre (mid) channel, where lead vocals usually sit; it doesn't isolate voices.")
        }
    }

    private var stereoSection: some View {
        Section {
            EffectSlider(title: "Stereo Width", value: effects.stereoWidth, range: AudioEffectsProfile.widthRange, step: 0.05, neutral: 1) { value in
                value == 1 ? String(localized: "Normal") : "\(Int((value * 100).rounded()))%"
            }
            .disabled(player.audioEffects.monoAudio)
            EffectSlider(title: "Balance", value: effects.balance, range: -1...1, step: 0.05) { value in
                if abs(value) <= 0.02 { return String(localized: "Centre") }
                let percent = Int((abs(value) * 100).rounded())
                return value < 0 ? String(localized: "\(percent)% Left") : String(localized: "\(percent)% Right")
            }
            Toggle("Mono Audio", isOn: effects.monoAudio)
                .tint(AppTheme.accent)
        } header: {
            Text("Stereo")
        } footer: {
            Text("Width scales the difference between left and right (mid/side). It has no effect on mono recordings.")
        }
    }

    private var dynamicsSection: some View {
        Section {
            EffectSlider(title: "Compression", value: effects.compression, range: 0...1, step: 0.05) { value in
                value == 0 ? String(localized: "Off") : "\(Int((value * 100).rounded()))%"
            }
            EffectSlider(title: "Output Gain", value: effects.outputGainDb, range: AudioEffectsProfile.outputGainRange, step: 0.5, text: Self.decibels)
            Toggle(isOn: effects.clippingProtection) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Clipping Protection")
                    Text("A peak limiter keeps boosted audio below full scale.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .tint(AppTheme.accent)
        } header: {
            Text("Dynamics & Output")
        } footer: {
            Text("Compression evens out loud and quiet passages. Output gain is applied inside the app and never changes the system volume.")
        }
    }

    private var reverbSection: some View {
        Section {
            EffectSlider(title: "Reverb", value: effects.reverbMix, range: 0...1, step: 0.05) { value in
                value == 0 ? String(localized: "Off") : "\(Int((value * 100).rounded()))%"
            }
            Picker("Space", selection: effects.reverbSpace) {
                ForEach(ReverbSpace.allCases) { space in
                    Text(space.title).tag(space)
                }
            }
            .disabled(player.audioEffects.reverbMix == 0)
        } header: {
            Text("Reverb")
        } footer: {
            if player.effectsPipeline == .streamTap || player.effectsPipeline == .streamPending {
                Text("Reverb is only applied to downloaded and imported songs. The current stream plays without it.")
            } else {
                Text("Reverb is applied to downloaded and imported songs.")
            }
        }
    }

    private static func decibels(_ value: Float) -> String {
        let rounded = (value * 2).rounded() / 2
        return rounded > 0 ? String(format: "+%.1f dB", rounded) : String(format: "%.1f dB", rounded)
    }

    private var currentPresetFilename: String {
        let name = library.equalizerPresets.first { $0.id == player.selectedPresetId }?.name ?? "OpenTune-EQ"
        return name.replacingOccurrences(of: " ", with: "-") + ".json"
    }

    private func saveCustomPreset() {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let preset = EqualizerPreset(
            id: "eq-custom-\(UUID().uuidString.prefix(8).lowercased())",
            name: trimmed,
            isBuiltIn: false,
            preampDb: player.eqPreampDb,
            bands: player.eqBands
        )
        library.saveEqualizerPreset(preset)
        player.applyEqualizerPreset(preset)
        Haptics.notification(.success)
    }

    private func prepareExport() {
        let preset = library.equalizerPresets.first { $0.id == player.selectedPresetId }
            ?? EqualizerPreset(id: "eq-custom-export", name: "Custom EQ", isBuiltIn: false, preampDb: player.eqPreampDb, bands: player.eqBands)
        guard let data = library.exportEqualizerPreset(preset) else {
            alertMessage = "Couldn't export the preset."
            return
        }
        exportDocument = EqualizerPresetDocument(data: data)
        showingExporter = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            Task {
                do {
                    let data = try await Task.detached(priority: .userInitiated) {
                        let accessing = url.startAccessingSecurityScopedResource()
                        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                        return try Data(contentsOf: url)
                    }.value
                    let imported = try library.importEqualizerPreset(data)
                    player.applyEqualizerPreset(imported)
                    Haptics.notification(.success)
                } catch {
                    alertMessage = "Couldn't read the preset file: \(error.localizedDescription)"
                }
            }
        case let .failure(error):
            alertMessage = "Couldn't import the preset: \(error.localizedDescription)"
        }
    }
}

struct EffectSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Float
    let range: ClosedRange<Float>
    let step: Float
    var neutral: Float = 0
    var compact = false
    let text: (Float) -> String

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var titleWidth: CGFloat = 56
    @ScaledMetric(relativeTo: .caption) private var valueWidth: CGFloat = 60

    init(
        title: String, value: Binding<Float>, range: ClosedRange<Float>, step: Float, neutral: Float = 0, compact: Bool = false,
        text: @escaping (Float) -> String
    ) {
        self.title = LocalizedStringKey(title)
        _value = value
        self.range = range
        self.step = step
        self.neutral = neutral
        self.compact = compact
        self.text = text
    }

    private var slider: some View {
        Slider(
            value: Binding(get: { Double(value) }, set: { value = Float($0) }),
            in: Double(range.lowerBound)...Double(range.upperBound),
            step: Double(step)
        )
        .tint(AppTheme.accent)
        .accessibilityLabel(Text(title))
        .accessibilityValue(text(value))
    }

    private var valueLabel: some View {
        Text(text(value))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(value == neutral ? AppTheme.subtle : AppTheme.textAccent)
    }

    var body: some View {
        if compact && !dynamicTypeSize.isAccessibilitySize {
            HStack(spacing: AppSpacing.sm) {
                Text(title)
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: titleWidth, alignment: .leading)
                slider
                valueLabel
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(width: valueWidth, alignment: .trailing)
            }
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(title)
                    Spacer()
                    valueLabel
                }
                slider
            }
        }
    }
}

struct IntelligentVolumeSection: View {
    @EnvironmentObject private var player: Player
    @ObservedObject private var analysis = AudioAnalysisCoordinator.shared

    var body: some View {
        Section {
            Toggle("Intelligent Volume", isOn: $player.loudness.isEnabled)
                .tint(AppTheme.accent)
            if player.loudness.isEnabled {
                Picker("Normalize by", selection: $player.loudness.mode) {
                    ForEach(LoudnessMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Target Loudness")
                        Spacer()
                        Text("\(Int(player.loudness.targetLUFS)) LUFS")
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(AppTheme.subtle)
                    }
                    Slider(value: $player.loudness.targetLUFS, in: LoudnessSettings.targetRange, step: 1)
                        .tint(AppTheme.accent)
                        .accessibilityLabel("Target loudness")
                        .accessibilityValue("\(Int(player.loudness.targetLUFS)) LUFS")
                }
                Toggle(isOn: $player.loudness.peakProtection) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Peak Protection")
                        Text("Only boosts quiet songs as far as their measured peak allows.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                .tint(AppTheme.accent)
                if player.current != nil {
                    LabeledContent("This Song") {
                        Text(statusText)
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline)
                    if let request = analysisRequest {
                        Button {
                            analysis.requestNow(request)
                        } label: {
                            if analysis.status[request.videoId] == .analyzing {
                                Label("Measuring…", systemImage: "waveform")
                            } else {
                                Label("Measure This Song", systemImage: "waveform.badge.magnifyingglass")
                            }
                        }
                        .disabled(analysis.status[request.videoId] == .analyzing)
                    }
                    if let request = analysisRequest, case let .unavailable(reason) = analysis.status[request.videoId] {
                        Text(reason)
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            }
        } header: {
            Text("Intelligent Volume")
        } footer: {
            Text(footer)
        }
    }

    private var analysisRequest: AudioAnalysisCoordinator.Request? {
        guard let song = player.current, let url = player.currentLocalURL, analysis.analyses[song.videoId] == nil,
              player.loudnessGain.source != .analysis else { return nil }
        return .init(videoId: song.videoId, url: url, albumKey: AudioAnalysisCoordinator.albumKey(for: song))
    }

    private var statusText: String {
        let gain = player.loudnessGain
        switch gain.basis {
        case .off: return String(localized: "Off")
        case .unmeasured: return String(localized: "No loudness data — original level")
        case .track, .album:
            let amount = String(format: "%+.1f dB", gain.gainDb)
            let basis = gain.basis == .album ? String(localized: "album") : (gain.source?.title ?? String(localized: "track"))
            if gain.limitedByPipeline { return String(localized: "\(amount) · \(basis) · boost needs a processed source") }
            if gain.limitedByPeak { return String(localized: "\(amount) · \(basis) · limited by peak") }
            return "\(amount) · \(basis)"
        }
    }

    private var footer: String {
        var text = String(localized: "Evens out perceived volume using ReplayGain tags, the loudness YouTube Music reports, or an on-device BS.1770 measurement of downloaded files. Dynamics are preserved, gain changes are ramped, and the system volume is never touched.")
        if player.loudness.isEnabled, player.loudness.mode == .album, player.current != nil, player.loudnessGain.basis != .album {
            text += " " + String(localized: "Album mode needs an album ReplayGain tag or \(LoudnessSettings.minimumAlbumTracks) measured songs from the album; this song uses its own loudness until then.")
        }
        return text
    }
}

struct AudioOutputProfilesView: View {
    @EnvironmentObject private var player: Player
    @ObservedObject private var profiles = AudioProfileStore.shared
    @State private var route = AudioOutputRoute.current
    @State private var renaming: AudioEffectsProfile?
    @State private var newName = ""

    var body: some View {
        List {
            if let route {
                Section {
                    Picker(selection: Binding(
                        get: { profiles.library.assignments.first { $0.routeKey == route.key }?.profileId ?? "" },
                        set: { id in
                            profiles.assign(profileId: id.isEmpty ? nil : id, to: route)
                            if let profile = profiles.library.profile(id) { player.applySavedEffectsProfile(profile) }
                        }
                    )) {
                        Text("None").tag("")
                        ForEach(profiles.library.profiles) { profile in
                            Text(profile.name).tag(profile.id)
                        }
                    } label: {
                        Label(route.name, systemImage: AudioOutputRoute.symbol(forPortType: route.portType))
                    }
                    .disabled(profiles.library.profiles.isEmpty)
                } header: {
                    Text("Current Output")
                } footer: {
                    Text(profiles.library.profiles.isEmpty
                        ? "Save a profile first, then choose it here to use it whenever this device is connected."
                        : "The chosen profile is applied automatically whenever audio plays through this device.")
                }
            }

            Section("Saved Profiles") {
                if profiles.library.profiles.isEmpty {
                    Text("No saved profiles yet. Use “Save as New Profile” on the Audio Effects page.")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
                ForEach(profiles.library.profiles) { profile in
                    Button {
                        Haptics.selection()
                        player.applySavedEffectsProfile(profile)
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name)
                                    .foregroundStyle(AppTheme.primaryText)
                                Text(summary(profile))
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                                    .lineLimit(2)
                            }
                            Spacer()
                            if profile.id == player.audioEffects.id {
                                Image(systemName: "checkmark")
                                    .foregroundStyle(AppTheme.textAccent)
                                    .accessibilityLabel("Active")
                            }
                        }
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            profiles.delete(profile.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .contextMenu {
                        Button {
                            newName = profile.name
                            renaming = profile
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        Button {
                            profiles.duplicate(profile.id)
                        } label: {
                            Label("Duplicate", systemImage: "plus.square.on.square")
                        }
                        if let route {
                            Button {
                                profiles.assign(profileId: profile.id, to: route)
                                player.applySavedEffectsProfile(profile)
                            } label: {
                                Label(String(localized: "Use with \(route.name)"), systemImage: AudioOutputRoute.symbol(forPortType: route.portType))
                            }
                        }
                        Button(role: .destructive) {
                            profiles.delete(profile.id)
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }

            if !profiles.library.assignments.isEmpty {
                Section("Devices") {
                    ForEach(profiles.library.assignments) { assignment in
                        LabeledContent {
                            Text(profiles.library.profile(assignment.profileId)?.name ?? "")
                        } label: {
                            Label(assignment.routeName, systemImage: AudioOutputRoute.symbol(forPortType: assignment.portType))
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                profiles.removeAssignment(routeKey: assignment.routeKey)
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Profiles & Devices")
        .navigationBarTitleDisplayMode(.inline)
        .task { await profiles.loadIfNeeded() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { _ in
            route = AudioOutputRoute.current
        }
        .alert("Rename Profile", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Profile name", text: $newName)
            Button("Rename") {
                if let renaming { profiles.rename(renaming.id, to: newName) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func summary(_ profile: AudioEffectsProfile) -> String {
        var parts: [String] = []
        if profile.equalizerIsShaping { parts.append(String(localized: "EQ")) }
        if profile.bassDb > 0 { parts.append(String(localized: "Bass +\(Int(profile.bassDb))")) }
        if profile.trebleDb > 0 { parts.append(String(localized: "Treble +\(Int(profile.trebleDb))")) }
        if profile.vocalPresenceDb > 0 { parts.append(String(localized: "Presence")) }
        if profile.stereoWidth != 1 { parts.append(String(localized: "Width \(Int(profile.stereoWidth * 100))%")) }
        if profile.balance != 0 { parts.append(String(localized: "Balance")) }
        if profile.monoAudio { parts.append(String(localized: "Mono")) }
        if profile.compression > 0 { parts.append(String(localized: "Compression")) }
        if profile.reverbMix > 0 { parts.append(String(localized: "Reverb")) }
        if profile.outputGainDb != 0 { parts.append(String(format: "%+.1f dB", profile.outputGainDb)) }
        return parts.isEmpty ? String(localized: "No effects") : parts.joined(separator: " · ")
    }
}
