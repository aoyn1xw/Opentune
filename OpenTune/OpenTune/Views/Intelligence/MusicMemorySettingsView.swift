import Charts
import OpenTuneCore
import SwiftUI

struct MusicMemorySettingsView: View {
    @ObservedObject private var manager = MusicMemoryManager.shared
    @EnvironmentObject private var library: Library
    @State private var confirmingReset = false
    @State private var confirmingDelete = false
    @State private var derived = Derived()

    private struct Derived {
        var artists: [(key: String, name: String, affinity: Double)] = []
        var genres: [(key: String, name: String, affinity: Double)] = []
        var completed: [TrackMemory] = []
        var skipped: [TrackMemory] = []
        var repeated: [TrackMemory] = []
        var rated: [TrackMemory] = []
        var playlists: [(id: String, name: String, plays: Int)] = []
    }

    private var memory: MusicMemorySnapshot { manager.snapshot }

    private var enabled: Binding<Bool> {
        Binding(get: { manager.snapshot.isEnabled }, set: { manager.setEnabled($0) })
    }

    var body: some View {
        Form {
            Section {
                Toggle("Music Memory", isOn: enabled)
            } footer: {
                Text("OpenTune remembers what you play, finish, skip and like so DJ, Intelligent Shuffle, Mood Stations, Rediscover and Intelligent Downloads fit your taste. Music Memory stays on this device: OpenTune has no account and nothing is synced or uploaded.")
            }

            if !memory.isEnabled {
                Section {
                    Label("Music Memory is off. Nothing new is remembered, and recommendations are not personalized.", systemImage: "pause.circle")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            } else if !manager.isLoaded {
                Section {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                }
            } else if memory.isEmpty {
                Section {
                    Label("Nothing remembered yet. Play some music and it will appear here.", systemImage: "music.note")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                }
            } else {
                overviewSection
                hourlySection
                artistsSection
                genresSection
                tracksSection(title: "Most Completed", tracks: derived.completed) { track in
                    "Played through \(track.completions) \(track.completions == 1 ? "time" : "times")"
                }
                tracksSection(title: "Most Skipped", tracks: derived.skipped) { track in
                    "Skipped \(track.skips) \(track.skips == 1 ? "time" : "times")"
                }
                tracksSection(title: "Played on Repeat", tracks: derived.repeated) { track in
                    "Replayed within a day and a half \(track.repeats) \(track.repeats == 1 ? "time" : "times")"
                }
                feedbackSection
                playlistsSection
            }

            Section {
                Button("Reset Music Memory") { confirmingReset = true }
                    .disabled(memory.isEmpty)
                Button("Delete Music Memory", role: .destructive) { confirmingDelete = true }
            } footer: {
                Text("Reset erases everything learned so far and keeps learning from now on. Delete erases everything and turns Music Memory off.")
            }
        }
        .navigationTitle("Music Memory")
        .navigationBarTitleDisplayMode(.inline)
        .onReceive(manager.$snapshot) { derive(from: $0) }
        .onChange(of: library.playlists.count) { derived.playlists = playlistPlays(in: memory) }
        .confirmationDialog("Reset Music Memory?", isPresented: $confirmingReset, titleVisibility: .visible) {
            Button("Reset", role: .destructive) { manager.reset() }
        } message: {
            Text("Everything OpenTune learned from your listening is erased from this device. Your library and history are not changed.")
        }
        .confirmationDialog("Delete Music Memory?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete and Turn Off", role: .destructive) { manager.deleteAll() }
        } message: {
            Text("Everything OpenTune learned is erased and Music Memory is turned off. Your library and history are not changed.")
        }
    }

