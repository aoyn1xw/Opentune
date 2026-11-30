import Foundation

/**
 * The integrity checksum of a document's playlist: SHA-256 over a canonical JSON encoding
 * (sorted keys, ISO-8601 dates without fractional seconds, no pretty printing).
 * It detects accidental corruption; it is not a signature.
 */
package enum OpenShareDocumentIntegrity {
    /** The algorithm name written to `OpenShareIntegrity.algorithm`. */
    package static let algorithm = "sha256"

    /** The canonical bytes the digest covers. */
    package static func canonicalData(for playlist: OpenSharePlaylist) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return (try? encoder.encode(playlist)) ?? Data()
    }

    /** SHA-256 over a canonical encoding of the playlist (JSONEncoder with .sortedKeys, ISO-8601 dates, no pretty printing). */
    package static func digest(for playlist: OpenSharePlaylist) -> OpenShareIntegrity {
        OpenShareIntegrity(algorithm: algorithm, digest: OpenShareSHA256.hex(OpenShareSHA256.hash(canonicalData(for: playlist))))
    }

    /** True when the document has no integrity record or its digest matches the playlist. An unknown algorithm doesn't verify. */
    package static func verify(_ document: OpenShareDocument) -> Bool {
        guard let integrity = document.integrity else { return true }
        guard integrity.algorithm.lowercased() == algorithm else { return false }
        return digest(for: document.playlist).digest == integrity.digest.lowercased()
    }
}
