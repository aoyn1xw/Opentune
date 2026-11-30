import OpenTuneCore
import SwiftUI
import UIKit

struct DiagnosticsSettingsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var player: Player

    @State private var networkStatus = NetworkStatus()
    @State private var storageBytes: Int64 = 0
    @State private var cacheMetrics = CacheMetrics()
    @State private var workDiagnostics: BackgroundWorkDiagnostics?
    @State private var telemetry = DiagnosticTelemetrySummary()
    @State private var residentMemoryBytes: Int64 = 0
    @State private var persistedEvents: [PlaybackDiagnosticsEvent]?
    @State private var confirmClearLog = false

    private var sessionEvents: [PlaybackDiagnosticsEvent] {
        player.playbackDiagnosticsEvents.reversed()
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Status", value: networkStatus.isConnected ? "Online" : "Offline")
                LabeledContent("Interface", value: interfaceName(networkStatus.connectionType))
                LabeledContent("Expensive", value: networkStatus.isExpensive ? "Yes" : "No")
                LabeledContent("Constrained", value: networkStatus.isConstrained ? "Yes" : "No")
            } header: {
                Text("Network")
            } footer: {
                Text("Expensive means a metered connection — Wi-Fi-only downloads wait for Wi-Fi. Constrained means Low Data Mode is on, so background work is limited.")
            }

            Section("Library") {
                LabeledContent("Downloads") {
                    Text("\(library.downloads.count)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                }
                LabeledContent("History entries") {
                    Text("\(library.historyCount)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                }
                LabeledContent("Storage used") {
                    Text(ByteCountFormatter.string(fromByteCount: storageBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
            }

            Section("Audio") {
                LabeledContent("Output", value: player.diagnostics.outputRoute)
                LabeledContent("Codec", value: player.diagnostics.codec ?? String(localized: "Unknown"))
                LabeledContent("Bitrate") {
                    Text(player.diagnostics.bitrateKbps.map { "\($0) kbps" } ?? String(localized: "Unknown"))
                        .monospacedDigit()
                }
                LabeledContent("Source", value: player.diagnostics.isOffline ? String(localized: "Local file") : (player.diagnostics.isHLS ? "HLS stream" : String(localized: "Progressive stream")))
                LabeledContent("Pipeline", value: player.diagnostics.isOffline ? "AVAudioEngine" : "AVPlayer")
                LabeledContent("Equalizer processing", value: player.diagnostics.isEqualizerActive ? String(localized: "Active") : String(localized: "Inactive"))
                LabeledContent("Crossfade", value: player.diagnostics.isCrossfadeActive ? String(localized: "Active") : String(localized: "Inactive"))
                LabeledContent("Gapless queued", value: player.diagnostics.isGaplessQueued ? String(localized: "Yes") : String(localized: "No"))
                LabeledContent("Loudness") {
                    Text(player.diagnostics.loudnessDb.map { String(format: "%+.1f dB", $0) } ?? String(localized: "Not reported"))
                        .monospacedDigit()
                }
                if let gain = player.diagnostics.replayGainDb {
                    LabeledContent("ReplayGain") {
                        Text(String(format: "%+.1f dB", gain)).monospacedDigit()
                    }
                    if let source = player.diagnostics.replayGainSource {
                        LabeledContent("Gain source", value: source)
                    }
                }
            }

            Section("Playback") {
                LabeledContent("Queue length") {
                    Text("\(player.queue.count)").foregroundStyle(AppTheme.subtle).monospacedDigit()
                }
                LabeledContent("Speed") {
                    Text(String(format: "%.2gx", player.speed)).monospacedDigit()
                }
                LabeledContent("Keep pitch", value: player.keepPitch ? "On" : "Off")
                LabeledContent("Autoplay", value: player.autoplay ? "On" : "Off")
            }

            Section {
                if sessionEvents.isEmpty && persistedEvents == nil {
                    Text("No playback events this session yet. Stalls, stream failures, recoveries and interruptions are recorded here as they happen.")
                        .font(.footnote)
                        .foregroundStyle(AppTheme.subtle)
                } else {
                    ForEach(persistedEvents ?? Array(sessionEvents)) { event in
                        eventRow(event)
                    }
                }

                if persistedEvents == nil, !sessionEvents.isEmpty {
                    Button("Load full history") {
                        persistedEvents = PlaybackDiagnosticsLog.shared.recentEvents(limit: 100).reversed()
                    }
                }

                if persistedEvents != nil || !sessionEvents.isEmpty {
                    Button(role: .destructive) {
                        confirmClearLog = true
                    } label: {
                        Label("Clear playback log", systemImage: "trash")
                    }
                }
            } header: {
                Text("Playback events")
            } footer: {
                Text("Events are stored on this device only, newest first. The log is what a \"the music stopped by itself\" report is diagnosed from — it never contains credentials, and track identifiers are not shown here.")
            }

            Section("Cache & Background Engine") {
                LabeledContent("Overall Cache Hit Rate") {
                    Text(String(format: "%.0f%%", cacheMetrics.overallHitRate * 100))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Disposable Disk Cache") {
                    Text(ByteCountFormatter.string(fromByteCount: cacheMetrics.totalDiskBytes, countStyle: .file))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Cache Working Set") {
                    Text(ByteCountFormatter.string(fromByteCount: cacheMetrics.totalMemoryBytes, countStyle: .memory))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                ForEach(cacheMetrics.categories) { cat in
                    LabeledContent(cat.category.displayName) {
                        Text("\(cat.hits)h/\(cat.misses)m • \(cat.evictions) evict")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
                if let workDiagnostics {
                    LabeledContent("Active Background Tasks") {
                        Text("\(workDiagnostics.totalActiveCount) active • \(workDiagnostics.queuedCount) queued")
                            .foregroundStyle(AppTheme.subtle)
                            .monospacedDigit()
                    }
                    LabeledContent("Throttle State") {
                        Text(workDiagnostics.conditions.shouldThrottleBackgroundWork ? "Throttled (Power/Thermal)" : "Nominal")
                            .foregroundStyle(AppTheme.subtle)
                    }
                }
            }

            Section("Runtime & MetricKit") {
                LabeledContent("Resident Memory") {
                    Text(ByteCountFormatter.string(fromByteCount: residentMemoryBytes, countStyle: .memory))
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Memory Warnings") {
                    Text("\(GlobalCacheManager.shared.memoryWarningCount)")
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                LabeledContent("Recorded Crashes / Hangs") {
                    Text("\(telemetry.crashCount) / \(telemetry.hangCount)")
                        .foregroundStyle(AppTheme.subtle)
                        .monospacedDigit()
                }
                if telemetry.peakMemoryBytes > 0 {
                    LabeledContent("MetricKit Peak Memory") {
                        Text(ByteCountFormatter.string(fromByteCount: telemetry.peakMemoryBytes, countStyle: .memory))
                            .foregroundStyle(AppTheme.subtle)
                            .monospacedDigit()
                    }
                }
            }

            Section("System") {
                LabeledContent("OS", value: "\(UIDevice.current.systemName) \(UIDevice.current.systemVersion)")
                LabeledContent("Build") {
                    Text("\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") (\(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
                        .monospacedDigit()
                }
                LabeledContent("Device", value: UIDevice.current.model)
            }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            networkStatus = await NetworkMonitor.shared.status
            storageBytes = library.storageUsageBytes
            cacheMetrics = await GlobalCacheManager.shared.refreshMetrics()
            workDiagnostics = await BackgroundWorkCoordinator.shared.diagnostics()
            telemetry = MetricKitSubscriber.shared.summary()
            residentMemoryBytes = MetricKitSubscriber.currentResidentMemoryBytes()
        }
        .confirmationDialog("Clear the persisted playback log?", isPresented: $confirmClearLog, titleVisibility: .visible) {
            Button("Clear Log", role: .destructive) {
                PlaybackDiagnosticsLog.shared.clear()
                persistedEvents = []
            }
        }
    }

    private func eventRow(_ event: PlaybackDiagnosticsEvent) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(kindTitle(event.kind))
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(event.timestamp.formatted(date: .omitted, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .monospacedDigit()
            }
            Text(event.message)
                .font(.caption)
                .foregroundStyle(AppTheme.subtle)
            if let song = event.songTitle {
                Text([song, event.songArtist].compactMap { $0 }.joined(separator: " — "))
                    .font(.caption)
                    .foregroundStyle(AppTheme.subtle)
                    .lineLimit(1)
            }
            if let detail = event.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(AppTheme.subtle)
                    .lineLimit(2)
            }
        }
    }

    private func interfaceName(_ type: NetworkConnectionType) -> String {
        switch type {
        case .wifi: return "Wi-Fi"
        case .cellular: return "Cellular"
        case .wired: return "Ethernet"
        case .other: return "Other"
        case .none: return "None"
        }
    }

    private func kindTitle(_ kind: PlaybackDiagnosticsEvent.Kind) -> String {
        switch kind {
        case .trackLoaded: return "Track loaded"
        case .trackEnded: return "Track ended"
        case .queueTransition: return "Queue change"
        case .buffering: return "Buffering"
        case .stallRecovered: return "Stall recovered"
        case .streamFailed: return "Stream failed"
        case .streamLoadFailed: return "Stream lookup failed"
        case .streamLoadExhausted: return "Stream lookup exhausted"
        case .recoveryAttempt: return "Recovery attempted"
        case .unexpectedStop: return "Unexpected stop"
        case .interruptionBegan: return "Interruption began"
        case .interruptionEnded: return "Interruption ended"
        case .sessionActivationFailed: return "Audio session failed"
        case .engineStartFailed: return "Engine start failed"
        case .engineStartRecovered: return "Engine restarted"
        case .engineStartExhausted: return "Engine restart exhausted"
        case .radioAppended: return "Radio added songs"
        case .radioFailed: return "Radio fetch failed"
        case .radioEmpty: return "Radio returned nothing"
        case .radioAdvanceSkipped: return "Radio advance skipped"
        case .sleepTimerApplied: return "Sleep timer started"
        case .sleepTimerFired: return "Sleep timer fired"
        case .mediaServicesReset: return "Media services reset"
        }
    }
}
