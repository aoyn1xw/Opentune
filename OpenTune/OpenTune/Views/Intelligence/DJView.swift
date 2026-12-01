import OpenTuneCore
import SwiftUI

struct DJView: View {
    @ObservedObject private var session = DJSession.shared
    @PlayerHandle private var player
    @Environment(\.openRoute) private var openRoute
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var instructionFocused: Bool
    @State private var instruction = ""
    @State private var savedPlaylistID: String?

    private static let suggestions = [
        "Play something energetic",
        "More music like this",
        "Songs I haven't heard recently",
        "Give me a late-night mix",
        "Switch to Latin music",
        "Something completely different",
    ]

    var body: some View {
        List {
            hero
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: AppSpacing.md, leading: AppSpacing.md, bottom: AppSpacing.xs, trailing: AppSpacing.md))

            instructionCard
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: AppSpacing.xs, leading: AppSpacing.md, bottom: AppSpacing.xs, trailing: AppSpacing.md))

            if let message = session.message {
                Label(message, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            if session.isActive {
                upcomingSection
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .bottomScrollClearance()
        .artworkBackdrop(session.isActive ? session.current?.thumbnailUrl : nil)
        .navigationTitle("DJ")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Regenerate Upcoming", systemImage: "arrow.triangle.2.circlepath") { session.regenerate() }
                        .disabled(!session.isActive || session.isGenerating)
                    Button("Back to For You", systemImage: "person.crop.circle") { session.resetDirection() }
                        .disabled(session.direction.intent.isOpen || session.isGenerating)
                    Button("Save Session as Playlist", systemImage: "text.badge.plus") { save() }
                        .disabled(!session.canSave)
                    Toggle("Explain Picks", systemImage: "text.bubble", isOn: $session.showsExplanations)
                    if session.isActive {
                        Divider()
                        Button("Stop DJ", systemImage: "stop.circle", role: .destructive) { session.stop() }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("DJ options")
            }
        }
        .task { session.restoreIfNeeded() }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: session.isActive)
    }

    private var hero: some View {
        VStack(spacing: AppSpacing.md) {
            Group {
                if session.isActive, let current = session.current {
                    Artwork(url: current.thumbnailUrl, size: Art.header, corner: AppRadius.xl)
                        .accessibilityLabel("Now playing \(current.title) by \(current.artist)")
                } else {
                    RoundedRectangle(cornerRadius: AppRadius.xl, style: .continuous)
                        .fill(AppTheme.card)
                        .overlay { IntelligenceSymbol(size: 72) }
                        .accessibilityHidden(true)
                }
            }
            .frame(maxWidth: 260)
            .aspectRatio(1, contentMode: .fit)
            .shadow(color: .black.opacity(0.25), radius: 18, y: 10)

            VStack(spacing: AppSpacing.xxs) {
                Text(session.direction.title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(AppTheme.primaryText)
                    .multilineTextAlignment(.center)
                    .accessibilityAddTraits(.isHeader)
                if !session.direction.detail.isEmpty {
                    Text(session.direction.detail)
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                        .multilineTextAlignment(.center)
                }
                if session.direction.usedModel {
                    Label("Apple Intelligence", systemImage: "apple.intelligence")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.intelligenceGradient)
                        .padding(.top, 2)
                }
            }

            HStack(spacing: AppSpacing.sm) {
                Button {
                    Haptics.impact(.light)
                    if session.isActive { session.regenerate() } else { session.start() }
                } label: {
                    HStack(spacing: AppSpacing.xs) {
                        if session.isGenerating {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: session.isActive ? "arrow.triangle.2.circlepath" : "play.fill")
                        }
                        Text(session.isActive ? "Regenerate" : "Start DJ")
                    }
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
                .disabled(session.isGenerating)

                if session.isActive {
                    Button {
                        save()
                    } label: {
                        Image(systemName: savedPlaylistID == nil ? "text.badge.plus" : "checkmark")
                            .font(.body.weight(.semibold))
                            .frame(minWidth: 28, minHeight: 28)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .disabled(!session.canSave)
                    .accessibilityLabel(savedPlaylistID == nil ? "Save session as playlist" : "Saved to playlists")
                }
            }
            .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity)
    }

    private var instructionCard: some View {
        VStack(alignment: .leading, spacing: AppSpacing.sm) {
            HStack(spacing: AppSpacing.xs) {
                IntelligenceSymbol(size: 18)
                TextField("Tell the DJ where to go next", text: $instruction)
                    .textFieldStyle(.plain)
                    .submitLabel(.send)
                    .focused($instructionFocused)
                    .onSubmit(send)
                if !instruction.isEmpty {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                            .foregroundStyle(AppTheme.textAccent)
                    }
                    .buttonStyle(.plain)
                    .disabled(instruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityLabel("Send instruction")
                }
            }
            .padding(.horizontal, AppSpacing.md)
            .frame(minHeight: 46)
            .background(Color.primary.opacity(0.06), in: Capsule())

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: AppSpacing.xs) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        FilterChip(title: suggestion, isSelected: false) {
                            instructionFocused = false
                            session.instruct(suggestion)
                        }
                    }
                }
            }
            .scrollClipDisabled()
        }
        .padding(AppSpacing.md)
        .intelligenceCard()
    }

    @ViewBuilder
    private var upcomingSection: some View {
        Section {
            if session.upcoming.isEmpty {
                Text(session.isGenerating ? "Finding what's next…" : "Nothing queued yet.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .listRowBackground(Color.clear)
            }
            ForEach(session.upcoming.indexed) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    SongRow(song: entry.song) {
                        player.jump(to: player.index + 1 + entry.index)
                    }
                    if session.showsExplanations, let reason = session.reason(for: entry.song) {
                        Text(reason.text)
                            .font(.caption)
                            .foregroundStyle(AppTheme.subtle)
                            .padding(.leading, 62)
                            .accessibilityLabel("Why: \(reason.text)")
                    }
                }
                .listRowBackground(Color.clear)
                .swipeActions(edge: .trailing) {
                    Button("Less Like This", systemImage: "hand.thumbsdown") { session.less(like: entry.song) }
                        .tint(AppTheme.destructive)
                }
                .swipeActions(edge: .leading) {
                    Button("More Like This", systemImage: "hand.thumbsup") { session.more(like: entry.song) }
                        .tint(AppTheme.accent)
                }
            }
        } header: {
            Text("Up Next")
                .font(.title3.weight(.bold))
                .foregroundStyle(AppTheme.primaryText)
                .textCase(nil)
        }
    }

    private func send() {
        let text = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        instructionFocused = false
        instruction = ""
        savedPlaylistID = nil
        session.instruct(text)
    }

    private func save() {
        guard let id = session.saveAsPlaylist() else { return }
        Haptics.notification(.success)
        savedPlaylistID = id
        openRoute?(.playlist(id: id))
    }
}

struct DJEntryCard: View {
    @ObservedObject private var session = DJSession.shared

    var body: some View {
        NavigationLink(value: IntelligenceDestination.dj) {
            HStack(spacing: AppSpacing.md) {
                IntelligenceSymbol(size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("DJ")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(AppTheme.primaryText)
                    Text(session.isActive ? "Playing: \(session.direction.title)" : "A personal mix that follows your taste and your instructions")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.subtle)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.forward")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(AppTheme.subtle)
                    .accessibilityHidden(true)
            }
            .padding(AppSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: AppRadius.xl, style: .continuous))
            .intelligenceCard()
        }
        .buttonStyle(.plain)
        .padding(.horizontal)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(session.isActive ? "DJ, playing \(session.direction.title)" : "DJ")
        .accessibilityHint("Opens your personal DJ")
    }
}
