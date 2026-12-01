import OpenTuneCore
import SwiftUI

struct SectionRepeatSheet: View {
    @EnvironmentObject private var player: Player
    @ObservedObject private var analysis = AudioAnalysisCoordinator.shared
    @Environment(\.dismiss) private var dismiss

    @State private var showingSave = false
    @State private var sectionName = ""

    private var range: ClosedRange<Double>? { player.repeatSection }

    var body: some View {
        NavigationStack {
            Form {
                overviewSection
                if let range {
                    boundarySection(range)
                    Section {
                        Toggle("Repeat Section", isOn: Binding(
                            get: { player.repeatSectionEnabled },
                            set: { player.setRepeatSectionEnabled($0) }
                        ))
                        .tint(AppTheme.accent)
                    } footer: {
                        Text("While a section repeats, crossfade, gapless hand-over and autoplay wait. Your repeat mode is kept and takes over again when you turn the section off.")
                    }
                }
                savedSection
                if range != nil {
                    Section {
                        Button(role: .destructive) {
                            Haptics.impact(.light)
                            player.clearRepeatSection()
                        } label: {
                            Label("Reset Boundaries", systemImage: "arrow.counterclockwise")
                        }
                    }
                }
            }
            .navigationTitle("Section Repeat")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task(id: player.current?.videoId) {
                if let id = player.current?.videoId { _ = await analysis.lookup(id) }
            }
            .alert("Save Section", isPresented: $showingSave) {
                TextField("Name", text: $sectionName)
                Button("Save") { player.saveRepeatSection(named: sectionName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Saved sections are kept with this song and offered again the next time it plays.")
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var overviewSection: some View {
        Section {
            if let song = player.current {
                ProgressReader { progress in
                    SectionWaveform(
                        waveform: analysis.analyses[song.videoId]?.waveform,
                        duration: player.duration,
                        section: range,
                        enabled: player.repeatSectionEnabled,
                        position: progress.position
                    )
                    .frame(height: 64)
                }
                if analysis.analyses[song.videoId] == nil {
                    if let url = player.currentLocalURL {
                        let busy = analysis.status[song.videoId] == .analyzing
                        Button {
                            analysis.requestNow(.init(videoId: song.videoId, url: url, albumKey: AudioAnalysisCoordinator.albumKey(for: song)))
                        } label: {
                            Label(busy ? "Analysing…" : "Show Waveform", systemImage: "waveform")
                        }
                        .disabled(busy)
                    } else {
                        Text("No waveform: this song is streaming, and only downloaded or imported audio is analysed.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                if range == nil {
                    Button {
                        player.setRepeatSectionStart(at: player.precisePosition)
                    } label: {
                        Label("Set Start at Current Position", systemImage: "arrow.right.to.line")
                    }
                }
            } else {
                Text("Play a song to repeat part of it.")
                    .foregroundStyle(AppTheme.subtle)
            }
        }
    }

    private func boundarySection(_ range: ClosedRange<Double>) -> some View {
        Section {
            BoundaryRow(title: "Start", value: range.lowerBound) { delta in
                apply(SectionRepeat.nudging(range, startBy: delta, duration: player.duration))
            } setHere: {
                player.setRepeatSectionStart(at: player.precisePosition)
            }
            BoundaryRow(title: "End", value: range.upperBound) { delta in
                apply(SectionRepeat.nudging(range, endBy: delta, duration: player.duration))
            } setHere: {
                player.setRepeatSectionEnd(at: player.precisePosition)
            }
            LabeledContent("Length", value: Self.precise(range.upperBound - range.lowerBound))
        } header: {
            Text("Boundaries")
        } footer: {
            Text("Sections are at least one second long. Downloaded songs loop sample-accurately; streams loop with an exact seek.")
        }
    }

    private var savedSection: some View {
        Section {
            ForEach(player.savedRepeatSections.sections) { section in
                Button {
                    Haptics.selection()
                    player.applySavedRepeatSection(section)
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(section.name)
                                .foregroundStyle(AppTheme.primaryText)
                            Text(verbatim: "\(Self.precise(section.start)) – \(Self.precise(section.end))")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(AppTheme.subtle)
                        }
                        Spacer()
                        if section.id == player.activeSavedSectionId {
                            Image(systemName: "checkmark")
                                .foregroundStyle(AppTheme.textAccent)
                                .accessibilityLabel("Selected")
                        }
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        player.deleteSavedRepeatSection(section.id)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                }
            }
            if range != nil {
                Button {
                    sectionName = player.savedRepeatSections.sections.first { $0.id == player.activeSavedSectionId }?.name ?? ""
                    showingSave = true
                } label: {
                    Label(player.activeSavedSectionId == nil ? "Save Section…" : "Save Changes…", systemImage: "bookmark")
                }
            }
        } header: {
            if range != nil || !player.savedRepeatSections.sections.isEmpty { Text("Saved Sections") }
        }
    }

    private func apply(_ range: ClosedRange<Double>) {
        player.setRepeatSection(range, enabled: player.repeatSectionEnabled)
    }

    static func precise(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let minutes = Int(clamped) / 60
        return String(format: "%d:%04.1f", minutes, clamped - Double(minutes * 60))
    }
}

private struct BoundaryRow: View {
    let title: LocalizedStringKey
    let value: Double
    let nudge: (Double) -> Void
    let setHere: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            HStack {
                Text(title)
                Spacer()
                Text(SectionRepeatSheet.precise(value))
                    .font(.body.monospacedDigit())
                    .foregroundStyle(AppTheme.textAccent)
            }
            HStack(spacing: AppSpacing.xs) {
                ForEach([-1.0, -0.1, 0.1, 1.0], id: \.self) { delta in
                    Button {
                        Haptics.selection()
                        nudge(delta)
                    } label: {
                        Text(verbatim: String(format: "%+.1f", delta))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel(Text(delta < 0 ? "Earlier by \(abs(delta), specifier: "%.1f") seconds" : "Later by \(delta, specifier: "%.1f") seconds"))
                }
                Button {
                    Haptics.selection()
                    setHere()
                } label: {
                    Image(systemName: "scope")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Set to current position")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct SectionWaveform: View {
    let waveform: [Float]?
    let duration: Double
    let section: ClosedRange<Double>?
    let enabled: Bool
    let position: Double

    var body: some View {
        Canvas { context, size in
            guard duration > 0 else { return }
            if let section {
                let x0 = CGFloat(section.lowerBound / duration) * size.width
                let x1 = CGFloat(section.upperBound / duration) * size.width
                context.fill(
                    Path(roundedRect: CGRect(x: x0, y: 0, width: max(2, x1 - x0), height: size.height), cornerRadius: 3),
                    with: .color(AppTheme.accent.opacity(enabled ? 0.28 : 0.14))
                )
            }
            if let waveform, !waveform.isEmpty {
                let bars = min(waveform.count, max(24, Int(size.width / 3)))
                let width = size.width / CGFloat(bars)
                for i in 0..<bars {
                    let lo = i * waveform.count / bars
                    let hi = max(lo + 1, (i + 1) * waveform.count / bars)
                    let level = CGFloat(waveform[lo..<min(hi, waveform.count)].max() ?? 0)
                    let height = max(1, level * size.height * 0.92)
                    let time = (Double(i) + 0.5) / Double(bars) * duration
                    let inside = section.map { $0.contains(time) } ?? false
                    context.fill(
                        Path(CGRect(x: CGFloat(i) * width + width * 0.2, y: (size.height - height) / 2, width: width * 0.6, height: height)),
                        with: .color(inside ? AppTheme.accent : Color.primary.opacity(0.45))
                    )
                }
            } else {
                context.fill(
                    Path(CGRect(x: 0, y: size.height / 2 - 0.5, width: size.width, height: 1)),
                    with: .color(Color.primary.opacity(0.3))
                )
            }
            let x = CGFloat(min(max(position / duration, 0), 1)) * size.width
            context.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(Color.primary))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Song timeline"))
        .accessibilityValue(section.map {
            Text("Section from \(SectionRepeatSheet.precise($0.lowerBound)) to \(SectionRepeatSheet.precise($0.upperBound))")
        } ?? Text("No section"))
    }
}
