import Foundation
import os

public enum OpenTuneLog {
    public static let subsystem = "com.opentune.ios"

    public static let playback = Logger(subsystem: subsystem, category: "playback")
    public static let cache = Logger(subsystem: subsystem, category: "cache")
    public static let downloads = Logger(subsystem: subsystem, category: "downloads")
    public static let network = Logger(subsystem: subsystem, category: "network")
    public static let intelligence = Logger(subsystem: subsystem, category: "intelligence")
    public static let background = Logger(subsystem: subsystem, category: "background")
    public static let ui = Logger(subsystem: subsystem, category: "ui")
    public static let diagnostics = Logger(subsystem: subsystem, category: "diagnostics")

    public static func redact(_ text: String) -> String {
        guard !text.isEmpty else { return text }
        var out = text
        if let schemeRange = out.range(of: "://") {
            let prefixEnd = out[..<schemeRange.lowerBound].lastIndex(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" })
            let start = prefixEnd.map { out.index(after: $0) } ?? out.startIndex
            let tail = out[schemeRange.upperBound...]
            let end = tail.firstIndex(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" || $0 == ")" || $0 == "]" }) ?? out.endIndex
            if let url = URL(string: String(out[start..<end])), let host = url.host {
                out.replaceSubrange(start..<end, with: "\(url.scheme ?? "https")://\(host)/<redacted>")
            }
        }
        return out
    }
}
