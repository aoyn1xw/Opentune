import Foundation

package enum OpenShareDocumentIntegrity {
    package static let algorithm = "sha256"

    package static func canonicalData(for playlist: OpenSharePlaylist) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "Infinity", negativeInfinity: "-Infinity", nan: "NaN")
        return (try? encoder.encode(playlist)) ?? Data()
    }

    package static func digest(for playlist: OpenSharePlaylist) -> OpenShareIntegrity {
        OpenShareIntegrity(algorithm: algorithm, digest: OpenShareSHA256.hex(OpenShareSHA256.hash(canonicalData(for: playlist))))
    }

    package static func verify(_ document: OpenShareDocument) -> Bool {
        guard let integrity = document.integrity else { return true }
        guard integrity.algorithm.lowercased() == algorithm else { return false }
        return digest(for: document.playlist).digest == integrity.digest.lowercased()
    }
}
