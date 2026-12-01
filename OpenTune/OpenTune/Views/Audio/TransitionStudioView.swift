import OpenTuneCore
import SwiftUI

struct TransitionStudioView: View {
    @EnvironmentObject private var player: Player
    @ObservedObject private var store = TransitionStore.shared
    @ObservedObject private var analysis = AudioAnalysisCoordinator.shared
    @StateObject private var preview = TransitionPreviewPlayer()

    @State private var editsPair = false
    @State private var showingSavePreset = false
    @State private var presetName = ""

    private var outgoing: Song? { player.current }
    private var incoming: Song? { player.nextTransitionSong }

    private var pairOverride: TransitionProfile? {
        guard let outgoing, let incoming else { return nil }
        return store.override(outgoing: outgoing.videoId, incoming: incoming.videoId)
    }

    private var editingPair: Bool { editsPair && outgoing != nil && incoming != nil }

    private var profile: TransitionProfile {
        editingPair ? (pairOverride ?? player.transitionProfile) : player.transitionProfile
    }

    private func update(_ change: (inout TransitionProfile) -> Void) {
        var edited = profile
        change(&edited)
        edited = edited.clamped()
        if editingPair, let outgoing, let incoming {
            store.setOverride(edited, outgoing: outgoing.videoId, incoming: incoming.videoId)
            player.transitionLibraryDidChange()
        } else {
            player.transitionProfile = edited
        }
    }

    private func binding<Value>(_ keyPath: WritableKeyPath<TransitionProfile, Value>) -> Binding<Value> {
        Binding(get: { profile[keyPath: keyPath] }, set: { value in update { $0[keyPath: keyPath] = value } })
    }

    private var outgoingAnalysis: TrackAudioAnalysis? { outgoing.flatMap { analysis.analyses[$0.videoId] } }
    private var incomingAnalysis: TrackAudioAnalysis? { incoming.flatMap { analysis.analyses[$0.videoId] } }

    private var outgoingDuration: Double {
        outgoingAnalysis?.durationSeconds ?? (player.duration > 0 ? player.duration : outgoing.map { Double($0.durationMs) / 1000 } ?? 0)
    }

    private var incomingDuration: Double {
        incomingAnalysis?.durationSeconds ?? incoming.map { Double($0.durationMs) / 1000 } ?? 0
    }

    private var plan: TransitionPlan? {
        guard outgoing != nil, outgoingDuration > 0 else {
            return TransitionPlanner.plan(profile: profile, outgoing: .init(duration: 240), incoming: .init(duration: 240))
        }
        return TransitionPlanner.plan(
            profile: profile,
            outgoing: .init(duration: outgoingDuration, analysis: outgoingAnalysis),
            incoming: .init(duration: incomingDuration > 0 ? incomingDuration : 240, analysis: incomingAnalysis)
        )
    }

    private var previewURLs: (URL, URL)? {
        guard let outgoing, let incoming, let a = player.localURL(for: outgoing), let b = player.localURL(for: incoming) else { return nil }
        return (a, b)
    }

