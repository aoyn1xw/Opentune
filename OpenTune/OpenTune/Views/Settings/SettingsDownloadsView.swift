import OpenTuneCore
import SwiftUI

struct DownloadsSettingsView: View {
    @EnvironmentObject private var library: Library
    @ObservedObject private var observer = DownloadProgressObserver.shared
    @ObservedObject private var intelligent = IntelligentDownloadCoordinator.shared

    @AppStorage("downloads.wifiOnly") private var wifiOnlyDownloads = false

    @State private var storageBytes: Int64 = 0
    @State private var cleanupMessage: String?
    @State private var confirmClearDownloads = false

    var body: some View {
        Form {
            Section {
                Toggle("Download over Wi-Fi only", isOn: $wifiOnlyDownloads)

                LabeledContent("Downloaded Music") {
                    Text(ByteCountFormatter.string(fromByteCount: library.downloadedBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }

                LabeledContent("Downloaded Songs") {
                    Text("\(library.downloads.count)")
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }

                LabeledContent("Total Library Storage") {
                    Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
            }

            Section {
                NavigationLink(value: SettingsDestination.intelligentDownloads) {
                    LabeledContent {
                        Text(intelligentSummary)
                            .foregroundStyle(AppTheme.subtle)
                    } label: {
                        Label("Intelligent Downloads", systemImage: "sparkles")
                    }
                }
                if intelligent.status.automaticCount > 0 {
                    LabeledContent("Downloaded Automatically") {
                        Text("\(songCount(intelligent.status.automaticCount)) • \(ByteCountFormatter.string(fromByteCount: intelligent.status.automaticBytes, countStyle: .file))")
                            .foregroundStyle(AppTheme.subtle)
                            .monospacedDigit()
                    }
                }
            } footer: {
                Text("Automatically keeps music you are likely to play available offline. Off unless you turn it on.")
            }

            if !observer.batches.isEmpty {
                Section("Active Batches") {
                    ForEach(observer.batches) { batch in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(batch.title)
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                Text("\(batch.completedTracks) of \(batch.totalTracks)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            if let fraction = batch.byteFraction {
                                ProgressView(value: fraction)
                                    .tint(AppTheme.accent)
                            } else {
                                ProgressView(value: Double(batch.completedTracks), total: Double(max(1, batch.totalTracks)))
                                    .tint(AppTheme.accent)
                            }
                        }
                    }
                }
            }

            if !observer.activeJobs.isEmpty || !observer.queuedJobs.isEmpty || !observer.pausedJobs.isEmpty {
                Section {
                    ForEach(observer.activeJobs + observer.queuedJobs + observer.pausedJobs) { job in
                        settingsJobRow(job)
                    }
                } header: {
                    HStack {
                        Text("Transfer Queue")
                        Spacer()
                        if !observer.activeJobs.isEmpty || !observer.queuedJobs.isEmpty {
                            Button("Pause All") { observer.pauseAll() }
                                .font(.caption.weight(.semibold))
                        } else if !observer.pausedJobs.isEmpty {
                            Button("Resume All") { observer.resumeAll() }
                                .font(.caption.weight(.semibold))
                        }
                    }
                }
            }

            if !observer.failedJobs.isEmpty {
                Section {
                    ForEach(observer.failedJobs) { job in
                        settingsJobRow(job)
                    }
                    Button("Retry All Failed") {
                        observer.retryFailed()
                    }
                } header: {
                    Text("Failed Downloads")
                }
            }

            Section {
                Button {
                    Task {
                        let before = library.storageUsageBytes
                        await library.cleanupStorageAsync()
                        refreshStorage()
                        let freed = max(0, before - storageBytes)
                        cleanupMessage = freed == 0
                            ? String(localized: "No orphaned files found.")
                            : String(localized: "Freed \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)).")
                    }
                } label: {
                    Label("Reconcile & Clean Orphaned Files", systemImage: "checkmark.shield")
                }

                Button("Clear Finished Queue History") {
                    observer.clearFinished()
                }
                .disabled(observer.counts.completed == 0 && observer.counts.cancelled == 0)

                Button(role: .destructive) {
                    confirmClearDownloads = true
                } label: {
                    Label("Remove All Downloaded Music", systemImage: "trash")
                }
                .disabled(library.downloads.isEmpty)
            } footer: {
                Text(cleanupMessage ?? "Downloads are validated as playable audio before being marked offline-ready and survive app relaunches.")
            }
        }
        .navigationTitle("Downloads & Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshStorage()
            await observer.reload()
            await intelligent.loadIfNeeded()
        }
        .onChange(of: library.downloads.count) {
            refreshStorage()
        }
        .confirmationDialog("Remove all downloaded songs?", isPresented: $confirmClearDownloads, titleVisibility: .visible) {
            Button("Remove Downloads", role: .destructive) {
                observer.cancelAll()
                library.removeDownloads(library.downloads.map(\.song.videoId))
                refreshStorage()
            }
        }
    }

    private var intelligentSummary: String {
        guard intelligent.isLoaded else { return "" }
        guard intelligent.preferences.isEnabled else { return String(localized: "Off") }
        if let reason = intelligent.status.waitReason { return reason.title }
        return String(localized: "On")
    }

    private func settingsJobRow(_ job: DownloadJob) -> some View {
        HStack(spacing: AppSpacing.sm) {
            Artwork(url: job.song.thumbnailUrl)
                .frame(width: 40, height: 40)

            VStack(alignment: .leading, spacing: 2) {
                Text(job.song.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1)
                Text(jobStatusText(job))
                    .font(.caption)
                    .foregroundStyle(job.state == .failed ? AppTheme.destructive : AppTheme.subtle)
                    .lineLimit(2)

                if job.state == .downloading {
                    if let expected = job.expectedBytes, expected > 0 {
                        ProgressView(value: job.progress)
                            .tint(AppTheme.accent)
                    } else {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }

            Spacer(minLength: 4)

            Menu {
                if job.state == .paused {
                    Button { observer.resume(job.videoId) } label: {
                        Label("Resume", systemImage: "play.fill")
                    }
                } else if job.state.isActiveOrQueued {
                    Button { observer.pause(job.videoId) } label: {
                        Label("Pause", systemImage: "pause.fill")
                    }
                }
                if job.state == .queued && job.priority < .high {
                    Button { observer.prioritize(job.videoId) } label: {
                        Label("Prioritize Download", systemImage: "arrow.up.to.line")
                    }
                }
                if job.state == .failed {
                    Button { observer.retry(job.videoId) } label: {
                        Label("Retry", systemImage: "arrow.clockwise")
                    }
                }
                if job.state != .completed && job.state != .cancelled {
                    Button(role: .destructive) { observer.cancel(job.videoId) } label: {
                        Label("Cancel", systemImage: "xmark.circle")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(AppTheme.subtle)
                    .frame(width: 30, height: 30)
            }
        }
    }

    private func jobStatusText(_ job: DownloadJob) -> String {
        switch job.state {
        case .queued:
            return job.priority == .high ? "Queued (High Priority)" : "Queued"
        case .resolving:
            return "Resolving stream…"
        case .downloading:
            let transferred = ByteCountFormatter.string(fromByteCount: job.bytesWritten, countStyle: .file)
            if let expected = job.expectedBytes, expected > 0 {
                let total = ByteCountFormatter.string(fromByteCount: expected, countStyle: .file)
                return "\(transferred) of \(total) (\(Int(job.progress * 100))%)"
            }
            return job.bytesWritten > 0 ? "\(transferred) downloaded…" : "Downloading…"
        case .paused:
            return job.pausedByUser ? "Paused" : (job.lastError ?? "Waiting for connection…")
        case .verifying:
            return "Verifying audio file…"
        case .completed:
            return "Downloaded"
        case .failed:
            let title = job.failureCategory?.displayTitle ?? "Failed"
            if let err = job.lastError, !err.isEmpty {
                return "\(title) — \(err)"
            }
            return title
        case .cancelled:
            return "Cancelled"
        }
    }

    private func refreshStorage() {
        storageBytes = library.storageUsageBytes
    }
}

extension DownloadJobState {
    var displayName: String {
        switch self {
        case .queued: return String(localized: "Queued")
        case .resolving: return String(localized: "Resolving")
        case .downloading: return String(localized: "Downloading")
        case .paused: return String(localized: "Paused")
        case .verifying: return String(localized: "Verifying")
        case .completed: return String(localized: "Completed")
        case .failed: return String(localized: "Failed")
        case .cancelled: return String(localized: "Cancelled")
        }
    }
}
