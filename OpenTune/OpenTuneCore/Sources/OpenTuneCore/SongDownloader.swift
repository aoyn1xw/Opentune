import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Saves a song's audio file for listening offline. YouTube slows a stream
 * fetched in one request to the speed it plays at, so the file is fetched in
 * pieces with its `range` parameter, as the Android app does.
 *
 * A failed fetch keeps its partial file so the next attempt resumes from
 * where it stopped instead of starting over; the partial is deleted only
 * when the download is cancelled or the bytes prove unusable.
 */
public enum SongDownloader {
    public enum Failure: Error, CustomStringConvertible, Sendable {
        /** Only an HLS manifest was offered: a list of pieces, not a file to keep. */
        case notAFile
        case badResponse(Int)
        /** Throttled; how long the server asked to wait, if it said. */
        case rateLimited(retryAfterSeconds: TimeInterval?)
        case empty
        case incomplete(written: Int64, expected: Int64)
        /** The bytes aren't audio: an error page, or a file too short to be a song. */
        case notAudio

        public var description: String {
            switch self {
            case .notAFile: return "This song can't be saved on this phone."
            case let .badResponse(code): return "The download stopped (HTTP \(code))."
            case let .rateLimited(seconds): return seconds.map { "The download was throttled (wait \($0) seconds)." } ?? "The download was throttled."
            case .empty: return "The download came back empty."
            case let .incomplete(written, expected):
                return "The download stopped early (\(written) of \(expected) bytes)."
            case .notAudio: return "The download didn't contain audio."
            }
        }

        /** A 403: the stream URL expired or is no longer usable. */
        var isForbidden: Bool {
            if case .badResponse(403) = self { return true }
            return false
        }

        /** A 416: the requested range is past the end of the file. */
        var isRangeNotSatisfiable: Bool {
            if case .badResponse(416) = self { return true }
            return false
        }
    }

    /**
     * Shared with the caller while a fetch is running: flipping
     * `deletePartialOnCancel` to false turns a cancellation into a pause —
     * the partial file is kept so the download can resume later.
     */
    public final class Cancellation: @unchecked Sendable {
        public var deletePartialOnCancel = true
        public init() {}
    }

    /** How much each request fetches. */
    public static let pieceSize: Int64 = 2 << 20
    /** A file shorter than this can't be a song; it must be an error body. */
    private static let minimumAudioBytes: Int64 = 1024
    /** A fresh stream URL is resolved at most this many times per fetch. */
    private static let maxStreamReResolutions = 2

    /** The byte ranges, first and last byte included, a file of [total] bytes is fetched in. */
    public static func ranges(total: Int64, piece: Int64 = pieceSize) -> [ClosedRange<Int64>] {
        guard total > 0, piece > 0 else { return [] }
        return stride(from: Int64(0), to: total, by: Int(piece)).map { $0...min($0 + piece, total) - 1 }
    }

