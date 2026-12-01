import OpenTuneCore
import SwiftUI

struct SettingsCacheStorageView: View {
    @EnvironmentObject private var library: Library
    @ObservedObject private var cacheManager = GlobalCacheManager.shared

    @State private var confirmClearAll = false
    @State private var statusMessage: String?

    private static let displayCategories: [CacheCategory] = [
        .artwork,
        .catalog,
        .discovery,
        .intelligence,
        .lyrics,
        .translation,
        .search,
        .playlist,
    ]

    var body: some View {
        Form {
            Section {
                LabeledContent("Total Disposable Cache") {
                    Text(ByteCountFormatter.string(fromByteCount: cacheManager.metrics.totalDiskBytes + cacheManager.featureDiskBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.primaryText)
                        .fontWeight(.semibold)
                        .monospacedDigit()
                }
                LabeledContent("In-Memory Working Set") {
                    Text(ByteCountFormatter.string(fromByteCount: cacheManager.metrics.totalMemoryBytes, countStyle: .memory))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
            } header: {
                Text("Overview")
            } footer: {
                Text("Disposable caches accelerate startup, scrolling, offline artwork, recommendations, and translated lyrics. iOS can reclaim this space automatically when storage is low.")
            }

            Section("Cache Categories") {
                ForEach(Self.displayCategories) { category in
                    let item = cacheManager.metrics.metrics(for: category)
                    HStack(spacing: AppSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(category.displayName)
                                .foregroundStyle(AppTheme.primaryText)
                            Text("\(item.diskEntries) cached item\(item.diskEntries == 1 ? "" : "s")")
                                .font(.caption)
                                .foregroundStyle(AppTheme.subtle)
                        }
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: item.diskBytes, countStyle: .file))
                            .foregroundStyle(AppTheme.subtle)
                            .monospacedDigit()
                        if item.diskBytes > 0 || item.memoryEntries > 0 {
                            Button {
                                Task {
                                    await cacheManager.clear(category)
                                    Haptics.notification(.success)
                                    statusMessage = "Cleared \(category.displayName)."
                                }
                            } label: {
                                Image(systemName: "trash")
                                    .font(.subheadline)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            .buttonStyle(.borderless)
                            .disabled(cacheManager.isClearing)
                            .accessibilityLabel("Clear \(category.displayName)")
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) {
                            Task {
                                await cacheManager.clear(category)
                                Haptics.notification(.success)
                                statusMessage = "Cleared \(category.displayName)."
                            }
                        } label: {
                            Label("Clear", systemImage: "trash")
                        }
                    }
                }

                Button(role: .destructive) {
                    confirmClearAll = true
                } label: {
                    Label("Clear All Disposable Caches", systemImage: "trash")
                }
                .disabled(cacheManager.isClearing || (cacheManager.metrics.totalDiskBytes == 0 && cacheManager.metrics.totalMemoryBytes == 0 && cacheManager.featureDiskBytes == 0))
            }

            if !cacheManager.featureMetrics.isEmpty {
                Section("Listening Features") {
                    ForEach(cacheManager.featureMetrics) { item in
                        HStack(spacing: AppSpacing.sm) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.displayName)
                                    .foregroundStyle(AppTheme.primaryText)
                                Text("\(item.diskEntries) cached item\(item.diskEntries == 1 ? "" : "s")")
                                    .font(.caption)
                                    .foregroundStyle(AppTheme.subtle)
                            }
                            Spacer()
                            Text(ByteCountFormatter.string(fromByteCount: item.diskBytes, countStyle: .file))
                                .foregroundStyle(AppTheme.subtle)
                                .monospacedDigit()
                            if item.diskBytes > 0 || item.memoryEntries > 0 {
                                Button {
                                    Task {
                                        await cacheManager.clearFeatureCache(id: item.id)
                                        Haptics.notification(.success)
                                        statusMessage = "Cleared \(item.displayName)."
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.subheadline)
                                        .foregroundStyle(AppTheme.subtle)
                                }
                                .buttonStyle(.borderless)
                                .disabled(cacheManager.isClearing)
                                .accessibilityLabel("Clear \(item.displayName)")
                            }
                        }
                    }
                }
            }

            Section {
                LabeledContent("Downloaded Music") {
                    Text(ByteCountFormatter.string(fromByteCount: library.downloadedBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Imported Audio") {
                    Text(ByteCountFormatter.string(fromByteCount: library.importedBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Playlists & Favorites") {
                    Text("\(library.playlists.count) playlists • \(library.liked.count) liked")
                        .foregroundStyle(AppTheme.subtle)
                }
            } header: {
                Text("Protected Library Data")
            } footer: {
                Text(statusMessage ?? "Clearing caches never deletes your downloaded music, imported tracks, playlists, favorites, custom lyrics, or listening history.")
            }
        }
        .navigationTitle("Cache & Storage")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            _ = await cacheManager.refreshMetrics()
        }
        .refreshable {
            _ = await cacheManager.refreshMetrics()
        }
        .confirmationDialog("Clear all disposable caches?", isPresented: $confirmClearAll, titleVisibility: .visible) {
            Button("Clear Disposable Caches", role: .destructive) {
                Task {
                    await cacheManager.clearAllDisposableCaches()
                    Haptics.notification(.success)
                    statusMessage = "All disposable caches cleared."
                }
            }
        } message: {
            Text("Your downloaded songs, playlists, favorites, and listening history will not be affected.")
        }
    }
}
