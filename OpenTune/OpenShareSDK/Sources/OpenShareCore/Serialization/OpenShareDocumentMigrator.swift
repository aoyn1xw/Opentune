import Foundation

/**
 * Schema migration for `.openshare` JSON. Works on the raw JSON object before decoding, so
 * documents written by older versions load, and documents from newer versions are read
 * best-effort (unknown keys ignored) with a warning.
 */
package enum OpenShareDocumentMigrator {
    /** Upgrades a raw document object from one schema version to the next. */
    package typealias Migration = @Sendable (inout [String: Any]) throws -> Void

    /** Schema versions this SDK writes or fully understands. */
    package static let supportedVersions: ClosedRange<Int> = 1...OpenShareDocument.currentSchemaVersion

    /** The oldest shape that can still be migrated: the pre-release "version 0" document. */
    package static let oldestMigratableVersion = 0

    /** The migration table: `migrations[n]` upgrades a version-n object to version n + 1. */
    package static let migrations: [Int: Migration] = [
        0: migrateVersion0,
    ]

    /**
     * Parses `.openshare` bytes, applies migrations step by step up to the current version and decodes.
     * A newer `schemaVersion` is decoded best-effort and reported in `warnings`.
     * A missing or wrong `format` throws `OpenShareError.malformedFile`.
     */
    package static func decode(_ data: Data) throws -> (document: OpenShareDocument, warnings: [String]) {
        if Int64(data.count) > OpenShareLimits.maxFileBytes { throw OpenShareError.fileTooLarge(limitBytes: OpenShareLimits.maxFileBytes) }
        var json = data
        if let first = data.first, first == 0xEF || first == 0xFF || first == 0xFE || first == 0x00,
           let text = OpenShareTextDecoding.decode(data)?.text {
            // A byte-order mark or UTF-16: JSON readers want plain UTF-8.
            json = Data(text.utf8)
        }
        let parsed: Any
        do {
            parsed = try JSONSerialization.jsonObject(with: json, options: [])
        } catch {
            throw OpenShareError.malformedFile("it isn't valid JSON (it may be truncated or damaged).")
        }
        guard var object = parsed as? [String: Any] else {
            throw OpenShareError.malformedFile("an Open Share document must be a JSON object.")
        }
        guard let format = object["format"] as? String else {
            throw OpenShareError.malformedFile("it has no “format” key, so it isn't an Open Share document.")
        }
        // "OpenShare" here is the literal on-disk format value every .openshare file must
        // contain, so the message quotes it verbatim — an intentional exception to the
        // "Open Share" user-facing naming rule. Do not "fix" the spelling here.
        guard format == OpenShareDocument.formatName else {
            throw OpenShareError.malformedFile("its format is “\(String(format.prefix(40)))”, not “\(OpenShareDocument.formatName)”.")
        }
        let version = try schemaVersion(of: object)
        var warnings: [String] = []
        let current = OpenShareDocument.currentSchemaVersion
        if version > current {
            warnings.append(
                "This document uses schema version \(version); this version of Open Share understands up to \(current). Newer fields were ignored."
            )
        } else if version < current || object["schemaVersion"] == nil {
            try migrate(&object, from: version)
            do {
                json = try JSONSerialization.data(withJSONObject: object, options: [])
            } catch {
                throw OpenShareError.malformedFile("it couldn't be migrated from schema version \(version).")
            }
            warnings.append("Migrated the document from schema version \(version) to \(current).")
        }
        do {
            return (try decoder().decode(OpenShareDocument.self, from: json), warnings)
        } catch {
            throw OpenShareError.malformedFile(OpenShareCodecSupport.describe(error))
        }
    }

    /** The version a raw document declares: `schemaVersion`, or the pre-release `version` key. */
    package static func schemaVersion(of object: [String: Any]) throws -> Int {
        let raw = object["schemaVersion"] ?? object["version"]
        guard let raw, let number = raw as? NSNumber, !OpenShareCodecSupport.isJSONBoolean(raw) else {
            throw OpenShareError.malformedFile("it has no numeric “schemaVersion”.")
        }
        let value = number.doubleValue
        guard value.isFinite, value == value.rounded(), value >= Double(oldestMigratableVersion), value < 1_000_000 else {
            throw OpenShareError.malformedFile("its “schemaVersion” isn't a supported version number.")
        }
        return Int(value)
    }

    /**
     * Applies [table]'s migrations in order from [version] up to [target]. A missing step throws
     * `OpenShareError.malformedFile`. On success the object's `schemaVersion` is [target].
     */
    package static func migrate(
        _ object: inout [String: Any], from version: Int, to target: Int = OpenShareDocument.currentSchemaVersion,
        using table: [Int: Migration] = OpenShareDocumentMigrator.migrations
    ) throws {
        var current = version
        while current < target {
            guard let step = table[current] else {
                throw OpenShareError.malformedFile("schema version \(current) is too old to be migrated.")
            }
            try step(&object)
            current += 1
            object["schemaVersion"] = current
        }
    }

    /**
     * Version 0 → 1: the top-level `version` key becomes `schemaVersion`; each track's single
     * `"artist": "A, B"` string becomes `"artists": [{"name": "A"}, {"name": "B"}]`; tracks that
     * predate `id` / `position` get them.
     */
    static let migrateVersion0: Migration = { object in
        object.removeValue(forKey: "version")
        object["schemaVersion"] = 1
        guard var playlist = object["playlist"] as? [String: Any] else { return }
        if let tracks = playlist["tracks"] as? [Any] {
            var migrated: [Any] = []
            migrated.reserveCapacity(tracks.count)
            for (index, element) in tracks.enumerated() {
                guard var track = element as? [String: Any] else {
                    migrated.append(element)
                    continue
                }
                if track["artists"] == nil {
                    let names = (track["artist"] as? String)?.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
                    track["artists"] = names.map { ["name": $0] }
                }
                track.removeValue(forKey: "artist")
                if track["id"] == nil { track["id"] = UUID().uuidString }
                if track["position"] == nil { track["position"] = index }
                migrated.append(track)
            }
            playlist["tracks"] = migrated
        }
        if playlist["id"] == nil { playlist["id"] = UUID().uuidString }
        object["playlist"] = playlist
    }

    /** A decoder for `.openshare` JSON: ISO-8601 dates with or without fractional seconds. */
    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = OpenShareCodecSupport.parseISO8601(raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not an ISO-8601 date.")
            }
            return date
        }
        return decoder
    }
}
