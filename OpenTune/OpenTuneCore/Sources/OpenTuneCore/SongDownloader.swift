import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/**
 * Saves a song's audio file for listening offline. YouTube slows a stream
 * fetched in one request to the speed it plays at, so the file is fetched in
 * pieces with its `range` parameter, as the Android app does.
 */
public enum SongDownloader {
    public enum Failure: Error, CustomStringConvertible, Sendable {
        /** Only an HLS manifest was offered: a list of pieces, not a file to keep. */
        case notAFile
        case badResponse(Int)
        case empty
        case incomplete(written: Int64, expected: Int64)

        public var description: String {
            switch self {
            case .notAFile: return "This song can't be saved on this phone."
            case let .badResponse(code): return "The download stopped (HTTP \(code))."
            case .empty: return "The download came back empty."
            case let .incomplete(written, expected):
                return "The download stopped early (\(written) of \(expected) bytes)."
            }
        }
    }

    /** How much each request fetches. */
    public static let pieceSize: Int64 = 2 << 20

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

    /**
     * Fetches [stream] into [file], replacing what was there, and returns its
     * size. [progress] goes from 0 to 1 as the pieces come in. A half-fetched
     * file is deleted when it fails or is cancelled.
     */
    @discardableResult
    public static func fetch(
        _ stream: Innertube.Stream, to file: URL, session: URLSession = .shared,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> Int64 {
        guard !stream.isHLS else { throw Failure.notAFile }
        let partial = file.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partial)
        guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        do {
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            var written: Int64 = 0
            if let total = resolvedContentLength(for: stream) {
                while written < total {
                    try Task.checkCancellation()
                    let end = min(written + pieceSize, total) - 1
                    let range = written...end
                    let (data, _) = try await get(url(stream.url, range: range), stream.headers, session)
                    if data.isEmpty { break }
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    progress(min(1, Double(written) / Double(total)))
                }
                if written > 0, written < total {
                    throw Failure.incomplete(written: written, expected: total)
                }
            } else {
                // googlevideo.com rejects un-ranged GETs with 403; probe with a Range header
                // so 206 responses reveal the total length while 200 responses still work.
                var total: Int64?
                repeat {
                    try Task.checkCancellation()
                    let end = written + pieceSize - 1
                    let (data, response) = try await get(
                        stream.url,
                        stream.headers,
                        session,
                        byteRange: written...end
                    )
                    if let http = response as? HTTPURLResponse,
                       http.statusCode == 206,
                       let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
                       let parsedTotal = parseContentRangeTotal(contentRange) {
                        total = parsedTotal
                    }
                    if data.isEmpty { break }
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
            try? handle.close()
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: partial, to: file)
            return written
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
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