    var body: some View {
        Form {
            timelineSection
            if outgoing != nil, incoming != nil { pairSection }
            presetSection
            crossfadeSection
            pointsSection
            shapeSection
            behaviourSection
            Section {
                NavigationLink(value: AudioDestination.transitionOverrides) {
                    LabeledContent("Saved Song Transitions", value: "\(store.library.overrides.count)")
                }
                Button(role: .destructive) {
                    Haptics.impact(.light)
                    update { $0 = .standard }
                } label: {
                    Label("Reset to Defaults", systemImage: "arrow.counterclockwise")
                }
                .disabled(profile == .standard)
            } footer: {
                Text("Downloaded songs are mixed sample-accurately inside the audio engine. Streams and mixed pairs fade between two players, with volume updated 25 times a second. Songs with different sample rates fall back to the two-player fade.")
            }
        }
        .navigationTitle("Transition Studio")
        .navigationBarTitleDisplayMode(.inline)
        .task { await store.loadIfNeeded() }
        .task(id: "\(outgoing?.videoId ?? "")|\(incoming?.videoId ?? "")") {
            if let outgoing { _ = await analysis.lookup(outgoing.videoId) }
            if let incoming { _ = await analysis.lookup(incoming.videoId) }
            editsPair = pairOverride != nil
        }
        .onDisappear { preview.stop() }
        .alert("Save Transition Preset", isPresented: $showingSavePreset) {
            TextField("Preset name", text: $presetName)
            Button("Save") { store.savePreset(name: presetName, profile: profile) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var timelineSection: some View {
        Section {
            if let plan {
                TransitionTimeline(
                    plan: plan,
                    outgoing: outgoingAnalysis,
                    incoming: incomingAnalysis,
                    outgoingTitle: outgoing?.title ?? String(localized: "Current song"),
                    incomingTitle: incoming?.title ?? String(localized: "Next song")
                ) { delta in
                    update { $0.overlapSeconds = min($0.crossfadeDuration, max(0, $0.overlapSeconds + delta)) }
                }
                .listRowInsets(EdgeInsets(top: AppSpacing.sm, leading: AppSpacing.md, bottom: AppSpacing.xs, trailing: AppSpacing.md))
                ForEach(plan.adjustments, id: \.self) { adjustment in
                    Label(adjustment.title, systemImage: "wand.and.stars")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            } else {
                Label(profile.gapless ? "Songs play back to back with no gap." : "Songs play one after another.", systemImage: "arrow.right")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            }
            waveformNote
            if profile.crossfades {
                previewRow
            }
        } header: {
            Text("Timeline")
        }
    }

    @ViewBuilder
    private var waveformNote: some View {
        if let outgoing {
            let missing = [outgoing, incoming].compactMap { $0 }.filter { analysis.analyses[$0.videoId] == nil }
            let local = missing.filter { player.localURL(for: $0) != nil }
            if !missing.isEmpty {
                if local.count < missing.count {
                    Text("No waveform for streamed songs: only downloaded or imported audio is analysed, and nothing is downloaded just for analysis.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
                if !local.isEmpty {
                    let busy = local.contains { analysis.status[$0.videoId] == .analyzing }
                    Button {
                        for song in local {
                            guard let url = player.localURL(for: song) else { continue }
                            analysis.requestNow(.init(videoId: song.videoId, url: url, albumKey: AudioAnalysisCoordinator.albumKey(for: song)))
                        }
                    } label: {
                        Label(busy ? "Analysing…" : "Analyse Waveform, Tempo and Beats", systemImage: "waveform.badge.magnifyingglass")
                    }
                    .disabled(busy)
                    ForEach(local, id: \.videoId) { song in
                        if case let .unavailable(reason) = analysis.status[song.videoId] {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                        }
                    }
                }
            } else if let tempo = outgoingAnalysis?.tempoBPM {
                let next = incomingAnalysis?.tempoBPM.map { String(format: " → %.0f BPM", $0) } ?? ""
                Text(String(format: "%.0f BPM", tempo) + next)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(AppTheme.subtle)
            }
        } else {
            Text("Play a song to see its transition into the next one. The diagram shows the fade shape only.")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
        }
    }

    @ViewBuilder
    private var previewRow: some View {
        if let urls = previewURLs, let plan {
            Button {
                if preview.isPlaying || preview.isPreparing {
                    preview.stop()
                } else {
                    preview.play(outgoing: urls.0, incoming: urls.1, plan: plan, player: player)
                }
            } label: {
                Label(
                    preview.isPlaying ? "Stop Preview" : (preview.isPreparing ? "Preparing…" : "Preview Transition"),
                    systemImage: preview.isPlaying ? "stop.fill" : "play.fill"
                )
            }
            if let message = preview.message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        } else {
            Text("Preview needs the current and the next song downloaded: it plays the real mix of the two files.")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
        }
    }

    private var pairSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { editingPair },
                set: { enabled in
                    guard let outgoing, let incoming else { return }
                    editsPair = enabled
                    store.setOverride(enabled ? (pairOverride ?? player.transitionProfile) : nil, outgoing: outgoing.videoId, incoming: incoming.videoId)
                    player.transitionLibraryDidChange()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Transition for These Songs")
                    Text(verbatim: "\(outgoing?.title ?? "") → \(incoming?.title ?? "")")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .lineLimit(1)
                }
            }
            .tint(AppTheme.accent)
            .disabled(!store.isLoaded)
        } footer: {
            Text(editingPair
                ? "Changes below are saved for this pair only and used whenever these two songs play in this order."
                : "Changes below apply to every transition.")
        }
    }

    private var presetSection: some View {
        Section("Presets") {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppSpacing.xs) {
                    ForEach(store.library.allPresets) { preset in
                        let selected = preset.profile == profile
                        Button {
                            Haptics.selection()
                            update { $0 = preset.profile }
                        } label: {
                            Text(preset.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selected ? Color(.systemBackground) : AppTheme.primaryText)
                                .padding(.horizontal, AppSpacing.sm)
                                .padding(.vertical, AppSpacing.xs)
                                .background(
                                    selected ? AnyShapeStyle(Color.primary) : AnyShapeStyle(AppTheme.elevatedSurface.opacity(0.7)),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .contextMenu {
                            if !preset.isBuiltIn {
                                Button(role: .destructive) {
                                    store.deletePreset(preset.id)
                                } label: {
                                    Label("Delete Preset", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            Button {
                presetName = ""
                showingSavePreset = true
            } label: {
                Label("Save as Preset…", systemImage: "plus.circle")
            }
            .disabled(!store.isLoaded)
        }
    }

    private var crossfadeSection: some View {
        Section {
            TransitionSlider(
                title: "Crossfade",
                value: Binding(
                    get: { profile.crossfadeDuration },
                    set: { value in
                        update { profile in
                            let follows = profile.overlapSeconds >= profile.crossfadeDuration
                            let ratio = profile.crossfadeDuration > 0 ? profile.overlapSeconds / profile.crossfadeDuration : 1
                            profile.crossfadeDuration = value
                            profile.overlapSeconds = follows ? value : value * ratio
                        }
                    }
                ),
                range: TransitionProfile.durationRange,
                step: 0.5
            ) { $0 == 0 ? String(localized: "Off") : String(format: "%.1f s", $0) }
            if profile.crossfades {
                TransitionSlider(title: "Overlap", value: binding(\.overlapSeconds), range: 0...profile.crossfadeDuration, step: 0.5) {
                    String(format: "%.1f s", $0)
                }
                TransitionSlider(title: "Transition Volume", value: binding(\.transitionVolume), range: TransitionProfile.volumeRange, step: 0.05) {
                    "\(Int(($0 * 100).rounded()))%"
                }
            }
        } header: {
            Text("Crossfade")
        } footer: {
            if profile.crossfades {
                Text("Crossfade is how long each song fades. Overlap is how long both are audible together; less overlap lets the first song fade further before the next one enters. Transition volume dips the mix while both play.")
            }
        }
    }

    @ViewBuilder
    private var pointsSection: some View {
        if profile.crossfades {
            Section {
                TransitionSlider(title: "End Point", value: binding(\.outgoingEndOffset), range: TransitionProfile.offsetRange, step: 0.5) {
                    $0 == 0 ? String(localized: "End of song") : String(format: String(localized: "%.1f s before the end"), $0)
                }
                TransitionSlider(title: "Start Point", value: binding(\.incomingStartOffset), range: TransitionProfile.offsetRange, step: 0.5) {
                    $0 == 0 ? String(localized: "Start of song") : String(format: String(localized: "%.1f s in"), $0)
                }
            } header: {
                Text("Transition Points")
            } footer: {
                Text("The end point is where the current song finishes fading out; the start point is where the next song begins.")
            }
        }
    }

    @ViewBuilder
    private var shapeSection: some View {
        if profile.crossfades {
            Section("Fade Curves") {
                Picker("Fade Out", selection: binding(\.fadeOutCurve)) {
                    ForEach(CrossfadeCurve.allCases) { Text($0.title).tag($0) }
                }
                Picker("Fade In", selection: binding(\.fadeInCurve)) {
                    ForEach(CrossfadeCurve.allCases) { Text($0.title).tag($0) }
                }
            }
        }
    }

    private var behaviourSection: some View {
        Section {
            Toggle(isOn: binding(\.gapless)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Gapless Playback")
                    Text("Joins downloaded and imported songs without a gap when crossfade is off.")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }
            }
            .tint(AppTheme.accent)
            if profile.crossfades {
                Toggle(isOn: binding(\.automatic)) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatic Transitions")
                        Text("Uses analysis of downloaded songs to skip silence, shorten fades over quiet endings and start the mix on a beat.")
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                .tint(AppTheme.accent)
            }
        } footer: {
            Text("Section Repeat pauses transitions while a section is looping, and Sing keeps songs from being joined while separated stems are playing.")
        }
    }
}

struct TransitionStudioSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RoutedStack {
            TransitionStudioView()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
        }
    }
}

private struct TransitionSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let text: (Double) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value))
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.subtle)
            }
            Slider(value: $value, in: range.upperBound > range.lowerBound ? range : range.lowerBound...(range.lowerBound + 1), step: step)
                .tint(AppTheme.accent)
                .disabled(range.upperBound <= range.lowerBound)
                .accessibilityLabel(Text(title))
                .accessibilityValue(text(value))
        }
    }
}

