import OpenTuneCore
import SwiftUI

struct MoodStationsSection: View {
    @ObservedObject private var manager = MoodStationManager.shared
    @State private var creating = false

    var body: some View {
        ShelfSection(title: "Mood Stations", strapline: "Stations that adapt as you listen") {
            ForEach(manager.stations) { station in
                NavigationLink(value: IntelligenceDestination.station(id: station.id)) {
                    MoodStationCard(
                        station: station, preview: manager.previews[station.id] ?? [],
                        isActive: manager.activeStationID == station.id
                    )
                }
                .buttonStyle(.plain)
            }
            Button {
                Haptics.selection()
                creating = true
            } label: {
                NewStationCard()
            }
            .buttonStyle(.plain)
        }
        .task { manager.activate() }
        .sheet(isPresented: $creating) {
            NewMoodStationSheet()
        }
    }
}

private struct MoodStationCard: View {
    let station: MoodStation
    let preview: [Song]
    let isActive: Bool
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MoodStationCover(station: station, preview: preview, corner: AppRadius.md, symbolSize: 44)
                .frame(width: width, height: width)
                .overlay(alignment: .bottomTrailing) {
                    if isActive {
                        Image(systemName: "waveform")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(7)
                            .background(.black.opacity(0.65), in: Circle())
                            .padding(AppSpacing.xs)
                            .accessibilityHidden(true)
                    }
                }
            Text(station.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
                .lineLimit(1)
            Text(station.blurb)
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(2)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(station.name) station\(isActive ? ", playing" : ""). \(station.blurb)")
    }
}

private struct NewStationCard: View {
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 150

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RoundedRectangle(cornerRadius: AppRadius.md, style: .continuous)
                .strokeBorder(AppTheme.separator, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                .frame(width: width, height: width)
                .overlay {
                    Image(systemName: "plus")
                        .font(.title.weight(.semibold))
                        .foregroundStyle(AppTheme.textAccent)
                }
            Text("New Station")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.primaryText)
            Text("Describe it in your own words")
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
                .lineLimit(2)
        }
        .frame(width: width, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Create a new station")
    }
}

struct MoodStationCover: View {
    let station: MoodStation
    let preview: [Song]
    var corner: CGFloat = AppRadius.md
    var symbolSize: CGFloat = 44