    /** [base] with its `range` parameter set to [range], replacing one already there. */
    public static func url(_ base: URL, range: ClosedRange<Int64>) -> URL {
        guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return base }
        var items = (parts.queryItems ?? []).filter { $0.name != "range" }
        items.append(URLQueryItem(name: "range", value: "\(range.lowerBound)-\(range.upperBound)"))
        parts.queryItems = items
        return parts.url ?? base
    }

    /** The file extension for a downloaded stream, from its MIME type. */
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

    /**
     * Fetches [stream] into [file], replacing what was there, and returns its
     * size. [progress] goes from 0 to 1 as the pieces come in.
     *
     * A partial file from an earlier attempt is resumed, not refetched.
     * Each piece is retried with backoff; a 403 (the stream URL expired)
     * asks [resolveFreshStream] for a new URL and continues from the bytes
     * already written. A failed fetch keeps the partial file; only a
     * cancellation (when [cancellation] says so) or unusable bytes delete it.
     */
    @discardableResult
    public static func fetch(
        _ stream: Innertube.Stream, to file: URL, session: URLSession = .shared,
        progress: @Sendable (Double) -> Void = { _ in },
        resolveFreshStream: (@Sendable () async throws -> Innertube.Stream)? = nil,
        cancellation: Cancellation = Cancellation()
    ) async throws -> Int64 {
        guard !stream.isHLS else { throw Failure.notAFile }
        var stream = stream
        let partial = file.appendingPathExtension("part")
        var total = resolvedContentLength(for: stream)
        var written = existingPartialSize(at: partial)
        if let total, written >= total {
            // A partial at least as long as the file can't be trusted as its
            // prefix; start over rather than adopt bytes we didn't verify.
            try? FileManager.default.removeItem(at: partial)
            written = 0
        }
        if written == 0, !FileManager.default.fileExists(atPath: partial.path) {
            guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        }
        var reResolutions = 0
        do {
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            if written > 0 { try handle.seek(toOffset: UInt64(written)) }

            // A fresh stream for the same recording should be the same file.
            // When it isn't (a different length), the partial isn't a prefix
            // of it, so the download restarts from zero with the new URL.
            func adoptFreshStream(_ fresh: Innertube.Stream) throws {
                if let freshTotal = resolvedContentLength(for: fresh), let existingTotal = total, freshTotal != existingTotal {
                    try handle.truncate(atOffset: 0)
                    try handle.seek(toOffset: 0)
                    written = 0
                    total = freshTotal
                } else if let freshTotal = resolvedContentLength(for: fresh) {
                    total = freshTotal
                }
                stream = fresh
            }

            if total != nil {
                // `while let` re-binds the total every iteration: a fresh
                // stream can change it mid-download (see adoptFreshStream).
                while let total = total, written < total {
                    try Task.checkCancellation()
                    let end = min(written + pieceSize, total) - 1
                    let range = written...end
                    let data: Data
                    let response: URLResponse
                    do {
                        (data, response) = try await getWithRetry(url(stream.url, range: range), stream.headers, session)
                    } catch let error as Failure where error.isForbidden {
                        guard let resolveFreshStream, reResolutions < maxStreamReResolutions else { throw error }
                        reResolutions += 1
                        try await adoptFreshStream(resolveFreshStream())
                        continue
                    }
                    if data.isEmpty { break }
                    if let http = response as? HTTPURLResponse, http.statusCode == 200, written > 0 {
                        // The server ignored the range and sent the whole file
                        // from byte 0: it replaces the partial, it isn't appended to it.
                        try handle.truncate(atOffset: 0)
                        try handle.seek(toOffset: 0)
                        written = 0
                    }
                    if written == 0, looksLikeErrorBody(data) { throw Failure.notAudio }
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    progress(min(1, Double(written) / Double(total)))
                }
                if let total, written > 0, written < total {
                    throw Failure.incomplete(written: written, expected: total)
                }
            } else {
                // googlevideo.com rejects un-ranged GETs with 403; probe with a Range header
                // so 206 responses reveal the total length while 200 responses still work.
                repeat {
                    try Task.checkCancellation()
                    let end = written + pieceSize - 1
                    let data: Data
                    let response: URLResponse
                    do {
                        (data, response) = try await getWithRetry(
                            stream.url, stream.headers, session, byteRange: written...end
                        )
                    } catch let error as Failure where error.isForbidden {
                        guard let resolveFreshStream, reResolutions < maxStreamReResolutions else { throw error }
                        reResolutions += 1
                        try await adoptFreshStream(resolveFreshStream())
                        continue
                    } catch let error as Failure where error.isRangeNotSatisfiable {
                        // Ranged past the end of the file: what was written is all there is.
                        if written > 0 { break }
                        throw error
                    }
                    if let http = response as? HTTPURLResponse,
                       http.statusCode == 206,
                       let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                       let parsedTotal = parseContentRangeTotal(contentRange) {
                        total = parsedTotal
                    } else if let http = response as? HTTPURLResponse, http.statusCode == 200, written > 0 {
                        // The server ignored the Range header: this is the whole file.
                        try handle.truncate(atOffset: 0)
                        try handle.seek(toOffset: 0)
                        written = 0
                    }
                    if data.isEmpty { break }
                    if written == 0, looksLikeErrorBody(data) { throw Failure.notAudio }
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    if let total, total > 0 {
                        progress(min(1, Double(written) / Double(total)))
                    } else {
                        progress(1)
                        break
                    }
                } while total.map { written < $0 } ?? false
                if let total, written > 0, written < total {
                    throw Failure.incomplete(written: written, expected: total)
                }
            }
            guard written > 0 else { throw Failure.empty }
            guard written >= minimumAudioBytes else { throw Failure.notAudio }
            // The bytes must look like audio, not an error page the server
            // sent with HTTP 200. This also catches a resumed partial that
            // turned out to be an error body from an earlier attempt.
            try handle.seek(toOffset: 0)
            let prefix = handle.readData(ofLength: 16)
            guard !looksLikeErrorBody(prefix) else { throw Failure.notAudio }
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: partial, to: file)
            return written
        } catch is CancellationError {
            if cancellation.deletePartialOnCancel {
                try? FileManager.default.removeItem(at: partial)
            }
            throw CancellationError()
        } catch let error as Failure {
            switch error {
            case .notAudio, .notAFile:
                // Unusable bytes: retrying would fetch the same thing.
                try? FileManager.default.removeItem(at: partial)
            default:
                break
            }
            throw error
        } catch {
            // Any other failure keeps the partial file for the next attempt.
            throw error
        }
    }

    /** Bytes already written to a partial file, 0 when there isn't one. */
    private static func existingPartialSize(at partial: URL) -> Int64 {
        guard let size = try? FileManager.default.attributesOfItem(atPath: partial.path)[.size] as? NSNumber else { return 0 }
        return max(0, size.int64Value)
    }

    /**
     * True when [data] starts like an error page rather than audio: HTML
     * (`<…`) or JSON (`{…` / `[…`). Real audio (MP4, MP3, AAC, Ogg, FLAC,
     * WAV) never starts with those bytes.
     */
    private static func looksLikeErrorBody(_ data: Data) -> Bool {
        var index = data.startIndex
        // Skip a UTF-8 byte-order mark and leading whitespace.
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
        return first == 0x3C || first == 0x7B || first == 0x5B // '<', '{', '['
    }

    private static func resolvedContentLength(for stream: Innertube.Stream) -> Int64? {
        if let length = stream.contentLength, length > 0 { return length }
        if let items = URLComponents(url: stream.url, resolvingAgainstBaseURL: false)?.queryItems,
           let clen = items.first(where: { $0.name == "clen" })?.value,
           let length = Int64(clen), length > 0 {
            return length
        }
        return nil
    }

    private static func parseContentRangeTotal(_ header: String) -> Int64? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        let suffix = header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        guard let total = Int64(suffix), total > 0 else { return nil }
        return total
    }

    /**
     * One piece fetch, retried with `RetryPolicy.download` backoff for
     * throttling, server trouble and dropped connections. A 403 is never
     * retried here — the caller re-resolves the stream URL instead.
     */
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
                if error.isForbidden { throw error }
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
                throw Failure.badResponse(http.statusCode)
            }
        }
        return (data, response)
    }
}
