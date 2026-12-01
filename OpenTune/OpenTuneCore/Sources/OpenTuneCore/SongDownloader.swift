import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(AVFoundation)
import AVFoundation
#endif

public enum DownloadValidator {
    public static let minimumAudioBytes: Int64 = 1_024

    public static func validateAudioFile(at url: URL, expectedBytes: Int64?) async -> Result<Int64, SongDownloader.Failure> {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let actualBytes = (attrs[.size] as? NSNumber)?.int64Value else {
            return .failure(.empty)
        }
        guard actualBytes > 0 else {
            return .failure(.empty)
        }
        if let expectedBytes, expectedBytes > 0, actualBytes != expectedBytes {
            return .failure(.incomplete(written: actualBytes, expected: expectedBytes))
        }
        guard actualBytes >= minimumAudioBytes else {
            return .failure(.notAudio)
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return .failure(.notAudio)
        }
        let header = (try? handle.read(upToCount: 32)) ?? Data()
        try? handle.close()
        guard !looksLikeErrorPayload(header), hasRecognizedAudioHeader(header) else {
            return .failure(.notAudio)
        }

        #if canImport(AVFoundation)
        if let audioFile = try? AVAudioFile(forReading: url) {
            if audioFile.length > 0 && audioFile.processingFormat.sampleRate > 0 {
                return .success(actualBytes)
            }
        }
        let asset = AVURLAsset(url: url)
        let playable = (try? await asset.load(.isPlayable)) ?? false
        let duration = (try? await asset.load(.duration)).map { CMTimeGetSeconds($0) } ?? 0
        let ext = url.pathExtension.lowercased()
        if ext != "opus" && ext != "webm" {
            guard playable || (duration.isFinite && duration > 0) else {
                return .failure(.notAudio)
            }
        }
        #endif

        return .success(actualBytes)
    }

    public static func looksLikeErrorPayload(_ data: Data) -> Bool {
        var index = data.startIndex
        if data.count >= 3, data[index] == 0xEF, data[index + 1] == 0xBB, data[index + 2] == 0xBF {
            index = data.index(index, offsetBy: 3)
        }
        while index < data.endIndex {
            let byte = data[index]
            guard byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D else { break }
            index = data.index(after: index)
        }
        guard index < data.endIndex else { return false }
        let first = data[index]
        return first == 0x3C || first == 0x7B || first == 0x5B
    }

    public static func hasRecognizedAudioHeader(_ header: Data) -> Bool {
        let bytes = Array(header)
        guard bytes.count >= 4 else { return false }
        if bytes.count >= 8 && bytes[4] == 0x66 && bytes[5] == 0x74 && bytes[6] == 0x79 && bytes[7] == 0x70 {
            return true
        }
        if bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33 {
            return true
        }
        if bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0 {
            return true
        }
        if bytes[0] == 0x4F && bytes[1] == 0x67 && bytes[2] == 0x67 && bytes[3] == 0x53 {
            return true
        }
        if bytes[0] == 0x1A && bytes[1] == 0x45 && bytes[2] == 0xDF && bytes[3] == 0xA3 {
            return true
        }
        if bytes[0] == 0x66 && bytes[1] == 0x4C && bytes[2] == 0x61 && bytes[3] == 0x43 {
            return true
        }
        if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
            && bytes[8] == 0x57 && bytes[9] == 0x41 && bytes[10] == 0x56 && bytes[11] == 0x45 {
            return true
        }
        if bytes.count >= 12 && bytes[0] == 0x46 && bytes[1] == 0x4F && bytes[2] == 0x52 && bytes[3] == 0x4D
            && bytes[8] == 0x41 && bytes[9] == 0x49 && bytes[10] == 0x46 && (bytes[11] == 0x46 || bytes[11] == 0x43) {
            return true
        }
        return false
    }
}

public enum DownloadRecoveryManager {
    public struct Classification: Sendable {
        public var category: DownloadFailureCategory
        public var message: String
        public var isRetryable: Bool
        public var shouldPauseForConnectivity: Bool
        public var retryAfter: TimeInterval?
    }

    public static func classify(_ error: Error) -> Classification {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .dataNotAllowed:
                return Classification(
                    category: .networkUnavailable,
                    message: "Waiting for an internet connection.",
                    isRetryable: true,
                    shouldPauseForConnectivity: true,
                    retryAfter: nil
                )
            case .networkConnectionLost, .timedOut, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost:
                return Classification(
                    category: .networkUnavailable,
                    message: "Network connection interrupted.",
                    isRetryable: true,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            default:
                break
            }
        }

