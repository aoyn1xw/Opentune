import Foundation

public struct OpenShareValidationIssue: Sendable, Hashable, Codable {
    public enum Severity: String, Sendable, Codable {
        case error, warning
    }

    package var severity: Severity
    public var message: String
    public var path: String?

    public init(severity: Severity, message: String, path: String? = nil) {
        self.severity = severity
        self.message = message
        self.path = path
    }
}

public struct OpenShareValidationReport: Sendable, Hashable {
    package var issues: [OpenShareValidationIssue]

    public init(issues: [OpenShareValidationIssue] = []) {
        self.issues = issues
    }

    public var isValid: Bool { !issues.contains { $0.severity == .error } }
    public var errors: [OpenShareValidationIssue] { issues.filter { $0.severity == .error } }
    public var warnings: [OpenShareValidationIssue] { issues.filter { $0.severity == .warning } }
}

package enum OpenShareDocumentValidator {
    package static let maxReportedIssues = 200

    package static let credentialKeys: Set<String> = [
        "token", "secret", "password", "passwd", "authorization", "refreshtoken", "accesstoken", "idtoken",
        "clientsecret", "apikey", "bearer", "cookie", "sessionid", "session", "auth",
    ]

    private static let credentialValuePatterns: [NSRegularExpression] = {
        let patterns = [
            #"(?i)(?:access_token|refresh_token|id_token|client_secret|code_verifier|api[_-]?key|password|passwd|authorization|bearer|cookie|session(?:_?id)?|secret|token)\s*[:=]\s*[^\s,;\"']{4,}"#,
            #"(?i)\bBearer\s+[A-Za-z0-9\-._~+/]{20,}={0,2}"#,
            #"\b[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\b"#,
            #"\b(?:sk-[A-Za-z0-9]{8,}|gh[pousr]_[A-Za-z0-9]{8,}|xox[baprs]-[A-Za-z0-9-]{8,}|AKIA[0-9A-Z]{16})\b"#,
        ]
        return patterns.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    package static func looksLikeCredentialValue(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return credentialValuePatterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    package static func validate(_ document: OpenShareDocument) -> OpenShareValidationReport {
        validate(document, checkingIntegrity: true)
    }

    package static func requireValid(_ document: OpenShareDocument) throws {
        let errors = validate(document).errors
        if !errors.isEmpty { throw OpenShareError.validationFailed(errors.map(describe)) }
    }

    package static func validate(data: Data) -> OpenShareValidationReport {
        do {
            let decoded = try OpenShareDocumentMigrator.decode(data)
            var report = validate(decoded.document)
            report.issues.append(contentsOf: decoded.warnings.map { OpenShareValidationIssue(severity: .warning, message: $0, path: "schemaVersion") })
            return report
        } catch {
            let message = (error as? OpenShareError)?.userMessage ?? "The file couldn't be read."
            return OpenShareValidationReport(issues: [OpenShareValidationIssue(severity: .error, message: message)])
        }
    }

    package static func isCredentialKey(_ key: String) -> Bool {
        let normalized = String(key.lowercased().unicodeScalars.filter { $0 != "_" && $0 != "-" && $0 != " " && $0 != "." })
        if credentialKeys.contains(normalized) { return true }
        return normalized.hasSuffix("token") || normalized.hasSuffix("secret") || normalized.hasSuffix("password")
    }

    package static func credentialIssues(in document: OpenShareDocument) -> [OpenShareValidationIssue] {
        var collector = Collector()
        checkCredentials(document.playlist.metadata, path: "playlist.metadata", into: &collector)
        for (index, track) in document.playlist.tracks.enumerated() where track.metadata != nil {
            checkCredentials(track.metadata, path: "playlist.tracks[\(index)].metadata", into: &collector)
        }
        checkFreeTextCredentials(document, into: &collector)
        return collector.issues
    }

    private static func checkFreeTextCredentials(_ document: OpenShareDocument, into c: inout Collector) {
        let playlist = document.playlist
        checkCredentialValues(playlist.title, "playlist.title", &c)
        checkCredentialValues(playlist.description, "playlist.description", &c)
        checkCredentialValues(playlist.source.ownerName, "playlist.source.ownerName", &c)
        checkCredentialValues(playlist.metadata, path: "playlist.metadata", into: &c)
        for (index, track) in playlist.tracks.enumerated() {
            let base = "playlist.tracks[\(index)]"
            checkCredentialValues(track.title, "\(base).title", &c)
            checkCredentialValues(track.album?.title, "\(base).album.title", &c)
            for (artistIndex, artist) in track.artists.enumerated() {
                checkCredentialValues(artist.name, "\(base).artists[\(artistIndex)].name", &c)
            }
            checkCredentialValues(track.metadata, path: "\(base).metadata", into: &c)
        }
    }

    private static func checkCredentialValues(_ text: String?, _ path: String, _ c: inout Collector) {
        guard let text, looksLikeCredentialValue(text) else { return }
        c.error("This field looks like it contains a credential; remove it.", path)
    }

    private static func checkCredentialValues(_ metadata: OpenShareMetadata?, path: String, into c: inout Collector, depth: Int = 0) {
        guard let metadata, depth < 32 else { return }
        for key in metadata.keys.sorted() {
            guard let value = metadata[key] else { continue }
            checkCredentialValues(value, path: "\(path).\(String(key.prefix(60)))", into: &c, depth: depth + 1)
        }
    }

    private static func checkCredentialValues(_ value: OpenShareJSONValue, path: String, into c: inout Collector, depth: Int) {
        guard depth < 32 else { return }
        switch value {
        case let .string(text):
            checkCredentialValues(text, path, &c)
        case let .object(object):
            checkCredentialValues(object, path: path, into: &c, depth: depth)
        case let .array(items):
            for (index, item) in items.enumerated() {
                checkCredentialValues(item, path: "\(path)[\(index)]", into: &c, depth: depth + 1)
            }
        default:
            break
        }
    }

    static func describe(_ issue: OpenShareValidationIssue) -> String {
        issue.path.map { "\(issue.message) (\($0))" } ?? issue.message
    }

    static func validate(_ document: OpenShareDocument, checkingIntegrity: Bool) -> OpenShareValidationReport {
        var c = Collector()
        if document.format != OpenShareDocument.formatName {
            c.error("The format must be “\(OpenShareDocument.formatName)”.", "format")
        }
        if document.schemaVersion < OpenShareDocumentMigrator.supportedVersions.lowerBound {
            c.error("Schema version \(document.schemaVersion) isn't valid; the first version is 1.", "schemaVersion")
        } else if document.schemaVersion > OpenShareDocumentMigrator.supportedVersions.upperBound {
            c.warning(
                "Schema version \(document.schemaVersion) is newer than this version of Open Share understands (\(OpenShareDocument.currentSchemaVersion)); newer fields are ignored.",
                "schemaVersion"
            )
        }

        let playlist = document.playlist
        if playlist.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            c.warning("The playlist has no title.", "playlist.title")
        }
        if playlist.tracks.count > OpenShareLimits.maxTracksPerPlaylist {
            c.error("The playlist has \(playlist.tracks.count) tracks; the limit is \(OpenShareLimits.maxTracksPerPlaylist).", "playlist.tracks")
        }
        checkURL(playlist.source.url, "playlist.source.url", &c)
        checkURL(playlist.artwork?.url, "playlist.artwork.url", &c)
        checkCredentials(playlist.metadata, path: "playlist.metadata", into: &c)
        checkFreeTextCredentials(document, into: &c)

        var seen = Set<String>()
        seen.reserveCapacity(playlist.tracks.count)
        var reportedPosition = false
        for (index, track) in playlist.tracks.enumerated() {
            if track.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                c.error("The track has no title.", "playlist.tracks[\(index)].title")
            }
            if track.id.isEmpty {
                c.error("The track has no id.", "playlist.tracks[\(index)].id")
            } else if !seen.insert(track.id).inserted {
                c.error("The track id is used by more than one track.", "playlist.tracks[\(index)].id")
            }
            if track.position != index, !reportedPosition {
                reportedPosition = true
                c.error("Track positions must match the order of the tracks (found \(track.position), expected \(index)).", "playlist.tracks[\(index)].position")
            }
            if let duration = track.durationMs, duration < 0 {
                c.error("The duration is negative.", "playlist.tracks[\(index)].durationMs")
            }
            if let isrc = track.isrc, !OpenShareCodecSupport.isISRCShaped(isrc) {
                c.warning("The ISRC isn't 12 letters and digits.", "playlist.tracks[\(index)].isrc")
            }
            if let disc = track.discNumber, disc < 0 { c.warning("The disc number is negative.", "playlist.tracks[\(index)].discNumber") }
            if let number = track.trackNumber, number < 0 { c.warning("The track number is negative.", "playlist.tracks[\(index)].trackNumber") }
            if track.sourceURL != nil { checkURL(track.sourceURL, "playlist.tracks[\(index)].sourceURL", &c) }
            if let artwork = track.artwork { checkURL(artwork.url, "playlist.tracks[\(index)].artwork.url", &c) }
            if track.metadata != nil { checkCredentials(track.metadata, path: "playlist.tracks[\(index)].metadata", into: &c) }
        }

        if checkingIntegrity, let integrity = document.integrity, !OpenShareDocumentIntegrity.verify(document) {
            if integrity.algorithm.lowercased() != OpenShareDocumentIntegrity.algorithm {
                c.error("The integrity algorithm “\(String(integrity.algorithm.prefix(20)))” isn't supported.", "integrity.algorithm")
            } else {
                c.error("The integrity digest doesn't match the playlist; the document was changed or damaged.", "integrity.digest")
            }
        }
        return OpenShareValidationReport(issues: c.finished())
    }

    private static func checkURL(_ url: URL?, _ path: String, _ c: inout Collector) {
        guard let url else { return }
        guard OpenShareCodecSupport.isHTTP(url) else {
            let scheme = url.scheme.map { "“\(String($0.prefix(20))):”" } ?? "no scheme"
            c.error("Only http and https URLs are allowed (found \(scheme)).", path)
            return
        }
        if url.user != nil || url.password != nil {
            c.error("URLs must not contain a user name or password.", path)
        }
    }

    private static func checkCredentials(_ metadata: OpenShareMetadata?, path: String, into c: inout Collector, depth: Int = 0) {
        guard let metadata, depth < 32 else { return }
        for key in metadata.keys.sorted() {
            guard let value = metadata[key] else { continue }
            let keyPath = "\(path).\(String(key.prefix(60)))"
            if isCredentialKey(key) {
                c.error("Documents must not contain credentials; remove this key.", keyPath)
            }
            checkCredentials(value, path: keyPath, into: &c, depth: depth + 1)
        }
    }

    private static func checkCredentials(_ value: OpenShareJSONValue, path: String, into c: inout Collector, depth: Int) {
        guard depth < 32 else { return }
        switch value {
        case let .object(object):
            checkCredentials(object, path: path, into: &c, depth: depth)
        case let .array(items):
            for (index, item) in items.enumerated() {
                checkCredentials(item, path: "\(path)[\(index)]", into: &c, depth: depth + 1)
            }
        default:
            break
        }
    }

    private struct Collector {
        var issues: [OpenShareValidationIssue] = []
        var dropped = 0

        mutating func error(_ message: String, _ path: String?) { add(.error, message, path) }
        mutating func warning(_ message: String, _ path: String?) { add(.warning, message, path) }

        private mutating func add(_ severity: OpenShareValidationIssue.Severity, _ message: String, _ path: String?) {
            if issues.count >= OpenShareDocumentValidator.maxReportedIssues, severity == .warning || issues.count >= OpenShareDocumentValidator.maxReportedIssues * 2 {
                dropped += 1
                return
            }
            issues.append(OpenShareValidationIssue(severity: severity, message: message, path: path))
        }

        func finished() -> [OpenShareValidationIssue] {
            guard dropped > 0 else { return issues }
            return issues + [OpenShareValidationIssue(severity: .warning, message: "\(dropped) more issue\(dropped == 1 ? " was" : "s were") left out.", path: nil)]
        }
    }
}
