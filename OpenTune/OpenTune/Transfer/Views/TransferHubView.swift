import OpenTuneCore
import SwiftUI

/** OpenTune Transfer's entry: every source with its real availability, plus Center, Unmatched and Export. */
struct TransferHubView: View {
    @EnvironmentObject private var transfer: MusicTransferService
    @Environment(\.dismiss) private var dismiss
    /** Shows a Done button when the hub is a sheet's root. */
    var showsDoneButton = false

    @State private var wizardSeed: TransferWizardSeed?
    @State private var showSpotifyExportHelp = false
    @State private var showAppleMusicExportHelp = false

    private var services: [TransferProviderDescriptor] {
        transfer.providers.filter { [.appleMusic, .spotify].contains($0.id) }
    }

    private var importers: [TransferProviderDescriptor] {
        transfer.providers.filter { [.spotifyExport, .file, .playlistLink, .text].contains($0.id) }
    }

    private var additional: [TransferProviderDescriptor] {
        transfer.providers.filter { [.soundiiz, .tuneMyMusic].contains($0.id) }
    }

    private var activeSessions: [TransferSession] {
        transfer.sessions.filter { [.running, .paused, .interrupted, .awaitingReview, .pending].contains($0.status) }
    }

    var body: some View {
        List {
            Section {
                Text("Bring playlists and favorites from other services into your OpenTune library. Songs are matched against OpenTune's catalog; anything uncertain waits for your review.")
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.subtle)
                    .listRowBackground(Color.clear)
            }

            if !activeSessions.isEmpty {
                Section("In Progress") {
                    ForEach(activeSessions) { session in
                        NavigationLink {
                            TransferSessionDetailView(sessionID: session.id)
                        } label: {
                            TransferSessionRow(session: session, progress: transfer.liveProgress[session.id])
                        }
                    }
                }
            }

            Section("Music Services") {
                ForEach(services) { descriptor in
                    providerButton(descriptor)
                }
            }

            Section {
                ForEach(importers) { descriptor in
                    providerButton(descriptor)
                }
                Button {
                    showSpotifyExportHelp = true
                } label: {
                    Label("How to get your Spotify data export", systemImage: "questionmark.circle")
                }
                Button {
                    showAppleMusicExportHelp = true
                } label: {
                    Label("How to export from Apple Music", systemImage: "questionmark.circle")
                }
            } header: {
                Text("Files, Links & Text")
            }

            Section {
                ForEach(additional) { descriptor in
                    VStack(alignment: .leading, spacing: AppSpacing.xs) {
                        TransferProviderRow(descriptor: descriptor)
                        Button {
                            wizardSeed = TransferWizardSeed(providerID: .file)
                        } label: {
                            Label("Import a CSV Export Instead", systemImage: "doc.text")
                                .font(.subheadline)
                        }
                        .liquidGlassButton()
                    }
                }
            } header: {
                Text("Additional Music Services")
            }

            Section("Manage") {
                NavigationLink {
                    TransferCenterView()
                } label: {
                    Label("Transfer Center", systemImage: "arrow.left.arrow.right.circle")
                        .badge(activeSessions.count)
                }
                NavigationLink {
                    UnmatchedMusicView()
                } label: {
                    Label("Unmatched Music", systemImage: "questionmark.square.dashed")
                        .badge(transfer.unmatched.count)
                }
                NavigationLink {
                    TransferExportView()
                } label: {
                    Label("Export Playlists", systemImage: "square.and.arrow.up")
                }
            }

            Section {
                Text(MusicTransferService.backgroundNotice)
                    .font(.footnote)
                    .foregroundStyle(AppTheme.subtle)
                    .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("Transfer Music")
        .refreshable { await transfer.refreshProviders() }
        .task { await transfer.refreshProviders() }
        .toolbar {
            if showsDoneButton {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .sheet(item: Binding(
            get: { wizardSeed.map(WizardSeedBox.init) },
            set: { wizardSeed = $0?.seed }
        )) { box in
            TransferWizardView(seed: box.seed)
                .environmentObject(transfer)
        }
        .sheet(isPresented: $showSpotifyExportHelp) {
            NavigationStack { SpotifyExportInstructionsView() }
        }
        .sheet(isPresented: $showAppleMusicExportHelp) {
            NavigationStack { AppleMusicExportGuideView() }
        }
    }

    @ViewBuilder
    private func providerButton(_ descriptor: TransferProviderDescriptor) -> some View {
        if descriptor.availability.isUsable {
            Button {
                Haptics.selection()
                wizardSeed = TransferWizardSeed(providerID: descriptor.id)
            } label: {
                HStack {
                    TransferProviderRow(descriptor: descriptor)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward")
                        .font(.caption)
                        .foregroundStyle(AppTheme.subtle)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Starts a transfer from this source")
        } else {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                TransferProviderRow(descriptor: descriptor)
                if let alternative = descriptor.alternative, let alt = transfer.descriptor(for: alternative) {
                    Button {
                        wizardSeed = TransferWizardSeed(providerID: alternative)
                    } label: {
                        Label("Use \(alt.displayName) Instead", systemImage: alt.systemImage)
                            .font(.subheadline)
                    }
                    .liquidGlassButton()
                }
            }
        }
    }
}

/** `TransferWizardSeed` as a sheet item. */
struct WizardSeedBox: Identifiable {
    let seed: TransferWizardSeed
    var id: UUID { seed.id }
}

/** How to request Spotify's "Account data" export, which OpenTune imports without signing in. */
struct SpotifyExportInstructionsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section {
                Text("Spotify can email you a copy of your data, including every playlist and your Liked Songs. OpenTune reads that file on your device; nothing is uploaded.")
                    .font(.subheadline)
            }
            Section("Steps") {
                Label("Open Spotify's Account Privacy page in a browser and sign in.", systemImage: "1.circle")
                Label("Under “Download your data”, select “Account data” and request it.", systemImage: "2.circle")
                Label("Confirm the request from the email Spotify sends you.", systemImage: "3.circle")
                Label("When the export is ready (Spotify says this can take a few days), download the ZIP to Files.", systemImage: "4.circle")
                Label("Choose “Spotify data export” in Transfer Music and pick the ZIP, or share it to OpenTune.", systemImage: "5.circle")
            }
            Section {
                Button {
                    if let url = URL(string: "https://www.spotify.com/account/privacy/") { openURL(url) }
                } label: {
                    Label("Open Spotify Privacy Settings", systemImage: "safari")
                }
            }
        }
        .navigationTitle("Spotify Data Export")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Done") { dismiss() }
            }
        }
    }
}