        if let failure = error as? Innertube.Failure {
            switch failure {
            case let .rateLimited(seconds):
                return Classification(
                    category: .rateLimited,
                    message: failure.description,
                    isRetryable: true,
                    shouldPauseForConnectivity: false,
                    retryAfter: seconds.map { TimeInterval($0) }
                )
            case let .badResponse(code):
                let retryable = RetryPolicy.download.isRetryable(status: code) || code == 403 || code == 410
                return Classification(
                    category: (code == 403 || code == 410) ? .expiredStream : .serverError,
                    message: "Service answered HTTP \(code).",
                    isRetryable: retryable,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            case let .unplayable(reason):
                return Classification(
                    category: .unsupportedStream,
                    message: reason.isEmpty ? "This track cannot be downloaded." : reason,
                    isRetryable: false,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            case .noStream:
                return Classification(
                    category: .unsupportedStream,
                    message: "No offline-compatible audio stream is available.",
                    isRetryable: false,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            }
        }

        if let failure = error as? SongDownloader.Failure {
            switch failure {
            case let .rateLimited(seconds):
                return Classification(
                    category: .rateLimited,
                    message: failure.description,
                    isRetryable: true,
                    shouldPauseForConnectivity: false,
                    retryAfter: seconds
                )
            case let .badResponse(code):
                if code == 403 || code == 410 {
                    return Classification(
                        category: .expiredStream,
                        message: "Media stream expired (HTTP \(code)).",
                        isRetryable: true,
                        shouldPauseForConnectivity: false,
                        retryAfter: nil
                    )
                }
                return Classification(
                    category: .serverError,
                    message: failure.description,
                    isRetryable: RetryPolicy.download.isRetryable(status: code),
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            case .incomplete:
                return Classification(
                    category: .networkUnavailable,
                    message: failure.description,
                    isRetryable: true,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            case .notAFile:
                return Classification(
                    category: .unsupportedStream,
                    message: failure.description,
                    isRetryable: false,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            case .notAudio, .empty:
                return Classification(
                    category: .corruptedAudio,
                    message: failure.description,
                    isRetryable: true,
                    shouldPauseForConnectivity: false,
                    retryAfter: nil
                )
            }
        }

        let retryable = RetryPolicy.download.isRetryable(error: error)
        return Classification(
            category: .unknown,
            message: error.localizedDescription.isEmpty ? "The download could not be completed." : error.localizedDescription,
            isRetryable: retryable,
            shouldPauseForConnectivity: false,
            retryAfter: nil
        )
    }

    public static func backoffDelay(forAttempt attempt: Int, retryAfter: TimeInterval?) -> TimeInterval? {
        RetryPolicy.download.delay(forAttempt: attempt, retryAfter: retryAfter)
    }
}

public enum SongDownloader {
    public enum Failure: Error, CustomStringConvertible, Sendable {
        case notAFile
        case badResponse(Int)
        case rateLimited(retryAfterSeconds: TimeInterval?)
        case empty
        case incomplete(written: Int64, expected: Int64)
        case notAudio

        public var description: String {
            switch self {
            case .notAFile: return "This song can't be saved offline on this device."
            case let .badResponse(code): return "The download stopped (HTTP \(code))."
            case let .rateLimited(seconds): return seconds.map { "The download was throttled (wait \(Int($0))s)." } ?? "The download was throttled."
            case .empty: return "The download came back empty."
            case let .incomplete(written, expected):
                return "The download stopped early (\(written) of \(expected) bytes)."
            case .notAudio: return "The downloaded file wasn't valid audio."
            }
        }

        var isExpiredOrForbidden: Bool {
            if case let .badResponse(code) = self {
                return code == 403 || code == 410
            }
            return false
        }

        var isRangeNotSatisfiable: Bool {
            if case .badResponse(416) = self { return true }
            return false
        }
    }

    public final class Cancellation: @unchecked Sendable {
        private let lock = NSLock()
        private var _deletePartialOnCancel = true

        public var deletePartialOnCancel: Bool {
            get { lock.withLock { _deletePartialOnCancel } }
            set { lock.withLock { _deletePartialOnCancel = newValue } }
        }

        public init() {}
    }

    public struct TransferProgress: Sendable {
        public var bytesWritten: Int64
        public var expectedBytes: Int64?

        public var fraction: Double? {
            guard let expectedBytes, expectedBytes > 0 else { return nil }
            return min(1.0, max(0.0, Double(bytesWritten) / Double(expectedBytes)))
        }
    }

    public static let pieceSize: Int64 = 2 << 20
    private static let maxStreamReResolutions = 3

    public static func ranges(total: Int64, piece: Int64 = pieceSize) -> [ClosedRange<Int64>] {
        guard total > 0, piece > 0 else { return [] }
        return stride(from: Int64(0), to: total, by: Int(piece)).map { $0...min($0 + piece, total) - 1 }
    }

    public static func url(_ base: URL, range: ClosedRange<Int64>) -> URL {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        var items = (parts.queryItems ?? []).filter { $0.name != "range" }
        items.append(URLQueryItem(name: "range", value: "\(range.lowerBound)-\(range.upperBound)"))
        parts.queryItems = items
        return parts.url ?? base
    }

    public static func fileExtension(for mimeType: String?) -> String {
        let mime = (mimeType ?? "").lowercased()
        if mime.contains("mp4") || mime.contains("m4a") { return "m4a" }
        if mime.contains("aac") { return "aac" }
        if mime.contains("mpeg") || mime.contains("mp3") { return "mp3" }
        if mime.contains("flac") { return "flac" }
        if mime.contains("wav") { return "wav" }
        if mime.contains("opus") || mime.contains("webm") { return "opus" }
        return "m4a"
    }

    public static func resolvedContentLength(for stream: Innertube.Stream) -> Int64? {
        if let length = stream.contentLength, length > 0 { return length }
        if let items = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems,
           let clen = items.first(where: { $0.name == "clen" })?.value,
           let length = Int64(clen), length > 0 {
            return length
        }
        return nil
    }

    @discardableResult
    public static func fetch(
        _ stream: Innertube.Stream,
        to file: URL,
        session: URLSession = OpenTuneNetwork.mediaSession,
        progress: @Sendable (Double) -> Void = { _ in },
        transferProgress: (@Sendable (TransferProgress) -> Void)? = nil,
        resolveFreshStream: (@Sendable () async throws -> Innertube.Stream)? = nil,
        cancellation: Cancellation = Cancellation()
    ) async throws -> Int64 {
        guard !stream.isHLS else { throw Failure.notAFile }
        var stream = stream
        let partial = file.appendingPathExtension("part")
        var total = resolvedContentLength(for: stream)
        var written = existingPartialSize(at: partial)

        if let total, written > total {
            try? FileManager.default.removeItem(at: partial)
            written = 0
        }
        if written == 0, !FileManager.default.fileExists(atPath: partial.path) {
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else {
                throw CocoaError(.fileWriteUnknown)
            }
        }

        func emitProgress() {
            let report = TransferProgress(bytesWritten: written, expectedBytes: total)
            transferProgress?(report)
            if let fraction = report.fraction {
                progress(fraction)
            }
        }

        var reResolutions = 0
        do {
            let handle = try FileHandle(forWritingTo: partial)
            var handleClosed = false
            defer {
                if !handleClosed {
                    try? handle.close()
                }
            }
            if written > 0 {
                try handle.seek(toOffset: UInt64(written))
                emitProgress()
            }

            func adoptFreshStream(_ fresh: Innertube.Stream) throws {
                guard !fresh.isHLS else { throw Failure.notAFile }
                let freshTotal = resolvedContentLength(for: fresh)
                let streamChanged = fresh.mimeType != stream.mimeType
                    || freshTotal == nil
                    || (freshTotal != nil && total != nil && freshTotal != total)
                if written > 0, streamChanged {
                    try handle.truncate(atOffset: 0)
                    try handle.seek(toOffset: 0)
                    written = 0
                    total = freshTotal
                } else if freshTotal != nil || written == 0 {
                    total = freshTotal
                }
                stream = fresh
            }

            if total != nil {
                while let currentTotal = total, written < currentTotal {
                    try Task.checkCancellation()
                    let end = min(written + pieceSize, currentTotal) - 1
                    let range = written...end
                    let data: Data
                    let response: URLResponse
                    do {
                        (data, response) = try await getWithRetry(stream.url, stream.headers, session, byteRange: range)
                    } catch let error as Failure where error.isExpiredOrForbidden {
                        guard let resolveFreshStream, reResolutions < maxStreamReResolutions else { throw error }
                        reResolutions += 1
                        try await adoptFreshStream(resolveFreshStream())
                        continue
                    } catch let error as Failure where error.isRangeNotSatisfiable {
                        guard written > 0 else { throw error }
                        try handle.truncate(atOffset: 0)
                        try handle.seek(toOffset: 0)
                        written = 0
                        continue
                    }
                    if data.isEmpty { break }
                    if let http = response as? HTTPURLResponse, http.statusCode == 200, written > 0 {
                        try handle.truncate(atOffset: 0)
                        try handle.seek(toOffset: 0)
                        written = 0
                        if data.count > 0 {
                            total = Int64(data.count)
                        }
                    }
                    if written == 0, DownloadValidator.looksLikeErrorPayload(data) {
                        throw Failure.notAudio
                    }
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    emitProgress()
                }
                if let currentTotal = total, written < currentTotal {
                    throw Failure.incomplete(written: written, expected: currentTotal)
                }
            } else {
                while true {
                    try Task.checkCancellation()
                    let requestedLength = pieceSize
                    let end = written + requestedLength - 1
                    let data: Data
                    let response: URLResponse
                    do {
                        (data, response) = try await getWithRetry(
                            stream.url,
                            stream.headers,
                            session,
                            byteRange: written...end
                        )
                    } catch let error as Failure where error.isExpiredOrForbidden {
                        guard let resolveFreshStream, reResolutions < maxStreamReResolutions else { throw error }
                        reResolutions += 1
                        try await adoptFreshStream(resolveFreshStream())
                        continue
                    } catch let error as Failure where error.isRangeNotSatisfiable {
                        if written > 0 { break }
                        throw error
                    }

                    let http = response as? HTTPURLResponse
                    let statusCode = http?.statusCode ?? 200

                    if statusCode == 206,
                       let contentRange = http?.value(forHTTPHeaderField: "Content-Range"),
                       let parsedTotal = parseContentRangeTotal(contentRange) {
                        total = parsedTotal
                    }

                    if statusCode == 200 {
                        if written > 0 {
                            try handle.truncate(atOffset: 0)
                            try handle.seek(toOffset: 0)
                            written = 0
                        }
                        if DownloadValidator.looksLikeErrorPayload(data) {
                            throw Failure.notAudio
                        }
                        try handle.write(contentsOf: data)
                        written = Int64(data.count)
                        total = written > 0 ? written : nil
                        emitProgress()
                        break
                    }

                    if data.isEmpty { break }
                    if written == 0, DownloadValidator.looksLikeErrorPayload(data) {
                        throw Failure.notAudio
                    }
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    emitProgress()

                    if let knownTotal = total {
                        if written >= knownTotal { break }
                    } else if Int64(data.count) < requestedLength {
                        total = written
                        emitProgress()
                        break
                    }
                }
                if let knownTotal = total, written < knownTotal {
                    throw Failure.incomplete(written: written, expected: knownTotal)
                }
            }

            try handle.synchronize()
            try handle.close()
            handleClosed = true

            switch await DownloadValidator.validateAudioFile(at: partial, expectedBytes: total) {
            case let .success(verifiedBytes):
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: partial, to: file)
                return verifiedBytes
            case let .failure(validationError):
                try? FileManager.default.removeItem(at: partial)
                throw validationError
            }
        } catch is CancellationError {
            if cancellation.deletePartialOnCancel {
                try? FileManager.default.removeItem(at: partial)
            }
            throw CancellationError()
        } catch let error as Failure {
            switch error {
            case .notAudio, .notAFile, .empty:
                try? FileManager.default.removeItem(at: partial)
            default:
                break
            }
            throw error
        } catch {
            throw error
        }
    }

    private static func existingPartialSize(at partial: URL) -> Int64 {
        guard let size = try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? NSNumber else { return 0 }
        return max(0, size.int64Value)
    }

    private static func parseContentRangeTotal(_ header: String) -> Int64? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        let suffix = header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        guard let total = Int64(suffix), total > 0 else { return nil }
        return total
    }

    private static func getWithRetry(
        _ url: URL,
        _ headers: [String: String],
        _ session: URLSession,
        byteRange: ClosedRange<Int64>? = nil,
        policy: RetryPolicy = .download
    ) async throws -> (Data, URLResponse) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await get(url, headers, session, byteRange: byteRange)
            } catch let error as Failure {
                if error.isExpiredOrForbidden || error.isRangeNotSatisfiable { throw error }
                if case let .rateLimited(retryAfter) = error {
                    attempt += 1
                    guard let wait = policy.delay(forAttempt: attempt, retryAfter: retryAfter) else { throw error }
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    continue
                }
                if case let .badResponse(code) = error, policy.isRetryable(status: code) {
                    attempt += 1
                    guard let wait = policy.delay(forAttempt: attempt) else { throw error }
                    try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    continue
                }
                throw error
            } catch {
                attempt += 1
                guard policy.isRetryable(error: error), let wait = policy.delay(forAttempt: attempt) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
    }

    private static func get(
        _ url: URL,
        _ headers: [String: String],
        _ session: URLSession,
        byteRange: ClosedRange<Int64>? = nil
    ) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url, timeoutInterval: 30)
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let byteRange {
            request.setValue("bytes=\(byteRange.lowerBound)-\(byteRange.upperBound)", forHTTPHeaderField: "Range")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse {
            if http.statusCode == 429 {
                throw Failure.rateLimited(
                    retryAfterSeconds: RetryPolicy.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                )
            }
            if !(200..<300).contains(http.statusCode) {
                throw Failure.badResponse(http.statusCode)
            }
            if let mime = http.mimeType?.lowercased(), mime.hasPrefix("text/html") {
                throw Failure.notAudio
            }
        }
        return (data, response)
    }
}

public typealias DownloadWorker = SongDownloader
