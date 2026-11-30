import OpenTuneCore
import SwiftUI
import UniformTypeIdentifiers

/// Professional Equalizer & Audio Effects sheet with 10-band graphic EQ,
/// preamp, presets (built-in + custom JSON import/export), crossfade, stereo balance,
/// mono audio, loudness normalization, and live audio pipeline diagnostics.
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
            ScrollView {
                VStack(spacing: AppSpacing.md) {
                    capabilityBanner
                    equalizerCard
                    presetsCard
                    effectsCard
                    diagnosticsCard
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.sm)
            }
            .background(AppTheme.background.ignoresSafeArea())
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
        .preferredColorScheme(.dark)
    }

    // MARK: - Capability Banner

    @ViewBuilder
    private var capabilityBanner: some View {
        if !player.isEqualizerActive {
            HStack(alignment: .top, spacing: AppSpacing.sm) {
                Image(systemName: "info.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.orange)
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 3) {
                    Text(player.eqEnabled ? "EQ Standby (Remote Stream)" : "Equalizer Inactive")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text("Equalizer, preamp, and stereo balance apply to downloaded/local tracks processed by AVAudioEngine. Remote streams play via AVPlayer and bypass DSP.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(AppSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous), tint: .orange.opacity(0.18))
        } else {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: "checkmark.seal.fill")
                    .foregroundStyle(AppTheme.success)
                Text("AVAudioEngine DSP Active on Local Track")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
            }
            .padding(AppSpacing.sm)
            .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous), tint: AppTheme.success.opacity(0.16))
        }
    }

    // MARK: - Equalizer & 10-Band Sliders

    private var equalizerCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            HStack {
                Toggle("Enable Equalizer", isOn: $player.eqEnabled)
                    .font(.headline)
                    .tint(AppTheme.accent)
            }

            // Preamp slider
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                HStack {
                    Text("Preamp")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.primaryText)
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
            .opacity(player.eqEnabled ? 1 : 0.5)
            .disabled(!player.eqEnabled)

            Divider().overlay(AppTheme.separator)

            // 10-band vertical graphic EQ
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppSpacing.sm) {
                    ForEach(0..<Self.bandLabels.count, id: \.self) { index in
                        let currentDb: Float = player.eqBands.indices.contains(index) ? player.eqBands[index] : 0
                        VerticalBandSlider(
                            label: Self.bandLabels[index],
                            value: Binding(
                                get: { player.eqBands.indices.contains(index) ? player.eqBands[index] : 0 },
                                set: { newValue in
                                    guard player.eqBands.indices.contains(index) else { return }
                                    player.eqBands[index] = newValue
                                }
                            ),
                            range: minGainDb...maxGainDb,
                            isEnabled: player.eqEnabled
                        )
                        .accessibilityLabel("\(Self.bandLabels[index]) band")
                        .accessibilityValue(formatDb(currentDb))
                    }
                }
                .padding(.vertical, AppSpacing.xs)
            }
            .opacity(player.eqEnabled ? 1 : 0.45)

            HStack(spacing: AppSpacing.sm) {
                Button {
                    Haptics.impact(.light)
                    player.resetEqualizer()
                } label: {
                    Label("Reset to Flat", systemImage: "arrow.counterclockwise")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .liquidGlassButton(prominent: false)

                Button {
                    newPresetName = ""
                    showingSavePresetAlert = true
                } label: {
                    Label("Save Preset", systemImage: "plus.circle")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                }
                .liquidGlassButton(prominent: true, tint: AppTheme.accent)
            }
        }
        .padding(AppSpacing.md)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    // MARK: - Presets & Import/Export

    private var presetsCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack {
                Text("Presets")
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
                Spacer()
                Button {
                    showingImporter = true
                } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button {
                    prepareExport()
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
        }
        .padding(AppSpacing.md)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    // MARK: - Audio Effects (Crossfade, Stereo Balance, Mono, Loudness)

    private var effectsCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            Text("Audio Effects")
                .font(.headline)
                .foregroundStyle(AppTheme.primaryText)

            // Crossfade duration
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                HStack {
                    Text("Crossfade Duration")
                        .font(.subheadline.weight(.medium))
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

            Divider().overlay(AppTheme.separator)

            // Stereo Balance
            VStack(alignment: .leading, spacing: AppSpacing.xxs) {
                HStack {
                    Text("Stereo Balance")
                        .font(.subheadline.weight(.medium))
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

            Divider().overlay(AppTheme.separator)

            Toggle("Mono Audio", isOn: $player.monoAudio)
                .font(.subheadline.weight(.medium))
                .tint(AppTheme.accent)

            Toggle("Loudness Normalization", isOn: $player.loudnessNormalization)
                .font(.subheadline.weight(.medium))
                .tint(AppTheme.accent)
        }
        .padding(AppSpacing.md)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    // MARK: - Live Diagnostics Readout

    private var diagnosticsCard: some View {
        let info = DiagnosticsInspector.read(
            from: player.diagnostics,
            isEqualizerActive: player.isEqualizerActive,
            crossfadeDuration: player.crossfadeDuration
        )

        return VStack(alignment: .leading, spacing: AppSpacing.sm) {
            Label("Live Audio Diagnostics", systemImage: "waveform.path.ecg")
                .font(.headline)
                .foregroundStyle(AppTheme.primaryText)

            VStack(spacing: AppSpacing.xs) {
                diagnosticRow("Codec", info.codec)
                diagnosticRow("Bitrate", info.bitrate)
                diagnosticRow("Output Route", info.outputRoute)
                diagnosticRow("EQ Active", info.eqActive ? "Active" : "Bypassed", highlight: info.eqActive)
                diagnosticRow("Crossfade Active", info.crossfadeActive ? "Active" : "Off", highlight: info.crossfadeActive)
            }
        }
        .padding(AppSpacing.md)
        .liquidGlass(in: RoundedRectangle(cornerRadius: AppRadius.lg, style: .continuous))
    }

    private func diagnosticRow(_ title: String, _ value: String, highlight: Bool = false) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
            Spacer()
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(highlight ? AppTheme.success : AppTheme.primaryText)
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

// MARK: - Vertical Band Slider

private struct VerticalBandSlider: View {
    let label: String
    @Binding var value: Float
    let range: ClosedRange<Float>
    let isEnabled: Bool

    private let trackHeight: CGFloat = 160

    var body: some View {
        VStack(spacing: AppSpacing.xs) {
            Text(shortDb(value))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(value == 0 ? AppTheme.subtle : AppTheme.primaryText)
                .frame(width: 40)

            GeometryReader { geo in
                let height = geo.size.height
                let span = CGFloat(range.upperBound - range.lowerBound)
                let normalized = CGFloat(value - range.lowerBound) / max(span, 0.001)
                let thumbY = height * (1 - normalized)
                let zeroY = height * 0.5

                ZStack(alignment: .top) {
                    Capsule()
                        .fill(AppTheme.separator)
                        .frame(width: 4, height: height)

                    // Center 0 dB tick
                    Rectangle()
                        .fill(Color.white.opacity(0.35))
                        .frame(width: 14, height: 1)
                        .offset(y: zeroY)

                    // Active fill from 0 dB to current value
                    Capsule()
                        .fill(isEnabled ? AppTheme.accent : AppTheme.subtle)
                        .frame(
                            width: 4,
                            height: max(2, abs(thumbY - zeroY))
                        )
                        .offset(y: min(thumbY, zeroY))

                    Circle()
                        .fill(.white)
                        .frame(width: 18, height: 18)
                        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
                        .offset(y: min(max(thumbY - 9, 0), height - 18))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { drag in
                            guard isEnabled else { return }
                            let clampedY = min(max(drag.location.y, 0), height)
                            let ratio = 1 - (clampedY / height)
                            let raw = range.lowerBound + Float(ratio) * (range.upperBound - range.lowerBound)
                            // Snap to 0.5 dB steps
                            value = (raw * 2).rounded() / 2
                        }
                )
            }
            .frame(width: 42, height: trackHeight)

            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityAdjustableAction { direction in
            guard isEnabled else { return }
            let delta: Float = direction == .increment ? 1.0 : -1.0
            value = min(max(value + delta, range.lowerBound), range.upperBound)
        }
    }

    private func shortDb(_ db: Float) -> String {
        if abs(db) < 0.25 { return "0" }
        return db > 0 ? String(format: "+%.0f", db) : String(format: "%.0f", db)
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
