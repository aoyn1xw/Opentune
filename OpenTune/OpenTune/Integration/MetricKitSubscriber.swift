import Darwin
import Foundation
import OpenTuneCore
#if canImport(MetricKit)
import MetricKit
#endif

struct DiagnosticTelemetrySummary: Codable, Equatable, Sendable {
    var payloadCount: Int = 0
    var diagnosticPayloadCount: Int = 0
    var crashCount: Int = 0
    var hangCount: Int = 0
    var cpuExceptionCount: Int = 0
    var diskWriteExceptionCount: Int = 0
    var peakMemoryBytes: Int64 = 0
    var cumulativeCPUMilliseconds: Int64 = 0
    var cumulativeLogicalWritesBytes: Int64 = 0
    var lastUpdatedAt: Date?
}

final class MetricKitSubscriber: NSObject, @unchecked Sendable {
    static let shared = MetricKitSubscriber()

    private let lock = NSLock()
    private let fileURL: URL
    private var summaryData: DiagnosticTelemetrySummary

    private override init() {
        self.fileURL = OpenTuneCacheLocations.disposableRoot.appendingPathComponent("metrickit-summary.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(DiagnosticTelemetrySummary.self, from: data) {
            self.summaryData = decoded
        } else {
            self.summaryData = DiagnosticTelemetrySummary()
        }
        super.init()
    }

    func start() {
        #if canImport(MetricKit)
        MXMetricManager.shared.add(self)
        #endif
    }

    func summary() -> DiagnosticTelemetrySummary {
        lock.withLock { summaryData }
    }

    static func currentResidentMemoryBytes() -> Int64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return 0 }
        return Int64(info.resident_size)
    }

    private func persist(_ updated: DiagnosticTelemetrySummary) {
        lock.withLock {
            summaryData = updated
        }
        guard let data = try? JSONEncoder().encode(updated) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}

#if canImport(MetricKit)
extension MetricKitSubscriber: MXMetricManagerSubscriber {
    func didReceive(_ payloads: [MXMetricPayload]) {
        guard !payloads.isEmpty else { return }
        var next = summary()
        for payload in payloads {
            next.payloadCount += 1
            if let mem = payload.memoryMetrics {
                let peak = Int64(mem.peakMemoryUsage.converted(to: .bytes).value)
                next.peakMemoryBytes = max(next.peakMemoryBytes, peak)
            }
            if let cpu = payload.cpuMetrics {
                let ms = Int64(cpu.cumulativeCPUTime.converted(to: .milliseconds).value)
                next.cumulativeCPUMilliseconds += max(0, ms)
            }
            if let disk = payload.diskIOMetrics {
                let bytes = Int64(disk.cumulativeLogicalWrites.converted(to: .bytes).value)
                next.cumulativeLogicalWritesBytes += max(0, bytes)
            }
        }
        next.lastUpdatedAt = Date()
        persist(next)
        OpenTuneLog.diagnostics.info("Received \(payloads.count, privacy: .public) MetricKit metric payload(s)")
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        guard !payloads.isEmpty else { return }
        var next = summary()
        for payload in payloads {
            next.diagnosticPayloadCount += 1
            next.crashCount += payload.crashDiagnostics?.count ?? 0
            next.hangCount += payload.hangDiagnostics?.count ?? 0
            next.cpuExceptionCount += payload.cpuExceptionDiagnostics?.count ?? 0
            next.diskWriteExceptionCount += payload.diskWriteExceptionDiagnostics?.count ?? 0
        }
        next.lastUpdatedAt = Date()
        persist(next)
        OpenTuneLog.diagnostics.notice("Received \(payloads.count, privacy: .public) MetricKit diagnostic payload(s)")
    }
}
#endif
