import OpenTuneCore
import SwiftUI

struct GeneratePlaylistView: View {
    @EnvironmentObject private var library: Library
    @PlayerHandle private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openRoute) private var openRoute
    @StateObject private var previews = PreviewCoordinator()
    @FocusState private var promptFocused: Bool

    var onUse: ((GeneratedPlaylist) -> Void)?

    @State private var prompt = ""
    @State private var genres: [String] = []
    @State private var moods: [String] = []
    @State private var languages: [String] = []
    @State private var eras: [String] = []
    @State private var activity: String?
    @State private var scope: PlaylistGenerationRequest.Scope = .newMusic
    @State private var length: PlaylistGenerationRequest.Length = .automatic
    @State private var trackLength: PlaylistGenerationRequest.TrackLength = .any
    @State private var allowExplicit = true

    @State private var generating = false
    @State private var generationTask: Task<Void, Never>?
    @State private var result: GeneratedPlaylist?
    @State private var title = ""
    @State private var errorMessage: String?

    init(onUse: ((GeneratedPlaylist) -> Void)? = nil) {
        self.onUse = onUse
    }

    private static let genreOptions = [
        "Pop", "Hip-Hop", "R&B", "Rock", "Indie", "Alternative", "Electronic", "Dance", "House", "Latin", "Reggaeton",
        "K-Pop", "Country", "Jazz", "Classical", "Metal", "Punk", "Folk", "Soul", "Funk", "Afrobeats", "Lo-fi",
        "Blues", "Reggae", "Soundtrack",
    ]
    private static let moodOptions = [
        "Chill", "Happy", "Sad", "Energetic", "Romantic", "Dreamy", "Dark", "Uplifting", "Nostalgic", "Peaceful", "Intense",
    ]
    private static let languageOptions = [
        "English", "Spanish", "Portuguese", "French", "German", "Italian", "Korean", "Japanese", "Mandarin",
        "Hindi", "Arabic", "Turkish", "Russian", "Instrumental",
    ]
    private static let eraOptions = ["1960s", "1970s", "1980s", "1990s", "2000s", "2010s", "2020s"]
    private static let activityOptions = [
        "Workout", "Running", "Focus", "Study", "Party", "Driving", "Commute", "Cooking", "Gaming", "Sleep",
    ]

    private var request: PlaylistGenerationRequest {
        PlaylistGenerationRequest(
            prompt: prompt, genres: genres, moods: moods, languages: languages, eras: eras, activity: activity,
            scope: scope, length: length, trackLength: trackLength, allowExplicit: allowExplicit
        )
    }

    private var activeFilterCount: Int {
        genres.count + moods.count + languages.count + eras.count + (activity == nil ? 0 : 1)
            + (scope == .newMusic ? 0 : 1) + (length == .automatic ? 0 : 1) + (trackLength == .any ? 0 : 1) + (allowExplicit ? 0 : 1)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.lg) {
                    header
                    promptCard
                    filtersCard
                    generateButton
                    if let result {
                        resultCard(result)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
                .padding(.horizontal, AppSpacing.md)
                .padding(.vertical, AppSpacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
            .background { GenerateBackdrop().ignoresSafeArea() }
            .navigationTitle("Generate Playlist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close")
                }
                if activeFilterCount > 0 || !prompt.isEmpty {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Reset") { reset() }
                    }
                }
            }
            .alert("Couldn't Save Playlist", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
            .onDisappear { generationTask?.cancel() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            IntelligenceSymbol(size: 34)
            Text("What do you want to hear?")
                .font(.title2.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
            Text("Describe the playlist, narrow it with filters, and OpenTune builds it from real songs in the catalogue and your library.")
                .font(.subheadline)
                .foregroundStyle(AppTheme.subtle)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, AppSpacing.xs)
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.xs) {
            TextField("Rainy Sunday morning, soft vocals, a little jazz…", text: $prompt, axis: .vertical)
                .lineLimit(3...6)
                .textFieldStyle(.plain)
                .focused($promptFocused)
                .accessibilityIdentifier("generate-playlist-prompt")
            if !prompt.isEmpty {
                HStack {
                    Spacer()
                    Button("Clear") { prompt = "" }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                }
            }
        }
        .padding(AppSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .intelligenceCard()
    }

    private var filtersCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Filters")
                    .font(.headline)
                    .foregroundStyle(AppTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if activeFilterCount > 0 {
                    Text("\(activeFilterCount) active")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                }
            }
            .padding(.bottom, AppSpacing.xs)

            multiPicker("Genre", systemImage: "guitars", options: Self.genreOptions, selection: $genres)
            rowDivider
            multiPicker("Mood", systemImage: "face.smiling", options: Self.moodOptions, selection: $moods)
            rowDivider
            multiPicker("Language", systemImage: "globe", options: Self.languageOptions, selection: $languages)
            rowDivider
            multiPicker("Era", systemImage: "calendar", options: Self.eraOptions, selection: $eras)
            rowDivider
            filterRow("Activity", systemImage: "figure.run", value: activity ?? String(localized: "Any")) {
                Picker("Activity", selection: $activity) {
                    Text("Any").tag(String?.none)
                    ForEach(Self.activityOptions, id: \.self) { option in
                        Text(LocalizedStringKey(option)).tag(String?.some(option))
                    }
                }
            }
            rowDivider
            filterRow("Songs From", systemImage: "square.stack", value: scopeName(scope)) {
                Picker("Songs From", selection: $scope) {
                    ForEach(PlaylistGenerationRequest.Scope.allCases, id: \.self) { option in
                        Text(scopeName(option)).tag(option)
                    }
                }
            }
            rowDivider
            filterRow("Playlist Length", systemImage: "list.number", value: lengthName(length)) {
                Picker("Playlist Length", selection: $length) {
                    ForEach(PlaylistGenerationRequest.Length.allCases, id: \.self) { option in
                        Text(lengthName(option)).tag(option)
                    }
                }
            }
            rowDivider
            filterRow("Song Length", systemImage: "timer", value: trackLengthName(trackLength)) {
                Picker("Song Length", selection: $trackLength) {
                    ForEach(PlaylistGenerationRequest.TrackLength.allCases, id: \.self) { option in
                        Text(trackLengthName(option)).tag(option)
                    }
                }
            }
            rowDivider
            Toggle(isOn: $allowExplicit) {
                Label("Allow Explicit Songs", systemImage: "e.square")
                    .foregroundStyle(AppTheme.primaryText)
            }
            .tint(AppTheme.accent)
            .padding(.vertical, AppSpacing.xs)

            Text("Genre, mood and language steer the search. The catalogue doesn't label every song, so a few picks can fall outside them.")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .padding(.top, AppSpacing.xs)
        }
        .padding(AppSpacing.md)
        .intelligenceCard()
    }

    private var rowDivider: some View {
        Divider().opacity(0.5)
    }

    private func multiPicker(_ title: LocalizedStringKey, systemImage: String, options: [String], selection: Binding<[String]>) -> some View {
        let chosen = selection.wrappedValue
        let value: String
        switch chosen.count {
        case 0: value = String(localized: "Any")
        case 1, 2: value = chosen.joined(separator: ", ")
        default: value = "\(chosen.prefix(2).joined(separator: ", ")) +\(chosen.count - 2)"
        }
        return filterRow(title, systemImage: systemImage, value: value, isActive: !chosen.isEmpty) {
            ForEach(options, id: \.self) { option in
                Toggle(LocalizedStringKey(option), isOn: Binding(
                    get: { selection.wrappedValue.contains(option) },
                    set: { isOn in
                        if isOn {
                            if !selection.wrappedValue.contains(option) { selection.wrappedValue.append(option) }
                        } else {
                            selection.wrappedValue.removeAll { $0 == option }
                        }
                    }
                ))
            }
            if !chosen.isEmpty {
                Divider()
                Button("Clear", role: .destructive) { selection.wrappedValue.removeAll() }
            }
        }
        .menuActionDismissBehavior(.disabled)
    }

    private func filterRow<MenuContent: View>(
        _ title: LocalizedStringKey, systemImage: String, value: String, isActive: Bool? = nil,
        @ViewBuilder content: () -> MenuContent
    ) -> some View {
        Menu {
            content()
        } label: {
            HStack(spacing: AppSpacing.sm) {
                Image(systemName: systemImage)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .frame(width: 24)
                Text(title)
                    .foregroundStyle(AppTheme.primaryText)
                Spacer(minLength: AppSpacing.sm)
                Text(value)
                    .font(.subheadline)
                    .foregroundStyle(isActive ?? (value != String(localized: "Any")) ? AppTheme.textAccent : AppTheme.subtle)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(AppTheme.tertiaryText)
            }
            .padding(.vertical, AppSpacing.sm)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var generateButton: some View {
        Button {
            generate()
        } label: {
            HStack(spacing: AppSpacing.xs) {
                if generating {
                    ProgressView()
                        .tint(.white)
                } else {
                    Image(systemName: "apple.intelligence")
                }
                Text(generating ? "Generating…" : (result == nil ? "Generate Playlist" : "Generate Again"))
            }
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(AppTheme.intelligenceGradient.opacity(request.hasContent ? 1 : 0.4), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!request.hasContent || generating)
        .accessibilityIdentifier("generate-playlist-run")
    }

    private func resultCard(_ result: GeneratedPlaylist) -> some View {
        VStack(alignment: .leading, spacing: AppSpacing.md) {
            if result.songs.isEmpty {
                Label(result.note ?? String(localized: "No songs were found."), systemImage: "exclamationmark.circle")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
            } else {
                HStack(alignment: .top, spacing: AppSpacing.sm) {
                    MixCover(songs: result.songs, corner: AppRadius.md)
                        .frame(width: 72, height: 72)
                    VStack(alignment: .leading, spacing: 3) {
                        TextField("Playlist name", text: $title)
                            .font(.headline)
                            .foregroundStyle(AppTheme.primaryText)
                        if !result.summary.isEmpty {
                            Text(result.summary)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(3)
                        }
                        Text(countText(result.songs))
                            .font(.caption.weight(.medium).monospacedDigit())
                            .foregroundStyle(AppTheme.subtle)
                        if result.usedFoundationModels {
                            Label("Apple Intelligence", systemImage: "apple.intelligence")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.intelligenceGradient)
                        }
                    }
                }

                if let note = result.note {
                    Label(note, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                }

                HStack(spacing: AppSpacing.sm) {
                    Button {
                        save(result)
                    } label: {
                        Label(onUse == nil ? "Save Playlist" : "Use These Songs", systemImage: onUse == nil ? "plus" : "checkmark")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .liquidGlassButton(prominent: true, tint: AppTheme.accent)
                    .accessibilityIdentifier("generate-playlist-save")

                    Button {
                        Haptics.impact(.light)
                        player.play(result.songs)
                    } label: {
                        Label("Play", systemImage: "play.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 34)
                    }
                    .liquidGlassButton()
                }

                LazyVStack(spacing: AppSpacing.sm) {
                    ForEach(result.songs.indexed) { entry in
                        songRow(entry.song, index: entry.index)
                    }
                }
            }
        }
        .padding(AppSpacing.md)
        .intelligenceCard()
    }

    private func songRow(_ song: Song, index: Int) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: song.thumbnailUrl)
                .frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.body.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                SubtitleLine(text: song.artist, explicit: song.isExplicit == true)
            }
            Spacer(minLength: 0)
            PreviewButton(song: song, previews: previews)
            Button {
                Haptics.selection()
                withAnimation(.snappy(duration: 0.2)) { remove(song) }
            } label: {
                Image(systemName: "minus.circle")
                    .font(.title3)
                    .foregroundStyle(AppTheme.subtle)
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove \(song.title)")
        }
    }

    private func countText(_ songs: [Song]) -> String {
        let totalMs = songs.reduce(Int64(0)) { $0 + $1.durationMs }
        let count = songCount(songs.count)
        return totalMs > 0 ? "\(count) · \(formatTime(Double(totalMs) / 1000))" : count
    }

    private func scopeName(_ scope: PlaylistGenerationRequest.Scope) -> String {
        switch scope {
        case .newMusic: return String(localized: "New Music")
        case .library: return String(localized: "My Library")
        case .both: return String(localized: "Both")
        }
    }

    private func lengthName(_ length: PlaylistGenerationRequest.Length) -> String {
        switch length {
        case .automatic: return String(localized: "Automatic")
        case .short: return String(localized: "About 15 songs")
        case .medium: return String(localized: "About 30 songs")
        case .long: return String(localized: "About 50 songs")
        case .extended: return String(localized: "About 100 songs")
        }
    }

    private func trackLengthName(_ length: PlaylistGenerationRequest.TrackLength) -> String {
        switch length {
        case .any: return String(localized: "Any")
        case .short: return String(localized: "Under 3 min")
        case .standard: return String(localized: "2:30 – 5 min")
        case .long: return String(localized: "Over 5 min")
        }
    }

    private func generate() {
        guard request.hasContent, !generating else { return }
        promptFocused = false
        generating = true
        let request = self.request
        generationTask?.cancel()
        generationTask = Task {
            let generated = await PlaylistGenerator.generate(request, in: library.intelligenceStore)
            guard !Task.isCancelled else { return }
            generating = false
            title = generated.title
            withAnimation(.easeInOut(duration: 0.25)) { result = generated }
            Haptics.notification(generated.songs.isEmpty ? .warning : .success)
        }
    }

    private func remove(_ song: Song) {
        guard var current = result else { return }
        current.songs.removeAll { $0.videoId == song.videoId }
        if current.songs.count < PlaylistGenerator.minimumSongs, !current.songs.isEmpty {
            current.note = String(localized: "Fewer than \(PlaylistGenerator.minimumSongs) songs left. Generate again for a fuller playlist.")
        }
        result = current
    }

    private func reset() {
        prompt = ""
        genres = []
        moods = []
        languages = []
        eras = []
        activity = nil
        scope = .newMusic
        length = .automatic
        trackLength = .any
        allowExplicit = true
    }

    private func save(_ generated: GeneratedPlaylist) {
        guard !generated.songs.isEmpty else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var final = generated
        final.title = trimmed.isEmpty ? (generated.title.isEmpty ? "Generated Playlist" : generated.title) : trimmed
        if let onUse {
            onUse(final)
            Haptics.notification(.success)
            dismiss()
            return
        }
        var name = final.title
        var suffix = 2
        while library.playlists.contains(where: { $0.name == name }) {
            name = "\(final.title) (\(suffix))"
            suffix += 1
        }
        let id = library.createPlaylist(name, description: final.summary.isEmpty ? nil : final.summary, songs: final.songs)
        Haptics.notification(.success)
        dismiss()
        openRoute?(.playlist(id: id))
    }
}

private struct GenerateBackdrop: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @State private var drifting = false

    var body: some View {
        ZStack {
            AppTheme.background
            if !reduceTransparency {
                let colors = AppTheme.intelligenceColors
                let base = Color(.systemGroupedBackground)
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: [
                        [0, 0], [0.5, 0], [1, 0],
                        [0, 0.5], [drifting ? 0.62 : 0.38, drifting ? 0.42 : 0.58], [1, 0.5],
                        [0, 1], [0.5, 1], [1, 1],
                    ],
                    colors: [
                        colors[0], colors[1], colors[2],
                        base, colors[2], colors[3],
                        base, base, colors[3],
                    ]
                )
                .opacity(colorScheme == .dark ? 0.22 : 0.16)
            }
        }
        .onAppear {
            guard !reduceMotion, !ProcessInfo.processInfo.isLowPowerModeEnabled else { return }
            withAnimation(.easeInOut(duration: 9).repeatForever(autoreverses: true)) { drifting = true }
        }
    }
}
