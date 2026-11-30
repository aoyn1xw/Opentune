import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

/// Equalizer & Audio sheet as a native Form: 10-band graphic EQ, preamp,
/// presets (built-in + custom JSON import/export), crossfade, gapless,
/// playback speed, streaming quality, stereo balance, mono audio, and
/// loudness normalization. Controls that only apply to one pipeline are
/// disabled with a concise explanation instead of a banner, and the old
/// Diagnostics section is gone — that data lives in Settings > Diagnostics.
struct AudioSettingsSheet: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    @State private var showingSavePresetAlert = false
    @State private var newPresetName = ""
    @State private var showingImporter = false
    @State private var showingExporter = false
    @State private var exportDocument: EqualizerPresetDocument?
    @State private var alertMessage: String?

    static let bandLabels = [
        "32 Hz", "64 Hz", "125 Hz", "250 Hz", "500 Hz",
        "1 kHz", "2 kHz", "4 kHz", "8 kHz", "16 kHz"
    ]

    private let minGainDb: Float = -12
    private let maxGainDb: Float = 12

    var body: some View {
        NavigationStack {
            Form {
                equalizerSection
                presetsSection
                playbackSection
                qualitySection
                outputSection
            }
            .navigationTitle("Equalizer & Audio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .alert("Save Custom Preset", isPresented: $showingSavePresetAlert) {
                TextField("Preset name", text: $newPresetName)
                Button("Save") { saveCustomPreset() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Saves your current preamp and 10-band EQ curve.")
            }
            .alert("Equalizer Preset", isPresented: Binding(
                get: { alertMessage != nil },
                set: { if !$0 { alertMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(alertMessage ?? "")
            }
            .fileImporter(
                isPresented: $showingImporter,
                allowedContentTypes: [.json],
                allowsMultipleSelection: false
            ) { result in
                handleImport(result)
            }
            .fileExporter(
                isPresented: $showingExporter,
                document: exportDocument,
                contentType: .json,
                defaultFilename: currentPresetFilename
            ) { result in
                if case let .failure(error) = result {
                    alertMessage = "Export failed: \(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - Equalizer

    /** The EQ curve is real DSP on the audio engine, which only processes
     downloaded and local tracks. While a remote stream plays the sliders are
     disabled — adjustable sliders would be tuning an EQ that does nothing —
     but the toggle and presets stay available, since they shape the curve
     that applies when a local track plays. */
    private var equalizerSection: some View {
        Section {
            Toggle("Enable Equalizer", isOn: $player.eqEnabled)
                .tint(AppTheme.accent)

            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Preamp")
                    Spacer()
                    Text(formatDb(player.eqPreampDb))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.accent)
                }
                Slider(
                    value: Binding(
                        get: { Double(player.eqPreampDb) },
                        set: { player.eqPreampDb = Float($0) }
                    ),
                    in: Double(minGainDb)...Double(maxGainDb),
                    step: 0.5
                )
                .tint(AppTheme.accent)
                .accessibilityLabel("Preamp")
                .accessibilityValue(formatDb(player.eqPreampDb))
            }
            .disabled(!player.isEqualizerActive)

            ForEach(0..<Self.bandLabels.count, id: \.self) { index in
                let currentDb: Float = player.eqBands.indices.contains(index) ? player.eqBands[index] : 0
                HStack(spacing: AppSpacing.sm) {
                    Text(Self.bandLabels[index])
                        .font(.subheadline)
                        .frame(width: 52, alignment: .leading)
                    Slider(
                        value: Binding(
                            get: { Double(player.eqBands.indices.contains(index) ? player.eqBands[index] : 0) },
                            set: { newValue in
                                guard player.eqBands.indices.contains(index) else { return }
                                player.eqBands[index] = Float(newValue)
                            }
                        ),
                        in: Double(minGainDb)...Double(maxGainDb),
                        step: 0.5
                    )
                    .tint(AppTheme.accent)
                    .accessibilityLabel("\(Self.bandLabels[index]) band")
                    .accessibilityValue(formatDb(currentDb))
                    Text(formatDb(currentDb))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(currentDb == 0 ? AppTheme.subtle : AppTheme.accent)
                        .frame(width: 52, alignment: .trailing)
                }
            }
            .disabled(!player.isEqualizerActive)

            HStack {
                Button {
                    Haptics.impact(.light)
                    player.resetEqualizer()
                } label: {
                    Label("Reset to Flat", systemImage: "arrow.counterclockwise")
                }

                Spacer()

                Button {
                    newPresetName = ""
                    showingSavePresetAlert = true
                } label: {
                    Label("Save Preset", systemImage: "plus.circle")
                }
            }
        } header: {
            Text("Equalizer")
        } footer: {
            if !player.eqEnabled {
                Text("Applies to downloaded and local tracks. Remote streams play through AVPlayer and bypass the equalizer.")
            } else if !player.isEqualizerActive {
                Text("The equalizer is on, but the current track is a remote stream — it will apply to downloaded and local tracks.")
            }
        }
    }

    // MARK: - Presets

    private var presetsSection: some View {
        Section {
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

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 115), spacing: AppSpacing.xs)], spacing: AppSpacing.xs) {
                ForEach(library.equalizerPresets) { preset in
                    let isSelected = player.selectedPresetId == preset.id
                    Button {
                        Haptics.selection()
                        player.applyEqualizerPreset(preset)
                    } label: {
                        HStack(spacing: 4) {
                            Text(preset.name)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                            if !preset.isBuiltIn {
                                Image(systemName: "person.fill")
                                    .font(.caption2)
                                    .opacity(0.75)
                            }
                        }
                        .foregroundStyle(isSelected ? .black : AppTheme.primaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, AppSpacing.xs)
                        .padding(.vertical, AppSpacing.xs)
                        .background(
                            isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(AppTheme.elevatedSurface.opacity(0.7)),
                            in: RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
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
        } header: {
            Text("Presets")
        }
    }

    // MARK: - Playback

    private var playbackSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Crossfade Duration")
                    Spacer()
                    Text(player.crossfadeDuration <= 0 ? "Off" : String(format: "%.1fs", player.crossfadeDuration))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(player.crossfadeDuration > 0 ? AppTheme.accent : AppTheme.subtle)
                }
                Slider(value: $player.crossfadeDuration, in: 0...12, step: 0.5)
                    .tint(AppTheme.accent)
                    .accessibilityLabel("Crossfade duration")
                    .accessibilityValue(player.crossfadeDuration <= 0 ? "Off" : String(format: "%.1f seconds", player.crossfadeDuration))
            }
            // Crossfade is a two-player stream hand-over; a local track plays
            // gaplessly on the engine instead.
            .disabled(player.diagnostics.isOffline)

            Toggle("Gapless Playback", isOn: $player.gaplessEnabled)
                .tint(AppTheme.accent)

            Picker("Playback Speed", selection: $player.speed) {
                ForEach(SpeedMenu.speeds, id: \.self) { value in
                    Text(SpeedMenu.label(value)).tag(value)
                }
            }

            Toggle("Keep the Pitch", isOn: $player.keepPitch)
                .tint(AppTheme.accent)

            Toggle("Loudness Normalization", isOn: $player.loudnessNormalization)
                .tint(AppTheme.accent)
        } header: {
            Text("Playback")
        } footer: {
            Text("Crossfade applies to streamed tracks. Gapless playback applies to downloaded and local tracks.")
        }
    }

    // MARK: - Streaming Quality

    private var qualitySection: some View {
        Section {
            Picker("Wi-Fi Quality", selection: $player.wifiOnlyQuality) {
                Text("Low (64 kbps)").tag("low")
                Text("Medium (128 kbps)").tag("medium")
                Text("High (Best Available)").tag("high")
            }

            Picker("Cellular Quality", selection: $player.cellularQuality) {
                Text("Low (64 kbps)").tag("low")
                Text("Medium (128 kbps)").tag("medium")
                Text("High (Best Available)").tag("high")
            }
        } header: {
            Text("Streaming Quality")
        } footer: {
            Text("Lower quality uses less data. High has no bitrate cap.")
        }
    }

    // MARK: - Output

    private var outputSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Stereo Balance")
                    Spacer()
                    Text(balanceLabel(player.stereoBalance))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(abs(player.stereoBalance) > 0.02 ? AppTheme.accent : AppTheme.subtle)
                    if abs(player.stereoBalance) > 0.02 {
                        Button("Center") {
                            Haptics.selection()
                            player.stereoBalance = 0
                        }
                        .font(.caption2.weight(.semibold))
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
                HStack(spacing: AppSpacing.xs) {
                    Text("L")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(AppTheme.subtle)
                    Slider(
                        value: Binding(
                            get: { Double(player.stereoBalance) },
                            set: { player.stereoBalance = Float($0) }
                        ),
                        in: -1...1,
                        step: 0.05
                    )
                    .tint(AppTheme.accent)
                    .accessibilityLabel("Stereo balance")
                    .accessibilityValue(balanceLabel(player.stereoBalance))
                    Text("R")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(AppTheme.subtle)
                }
            }

            Toggle("Mono Audio", isOn: $player.monoAudio)
                .tint(AppTheme.accent)
        } header: {
            Text("Output")
        } footer: {
            Text("Stereo balance and mono audio apply to downloaded and local tracks.")
        }
    }

    // MARK: - Preset Helpers

    private var currentPresetFilename: String {
        let activeName = library.equalizerPresets.first { $0.id == player.selectedPresetId }?.name ?? "OpenTune-EQ"
        return activeName.replacingOccurrences(of: " ", with: "-") + ".json"
    }

    private func saveCustomPreset() {
        let trimmed = newPresetName.trimmingCharacters(in: .whitespacesAndNewlines)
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
            ?? EqualizerPreset(
                id: "eq-custom-export",
                name: "Custom EQ",
                isBuiltIn: false,
                preampDb: player.eqPreampDb,
                bands: player.eqBands
            )
        guard let data = library.exportEqualizerPreset(preset) else {
            alertMessage = "Could not export preset."
            return
        }
        exportDocument = EqualizerPresetDocument(data: data)
        showingExporter = true
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case let .success(urls):
            guard let url = urls.first else { return }
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            do {
                let data = try Data(contentsOf: url)
                let imported = try library.importEqualizerPreset(data)
                player.applyEqualizerPreset(imported)
                Haptics.notification(.success)
            } catch {
                alertMessage = "Invalid preset JSON: \(error.localizedDescription)"
            }
        case let .failure(error):
            alertMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    private func formatDb(_ db: Float) -> String {
        let rounded = (db * 2).rounded() / 2
        if rounded > 0 { return String(format: "+%.1f dB", rounded) }
        return String(format: "%.1f dB", rounded)
    }

    private func balanceLabel(_ balance: Float) -> String {
        if abs(balance) <= 0.02 { return "Center" }
        let pct = Int((abs(balance) * 100).rounded())
        return balance < 0 ? "\(pct)% Left" : "\(pct)% Right"
    }
}

// MARK: - JSON Document for Preset Export

struct EqualizerPresetDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }

    var data: Data

    init(data: Data) {
        self.data = data
    }

    init(configuration: ReadConfiguration) throws {
        self.data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