struct TransitionTimeline: View {
    let plan: TransitionPlan
    let outgoing: TrackAudioAnalysis?
    let incoming: TrackAudioAnalysis?
    let outgoingTitle: String
    let incomingTitle: String
    var adjustOverlap: ((Double) -> Void)?

    @State private var dragStart: Double?
    @State private var width: CGFloat = 320
    private static let bars = 72

    private var lead: Double { max(3, plan.fadeDuration * 0.5) }
    private var span: Double { plan.totalDuration + 2 * lead }

    var body: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xxs) {
            lane(title: outgoingTitle, isOutgoing: true)
            lane(title: incomingTitle, isOutgoing: false)
            HStack {
                Text(String(format: String(localized: "%.1f s fade"), plan.fadeDuration))
                Spacer()
                Text(String(format: String(localized: "%.1f s overlap"), plan.overlap))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(AppTheme.subtle)
        }
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = max($0, 1) }
        .gesture(
            DragGesture(minimumDistance: 6)
                .onChanged { value in
                    guard let adjustOverlap else { return }
                    let seconds = Double(-value.translation.width / width) * span
                    let snapped = (seconds * 2).rounded() / 2
                    let previous = dragStart ?? 0
                    if snapped != previous {
                        adjustOverlap(snapped - previous)
                        dragStart = snapped
                    }
                }
                .onEnded { _ in dragStart = nil }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Transition timeline"))
        .accessibilityValue(Text(String(
            format: String(localized: "%@ fades out over %.1f seconds while %@ fades in, overlapping for %.1f seconds"),
            outgoingTitle, plan.fadeDuration, incomingTitle, plan.overlap
        )))
        .accessibilityAdjustableAction { direction in
            adjustOverlap?(direction == .increment ? 0.5 : -0.5)
        }
    }

    private func lane(title: String, isOutgoing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(1)
            Canvas { context, size in
                let analysis = isOutgoing ? outgoing : incoming
                let count = Self.bars
                let barWidth = size.width / CGFloat(count)
                let overlapStart = CGFloat((lead + plan.incomingEntryDelay) / span) * size.width
                let overlapEnd = CGFloat((lead + plan.fadeDuration) / span) * size.width
                context.fill(
                    Path(CGRect(x: overlapStart, y: 0, width: max(1, overlapEnd - overlapStart), height: size.height)),
                    with: .color(AppTheme.accent.opacity(0.12))
                )
                var envelope = Path()
                envelope.move(to: CGPoint(x: 0, y: size.height))
                for i in 0..<count {
                    let time = (Double(i) + 0.5) / Double(count) * span - lead
                    let gain = isOutgoing ? plan.outgoingGain(at: time) : plan.incomingGain(at: time)
                    let x = (CGFloat(i) + 0.5) * barWidth
                    envelope.addLine(to: CGPoint(x: x, y: size.height * (1 - CGFloat(gain) * 0.94)))
                    guard let analysis, gain > 0 else { continue }
                    let position = isOutgoing ? plan.outgoingFadeStart + time : plan.incomingStart + time - plan.incomingEntryDelay
                    guard position >= 0, position <= analysis.durationSeconds else { continue }
                    let level = CGFloat(analysis.level(at: position)) * CGFloat(gain)
                    let height = max(1, level * size.height * 0.94)
                    context.fill(
                        Path(roundedRect: CGRect(x: x - barWidth * 0.3, y: (size.height - height) / 2, width: barWidth * 0.6, height: height), cornerRadius: 1),
                        with: .color(isOutgoing ? Color.primary.opacity(0.75) : AppTheme.accent)
                    )
                }
                if analysis == nil {
                    envelope.addLine(to: CGPoint(x: size.width, y: size.height))
                    envelope.closeSubpath()
                    context.fill(envelope, with: .color((isOutgoing ? Color.primary : AppTheme.accent).opacity(0.22)))
                } else if let analysis, analysis.tempoBPM != nil {
                    for beat in analysis.beatTimes {
                        let time = isOutgoing ? beat - plan.outgoingFadeStart : beat - plan.incomingStart + plan.incomingEntryDelay
                        guard time >= -lead, time <= span - lead else { continue }
                        let x = CGFloat((time + lead) / span) * size.width
                        context.fill(Path(CGRect(x: x, y: size.height - 3, width: 1, height: 3)), with: .color(AppTheme.subtle.opacity(0.7)))
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 44)
            .background(AppTheme.elevatedSurface.opacity(0.5), in: RoundedRectangle(cornerRadius: AppRadius.sm, style: .continuous))
        }
    }
}