    var body: some View {
        ZStack {
            if preview.isEmpty {
                RoundedRectangle(cornerRadius: corner, style: .continuous)
                    .fill(AppTheme.accent.opacity(0.14))
                Image(systemName: station.systemImage)
                    .font(.system(size: symbolSize, weight: .semibold))
                    .foregroundStyle(AppTheme.textAccent)
            } else {
                MixCover(songs: preview, corner: corner)
                Image(systemName: station.systemImage)
                    .font(.system(size: symbolSize * 0.45, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(symbolSize * 0.22)
                    .background(.black.opacity(0.55), in: Circle())
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

struct MoodStationDetailView: View {
    @ObservedObject private var manager = MoodStationManager.shared
    @PlayerHandle private var player
    @Environment(\.dismiss) private var dismiss
    let stationID: String

    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingDelete = false

    private var isActive: Bool { manager.activeStationID == stationID }
    private var isStarting: Bool { manager.startingStationID == stationID }

    var body: some View {
        List {
            if let station = manager.station(stationID) {
                header(station)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                if let error = manager.errorMessage, !isActive {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.subtle)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }

                if isActive {
                    playingSections
                } else {
                    Section {
                        Label("Mixes songs from your library with new finds from the catalogue", systemImage: "music.note.list")
                        Label("Keeps adding songs while it plays", systemImage: "infinity")
                        Label("Adapts when you skip, like, or ask for more or less of something", systemImage: "slider.horizontal.3")
                    }
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            } else {
                EmptyState(systemImage: "dot.radiowaves.left.and.right", title: "Station unavailable", message: "This station no longer exists.")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .bottomScrollClearance()
        .artworkBackdrop(isActive ? manager.current?.thumbnailUrl : manager.previews[stationID]?.first?.thumbnailUrl)
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let station = manager.station(stationID), station.isCustom || manager.hasFeedback(stationID) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if station.isCustom {
                            Button("Rename", systemImage: "pencil") {
                                newName = station.name
                                renaming = true
                            }
                        }
                        if manager.hasFeedback(stationID) {
                            Button("Reset Station Feedback", systemImage: "arrow.counterclockwise") { manager.resetFeedback(stationID) }
                        }
                        if station.isCustom {
                            Button("Delete Station", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Station options")
                }
            }
        }
        .alert("Rename Station", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Save") { manager.rename(stationID, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete this station?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete Station", role: .destructive) {
                manager.delete(stationID)
                dismiss()
            }
        }
        .task { manager.activate() }
    }

    private func header(_ station: MoodStation) -> some View {
        VStack(spacing: AppSpacing.md) {
            Group {
                if isActive, let current = manager.current {
                    Artwork(url: current.thumbnailUrl, size: Art.header, corner: AppRadius.xl)
                } else {
                    MoodStationCover(station: station, preview: manager.previews[stationID] ?? [], corner: AppRadius.xl, symbolSize: 84)
                }
            }
            .frame(maxWidth: 240)
            .aspectRatio(1, contentMode: .fit)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 10)

            VStack(spacing: AppSpacing.xxs) {
                Text(station.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                Text(station.isCustom ? "“\(station.prompt)”" : station.blurb)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .multilineTextAlignment(.center)
                if station.usedModel {
                    Label("Apple Intelligence", systemImage: "apple.intelligence")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.intelligenceGradient)
                        .padding(.top, 2)
                }
            }

            Button {
                Haptics.impact(.light)
                manager.start(stationID)
            } label: {
                HStack(spacing: AppSpacing.xs) {
                    if isStarting {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: isActive ? "arrow.triangle.2.circlepath" : "play.fill")
                    }
                    Text(isActive ? "Restart Station" : "Play Station")
                }
                .font(.body.weight(.semibold))
                .frame(maxWidth: 320, minHeight: 28)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            .disabled(manager.startingStationID != nil)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, AppSpacing.sm)
    }

    @ViewBuilder
    private var playingSections: some View {
        if let current = manager.current {
            Section {
                VStack(alignment: .leading, spacing: AppSpacing.xs) {
                    SongRow(song: current) { player.toggle() }
                    HStack(spacing: AppSpacing.sm) {
                        Button("More Like This", systemImage: "hand.thumbsup") {
                            Haptics.selection()
                            manager.more(like: current)
                        }
                        Button("Less Like This", systemImage: "hand.thumbsdown") {
                            Haptics.selection()
                            manager.less(like: current)
                        }
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .font(.footnote.weight(.semibold))
                }
                .listRowBackground(Color.clear)
            } header: {
                sectionHeader("Now Playing")
            }
        }
        Section {
            if manager.upcoming.isEmpty {
                Text(manager.isExtending ? "Finding more songs…" : "Nothing queued.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .listRowBackground(Color.clear)
            }
            ForEach(manager.upcoming.indexed) { entry in
                SongRow(song: entry.song) {
                    player.jump(to: player.index + 1 + entry.index)
                }
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing) {
                    Button("Less Like This", systemImage: "hand.thumbsdown") { manager.less(like: entry.song) }
                        .tint(AppTheme.destructive)
                }
                .swipeActions(edge: .leading) {
                    Button("More Like This", systemImage: "hand.thumbsup") { manager.more(like: entry.song) }
                        .tint(AppTheme.accent)
                }
            }
        } header: {
            HStack {
                sectionHeader("Up Next")
                Spacer()
                if manager.isExtending { ProgressView().controlSize(.small) }
            }
        }
    }

    private func sectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.title3.weight(.bold))
            .foregroundStyle(AppTheme.primaryText)
            .textCase(nil)
    }
}

struct NewMoodStationSheet: View {
    @ObservedObject private var manager = MoodStationManager.shared
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var prompt = ""
    @State private var creating = false
    var onCreate: ((MoodStation) -> Void)?

    private static let examples = [
        "Rainy day jazz", "90s hip-hop", "Indie for a road trip", "Classical piano", "Electronic for coding", "Sunday morning soul",
    ]

    private var trimmed: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: AppSpacing.lg) {
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        IntelligenceSymbol(size: 34)
                        Text("Describe your station")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(AppTheme.primaryText)
                        Text("OpenTune searches the catalogue and your library for real songs that fit, and keeps the station going as you listen.")
                            .font(.subheadline)
                            .foregroundStyle(AppTheme.subtle)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    TextField("Rainy day jazz, soft and slow…", text: $prompt, axis: .vertical)
                        .lineLimit(2...5)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .padding(AppSpacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .intelligenceCard()

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: AppSpacing.xs) {
                            ForEach(Self.examples, id: \.self) { example in
                                FilterChip(title: example, isSelected: prompt == example) { prompt = example }
                            }
                        }
                    }
                    .scrollClipDisabled()

                    Text(DJModelPlanner.isModelAvailable
                        ? "Apple Intelligence may help turn your description into catalogue searches. It never invents songs."
                        : "Your description is matched to moods, genres and catalogue searches on this device.")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.subtle)
                }
                .padding(AppSpacing.md)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(AppTheme.background)
            .navigationTitle("New Station")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if creating {
                        ProgressView()
                    } else {
                        Button("Create") { create() }
                            .disabled(trimmed.isEmpty)
                    }
                }
            }
            .onAppear { focused = true }
        }
    }

    private func create() {
        guard !creating, !trimmed.isEmpty else { return }
        creating = true
        focused = false
        let text = trimmed
        Task {
            let station = await manager.createStation(describing: text)
            creating = false
            guard let station else { return }
            Haptics.notification(.success)
            onCreate?(station)
            dismiss()
        }
    }
}
