import OpenTuneCore
import SwiftUI

/**
 * Settings › Downloads & Storage. Surfaces the S3 download engine: live
 * queue states, the failed list with retry, and real storage numbers.
 * Keys unchanged from the old single-page Settings.
 */
struct DownloadsSettingsView: View {
    @EnvironmentObject private var library: Library

    @AppStorage("downloads.wifiOnly") private var wifiOnlyDownloads = false

    @State private var storageBytes: Int64 = 0
    @State private var jobs: [DownloadJob] = []
    @State private var counts: DownloadManager.Counts?
    @State private var cleanupMessage: String?
    @State private var confirmClearDownloads = false

    private var activeJobs: [DownloadJob] {
        jobs.filter { [.queued, .resolving, .downloading, .verifying, .paused].contains($0.state) }
    }

    private var failedJobs: [DownloadJob] {
        jobs.filter { $0.state == .failed }
    }

    var body: some View {
        Form {
            Section {
                Toggle("Download over Wi-Fi only", isOn: $wifiOnlyDownloads)

                LabeledContent("Storage used") {
                    Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }

                LabeledContent("Downloaded songs") {
                    Text("\(library.downloads.count)")
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }

                if let counts {
                    LabeledContent("Queued") {
                        Text("\(counts.queued)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                    }
                    LabeledContent("Downloading") {
                        Text("\(counts.active)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                    }
                    LabeledContent("Paused") {
                        Text("\(counts.paused)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                    }
                    LabeledContent("Failed") {
                        Text("\(counts.failed)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                    }
                }
            }

            if !activeJobs.isEmpty {
                Section("Downloading") {
                    ForEach(activeJobs) { job in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.song.title)
                                .lineLimit(1)
                            Text(job.song.artist)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(1)
                            HStack {
                                Text(job.state.displayName)
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                                Spacer()
                                if let expected = job.expectedBytes, expected > 0 {
                                    Text(ByteCountFormatter.string(fromByteCount: job.bytesWritten, countStyle: .file))
                                        .font(.caption)
                                        .foregroundStyle(AppTheme.subtle)
                                        .monospacedDigit()
                                }
                            }
                            if job.expectedBytes != nil {
                                ProgressView(value: job.progress)
                            } else {
                                ProgressView()
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                library.cancelDownload(job.videoId)
                                Task { await refreshJobs() }
                            } label: {
                                Label("Cancel", systemImage: "xmark")
                            }
                        }
                    }
                }
            }

            if !failedJobs.isEmpty {
                Section("Failed") {
                    ForEach(failedJobs) { job in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(job.song.title)
                                .lineLimit(1)
                            Text(job.song.artist)
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                                .lineLimit(1)
                            if let error = job.lastError {
                                Text(error)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            }
                            Text("Attempt \(job.attempts) of \(DownloadManager.maxAttemptsPerJob)")
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                        }
                        .swipeActions {
                            Button {
                                library.download(job.song)
                                Task { await refreshJobs() }
                            } label: {
                                Label("Retry", systemImage: "arrow.clockwise")
                            }
                            .tint(.accentColor)
                        }
                    }

                    Button("Retry all failed") {
                        library.retryFailedDownloads()
                        Task { await refreshJobs() }
                    }
                }
            }

            Section {
                Button {
                    let before = library.storageUsageBytes
                    library.cleanupStorage()
                    refreshStorage()
                    let freed = max(0, before - storageBytes)
                    cleanupMessage = freed == 0
                        ? String(localized: "No orphaned files found.")
                        : String(localized: "Freed \(ByteCountFormatter.string(fromByteCount: freed, countStyle: .file)).")
                } label: {
                    Label("Clean up orphaned files", systemImage: "sparkles")
                }

                // Always rendered, so the result never shifts the layout.
                Text(cleanupMessage ?? "Removes partial downloads and files the library no longer references.")
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)

                Button("Clear finished downloads") {
                    library.clearFinishedDownloads()
                    Task { await refreshJobs() }
                }
                .disabled((counts?.completed ?? 0) == 0 && (counts?.cancelled ?? 0) == 0)

                Button(role: .destructive) {
                    confirmClearDownloads = true
                } label: {
                    Label("Clear all downloads", systemImage: "trash")
                }
                .disabled(library.downloads.isEmpty)
            } footer: {
                Text("Downloads are kept in a persistent queue: a batch survives relaunch, retries on failure, and resumes partial files instead of starting over.")
            }
        }
        .navigationTitle("Downloads & Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            refreshStorage()
            await refreshJobs()
        }
        .confirmationDialog("Clear all downloaded songs?", isPresented: $confirmClearDownloads, titleVisibility: .visible) {
            Button("Clear Downloads", role: .destructive) {
                library.cancelAllDownloads()
                for download in library.downloads {
                    library.removeDownload(download.song.videoId)
                }
                refreshStorage()
                Task { await refreshJobs() }
            }
        }
    }

    private func refreshStorage() {
        storageBytes = library.storageUsageBytes
    }

    private func refreshJobs() async {
        jobs = await library.downloadJobs()
        counts = await library.downloadCounts()
        refreshStorage()
    }
}

extension DownloadJobState {
    /** User-facing name; the UI never shows the enum's raw value. */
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