struct TransitionOverridesView: View {
    @EnvironmentObject private var player: Player
    @EnvironmentObject private var library: Library
    @ObservedObject private var store = TransitionStore.shared

    @State private var titles: [String: String] = [:]

    private var keys: [String] { store.library.overrides.keys.sorted() }

    var body: some View {
        List {
            if keys.isEmpty {
                Text("No saved song transitions. Turn on “Custom Transition for These Songs” in Transition Studio while two songs are queued one after the other.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            }
            ForEach(keys, id: \.self) { key in
                if let profile = store.library.overrides[key] {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: title(for: key))
                            .lineLimit(2)
                        Text(profile.crossfades
                            ? String(format: String(localized: "%.1f s crossfade · %.1f s overlap"), profile.crossfadeDuration, profile.overlapSeconds)
                            : (profile.gapless ? String(localized: "Gapless") : String(localized: "No crossfade")))
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                    }
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            store.removeOverride(key: key)
                            player.transitionLibraryDidChange()
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .navigationTitle("Song Transitions")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await store.loadIfNeeded()
            titles = Dictionary(
                (player.queue + library.allLibrarySongs).map { ($0.videoId, $0.title) }, uniquingKeysWith: { first, _ in first }
            )
        }
    }

    private func title(for key: String) -> String {
        let ids = key.split(separator: ">", maxSplits: 1).map(String.init)
        guard ids.count == 2 else { return key }
        return "\(titles[ids[0]] ?? ids[0]) → \(titles[ids[1]] ?? ids[1])"
    }
}