    private var overviewSection: some View {
        Section("Overview") {
            LabeledContent("Songs remembered", value: memory.tracks.count.formatted())
            LabeledContent("Plays", value: memory.totalPlays.formatted())
            LabeledContent("Played through", value: memory.totalCompletions.formatted())
            LabeledContent("Skips", value: memory.totalSkips.formatted())
            if memory.livePlays > 0 {
                LabeledContent("New songs among recent plays", value: memory.discoveryRate.formatted(.percent.precision(.fractionLength(0))))
                LabeledContent("Played shuffled", value: (Double(memory.shuffledPlays) / Double(memory.livePlays)).formatted(.percent.precision(.fractionLength(0))))
            }
            if memory.seededRecords > 0 {
                LabeledContent("Imported from existing history", value: memory.seededRecords.formatted())
            }
            if memory.updatedAt > .distantPast {
                LabeledContent("Last updated", value: memory.updatedAt.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    @ViewBuilder
    private var hourlySection: some View {
        if memory.hourlyPlays.contains(where: { $0 > 0 }) {
            Section {
                Chart(Array(memory.hourlyPlays.enumerated()), id: \.offset) { hour, plays in
                    BarMark(x: .value("Hour", hour), y: .value("Plays", plays), width: .ratio(0.7))
                        .foregroundStyle(AppTheme.accent)
                        .cornerRadius(2)
                }
                .chartXAxis {
                    AxisMarks(values: [0, 6, 12, 18]) { value in
                        AxisValueLabel {
                            if let hour = value.as(Int.self) { Text(Self.hourLabel(hour)) }
                        }
                    }
                }
                .chartYAxis(.hidden)
                .frame(height: 110)
                .padding(.vertical, AppSpacing.xxs)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Listening by hour")
                .accessibilityValue(memory.peakHour.map { "Most plays around \(Self.hourLabel($0))" } ?? "")
            } header: {
                Text("Listening by Hour")
            } footer: {
                if let peak = memory.peakHour {
                    Text("You listen most around \(Self.hourLabel(peak)).")
                }
            }
        }
    }

    @ViewBuilder
    private var artistsSection: some View {
        let artists = derived.artists
        if !artists.isEmpty {
            Section("Preferred Artists") {
                ForEach(artists, id: \.key) { artist in
                    AffinityRow(name: artist.name, affinity: artist.affinity) { manager.forgetArtist(artist.key) }
                }
            }
        }
    }

    @ViewBuilder
    private var genresSection: some View {
        let genres = derived.genres
        if !genres.isEmpty {
            Section("Preferred Genres") {
                ForEach(genres, id: \.key) { genre in
                    AffinityRow(name: genre.name, affinity: genre.affinity) { manager.forgetGenre(genre.key) }
                }
            }
        }
    }

    @ViewBuilder
    private func tracksSection(title: LocalizedStringKey, tracks: [TrackMemory], detail: @escaping (TrackMemory) -> String) -> some View {
        if !tracks.isEmpty {
            Section(title) {
                ForEach(tracks, id: \.song.videoId) { track in
                    MemoryTrackRow(song: track.song, detail: detail(track)) { manager.forgetTrack(track.song.videoId) }
                }
            }
        }
    }

    @ViewBuilder
    private var feedbackSection: some View {
        let rated = derived.rated
        if !rated.isEmpty {
            Section("Your Feedback") {
                ForEach(rated, id: \.song.videoId) { track in
                    MemoryTrackRow(song: track.song, detail: track.feedback > 0 ? "More like this" : "Less like this") {
                        manager.setFeedback(0, for: track.song)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var playlistsSection: some View {
        let ranked = derived.playlists
        if !ranked.isEmpty {
            Section("Playlists You Play Most") {
                ForEach(ranked, id: \.id) { entry in
                    LabeledContent(entry.name, value: "\(entry.plays.formatted()) plays")
                }
            }
        }
    }

    private func derive(from memory: MusicMemorySnapshot) {
        derived = Derived(
            artists: memory.rankedArtists(limit: 8),
            genres: memory.rankedGenres(limit: 6),
            completed: memory.mostCompleted(limit: 5),
            skipped: memory.mostSkipped(limit: 5),
            repeated: Array(memory.mostRepeated.prefix(5)),
            rated: Array(memory.tracks.values.filter { $0.feedback != 0 }.sorted { $0.song.title < $1.song.title }.prefix(20)),
            playlists: playlistPlays(in: memory)
        )
    }

    private func playlistPlays(in memory: MusicMemorySnapshot) -> [(id: String, name: String, plays: Int)] {
        let tracks = memory.tracks
        return library.playlists
            .map { playlist in
                (id: playlist.id, name: playlist.name, plays: playlist.songs.reduce(0) { $0 + (tracks[$1.videoId]?.plays ?? 0) })
            }
            .filter { $0.plays > 0 }
            .sorted { $0.plays > $1.plays }
            .prefix(3)
            .map { $0 }
    }

    private static func hourLabel(_ hour: Int) -> String {
        var components = DateComponents()
        components.hour = hour
        guard let date = Calendar.current.date(from: components) else { return "\(hour)" }
        return date.formatted(.dateTime.hour())
    }
}

private struct AffinityRow: View {
    let name: String
    let affinity: Double
    var onForget: () -> Void

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Text(name)
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
            Spacer(minLength: AppSpacing.sm)
            ProgressView(value: min(1, max(0, affinity)))
                .frame(width: 72)
                .tint(AppTheme.accent)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(affinity.formatted(.percent.precision(.fractionLength(0))))
        .swipeActions(edge: .trailing) {
            Button("Forget", role: .destructive, action: onForget)
        }
        .contextMenu {
            Button("Forget", systemImage: "trash", role: .destructive, action: onForget)
        }
    }
}

private struct MemoryTrackRow: View {
    let song: Song
    let detail: String
    var onForget: () -> Void

    var body: some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: song.thumbnailUrl)
                .frame(width: 40, height: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(AppTheme.primaryText)
                    .lineLimit(1)
                Text("\(song.artist) • \(detail)")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .lineLimit(2)
            }
        }
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .trailing) {
            Button("Forget", role: .destructive, action: onForget)
        }
        .contextMenu {
            Button("Forget", systemImage: "trash", role: .destructive, action: onForget)
        }
    }
}
