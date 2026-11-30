import Foundation
import XCTest
@testable import OpenShareCore

final class ValidationAndMigrationTests: XCTestCase {
    private func document(_ tracks: [OpenShareTrack], title: String = "T") -> OpenShareDocument {
        OpenShareDocument(playlist: OpenSharePlaylist(id: "p", title: title, source: OpenShareSource(provider: .file), tracks: tracks))
    }

    private func paths(_ issues: [OpenShareValidationIssue]) -> [String] { issues.compactMap(\.path) }

    func testValidDocumentPasses() throws {
        var valid = SerializationFixtures.richDocument()
        valid.integrity = OpenShareDocumentIntegrity.digest(for: valid.playlist)
        let report = OpenShareDocumentValidator.validate(valid)
        XCTAssertTrue(report.isValid)
        XCTAssertEqual(report.issues, [])
        XCTAssertNoThrow(try OpenShareDocumentValidator.requireValid(valid))
        let encoded = try SerializationFixtures.encode(valid, .openShare)
        XCTAssertEqual(OpenShareDocumentValidator.validate(data: encoded.data).issues, [])
    }

    func testStructuralErrors() {
        let tracks = [
            OpenShareTrack(id: "a", title: "One", position: 0),
            OpenShareTrack(id: "a", title: "Two", position: 1),
            OpenShareTrack(id: "c", title: "  ", position: 2),
            OpenShareTrack(id: "d", title: "Four", durationMs: -5, isrc: "NOPE", position: 7),
            OpenShareTrack(id: "", title: "Five", position: 4),
        ]
        var doc = document(tracks, title: " ")
        doc.format = "Something"
        doc.schemaVersion = 0
        let report = OpenShareDocumentValidator.validate(doc)
        XCTAssertFalse(report.isValid)
        XCTAssertEqual(Set(paths(report.errors)), [
            "format", "schemaVersion", "playlist.tracks[1].id", "playlist.tracks[2].title", "playlist.tracks[3].position",
            "playlist.tracks[3].durationMs", "playlist.tracks[4].id",
        ])
        XCTAssertEqual(Set(paths(report.warnings)), ["playlist.title", "playlist.tracks[3].isrc"])
        XCTAssertEqual(report.errors.count + report.warnings.count, report.issues.count)

        XCTAssertThrowsError(try OpenShareDocumentValidator.requireValid(doc)) { error in
            guard case let .validationFailed(messages) = error as? OpenShareError else { return XCTFail("\(error)") }
            XCTAssertEqual(messages.count, report.errors.count)
            XCTAssertTrue(messages.contains { $0.contains("playlist.tracks[1].id") })
        }
        // Positions out of order are fixed by the model's normalization helper.
        XCTAssertFalse(paths(OpenShareDocumentValidator.validate(document(doc.playlist.renumbered().tracks)).errors).contains { $0.hasSuffix(".position") })
    }

    func testURLSchemes() throws {
        var doc = document([
            OpenShareTrack(id: "a", title: "One", sourceURL: URL(string: "file:///etc/passwd"), position: 0),
            OpenShareTrack(id: "b", title: "Two", sourceURL: URL(string: "javascript:alert(1)"), artwork: OpenShareArtwork(url: URL(string: "data:image/png;base64,AAAA")!), position: 1),
            OpenShareTrack(id: "c", title: "Three", sourceURL: URL(string: "HTTPS://example.com/ok"), artwork: OpenShareArtwork(url: URL(string: "http://example.com/a.png")!), position: 2),
            OpenShareTrack(id: "d", title: "Four", sourceURL: URL(string: "https://user:pw@example.com/x"), position: 3),
        ])
        doc.playlist.source.url = URL(string: "ftp://example.com/list")
        doc.playlist.artwork = OpenShareArtwork(url: try XCTUnwrap(URL(string: "relative/path.png")))
        let report = OpenShareDocumentValidator.validate(doc)
        XCTAssertEqual(Set(paths(report.errors)), [
            "playlist.source.url", "playlist.artwork.url", "playlist.tracks[0].sourceURL", "playlist.tracks[1].sourceURL",
            "playlist.tracks[1].artwork.url", "playlist.tracks[3].sourceURL",
        ])
        XCTAssertTrue(report.errors.contains { $0.message.contains("“javascript:”") })
        XCTAssertFalse(report.errors.contains { $0.message.contains("pw") }, "messages never echo credentials")
    }

    func testCredentialKeys() {
        for key in ["token", "secret", "password", "authorization", "refresh_token", "access_token", "Access-Token", "accessToken", "client_secret", "Authorization", "spotifyRefreshToken"] {
            XCTAssertTrue(OpenShareDocumentValidator.isCredentialKey(key), key)
        }
        for key in ["note", "mood", "tokens_used_count", "secretary", "passwordless_hint", "author", "tokenizer"] {
            XCTAssertFalse(OpenShareDocumentValidator.isCredentialKey(key), key)
        }
        var doc = document([OpenShareTrack(id: "a", title: "One", position: 0, metadata: ["deep": .array([.object(["Password": .string("hunter2")])])])])
        doc.playlist.metadata = ["token": .string("abc"), "fine": .string("token")]
        let report = OpenShareDocumentValidator.validate(doc)
        XCTAssertEqual(paths(report.errors), ["playlist.metadata.token", "playlist.tracks[0].metadata.deep[0].Password"])
        XCTAssertEqual(OpenShareDocumentValidator.credentialIssues(in: doc), report.errors)
        XCTAssertFalse(report.issues.contains { $0.message.contains("hunter2") || $0.message.contains("abc") })
        XCTAssertEqual(OpenShareDocumentValidator.credentialIssues(in: SerializationFixtures.richDocument()), [])
    }

    func testIntegrityAndVersionRules() {
        var doc = SerializationFixtures.richDocument()
        doc.integrity = OpenShareIntegrity(digest: String(repeating: "0", count: 64))
        XCTAssertEqual(paths(OpenShareDocumentValidator.validate(doc).errors), ["integrity.digest"])
        doc.integrity = OpenShareIntegrity(algorithm: "crc32", digest: "x")
        XCTAssertEqual(paths(OpenShareDocumentValidator.validate(doc).errors), ["integrity.algorithm"])
        doc.integrity = nil
        doc.schemaVersion = 9
        let newer = OpenShareDocumentValidator.validate(doc)
        XCTAssertTrue(newer.isValid, "a newer schema version is read, with a warning")
        XCTAssertEqual(paths(newer.warnings), ["schemaVersion"])
    }

    func testTooManyTracksAndIssueCap() {
        let many = (0...OpenShareLimits.maxTracksPerPlaylist).map { OpenShareTrack(id: "t\($0)", title: "", position: $0) }
        let report = OpenShareDocumentValidator.validate(document(many))
        XCTAssertTrue(paths(report.errors).contains("playlist.tracks"))
        XCTAssertLessThanOrEqual(report.issues.count, OpenShareDocumentValidator.maxReportedIssues * 2 + 1)
        XCTAssertTrue(report.issues.last?.message.contains("left out") ?? false)
    }

    func testValidateDataReportsUnreadableFiles() {
        let report = OpenShareDocumentValidator.validate(data: Data("{\"format\":\"OpenShare\",".utf8))
        XCTAssertFalse(report.isValid)
        XCTAssertEqual(report.errors.count, 1)
        XCTAssertFalse(OpenShareDocumentValidator.validate(data: Data()).isValid)
        XCTAssertFalse(OpenShareDocumentValidator.validate(data: Data("{\"schemaVersion\":1}".utf8)).isValid)
    }

    // MARK: - Migration

    static let version0 = """
    {"format":"OpenShare","version":0,"exportedAt":"2022-03-04T05:06:07Z",
     "playlist":{"title":"Old","source":{"provider":"spotify"},"tracks":[
       {"id":"x1","title":"One","artist":"A, B","position":0,"durationMs":1000},
       {"title":"Two","artist":"Solo"},
       {"title":"Three"}]}}
    """

    func testMigrationFromVersion0() throws {
        let decoded = try OpenShareDocumentMigrator.decode(Data(Self.version0.utf8))
        XCTAssertEqual(decoded.document.schemaVersion, 1)
        XCTAssertEqual(decoded.document.format, "OpenShare")
        XCTAssertEqual(decoded.document.playlist.title, "Old")
        XCTAssertEqual(decoded.document.playlist.source.provider, .spotify)
        let tracks = decoded.document.playlist.tracks
        XCTAssertEqual(tracks.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(tracks.map { $0.artists.map(\.name) }, [["A", "B"], ["Solo"], []])
        XCTAssertEqual(tracks[0].id, "x1")
        XCTAssertEqual(tracks[0].durationMs, 1000)
        XCTAssertEqual(tracks.map(\.position), [0, 1, 2])
        XCTAssertEqual(Set(tracks.map(\.id)).count, 3)
        XCTAssertTrue(decoded.warnings.contains { $0.contains("Migrated") && $0.contains("0") })

        // The same file through the public entry points.
        let file = try OpenShareSerialization.decode(Data(Self.version0.utf8), filename: "old.openshare")
        XCTAssertEqual(file.format, .openShare)
        XCTAssertEqual(file.documents.first?.playlist.tracks.first?.artists.map(\.name), ["A", "B"])
        XCTAssertTrue(OpenShareDocumentValidator.validate(data: Data(Self.version0.utf8)).isValid)
        // Re-encoding writes the current version.
        let rewritten = SerializationFixtures.text(try SerializationFixtures.encode(try XCTUnwrap(file.documents.first), .openShare))
        XCTAssertTrue(rewritten.contains("\"schemaVersion\" : 1"))
        XCTAssertFalse(rewritten.contains("\"version\""))
        XCTAssertFalse(rewritten.contains("\"artist\""))
    }

    func testMigrationTableIsAppliedStepByStep() throws {
        XCTAssertEqual(OpenShareDocumentMigrator.supportedVersions, 1...OpenShareDocument.currentSchemaVersion)
        XCTAssertEqual(OpenShareDocumentMigrator.migrations.keys.sorted(), [0])

        var object: [String: Any] = ["format": "OpenShare", "version": 0, "playlist": ["tracks": [["title": "T", "artist": "X , Y,"]]]]
        try OpenShareDocumentMigrator.migrate(&object, from: 0)
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertNil(object["version"])
        let track = try XCTUnwrap(((object["playlist"] as? [String: Any])?["tracks"] as? [[String: Any]])?.first)
        XCTAssertEqual(track["artists"] as? [[String: String]], [["name": "X"], ["name": "Y"]])
        XCTAssertNil(track["artist"])
        XCTAssertEqual(track["position"] as? Int, 0)

        // A longer chain with a custom table: every step runs once, in order.
        var chain: [String: Any] = ["log": ""]
        let table: [Int: OpenShareDocumentMigrator.Migration] = [
            3: { $0["log"] = ($0["log"] as? String ?? "") + "3" },
            4: { $0["log"] = ($0["log"] as? String ?? "") + "4" },
            5: { $0["log"] = ($0["log"] as? String ?? "") + "5" },
        ]
        try OpenShareDocumentMigrator.migrate(&chain, from: 3, to: 6, using: table)
        XCTAssertEqual(chain["log"] as? String, "345")
        XCTAssertEqual(chain["schemaVersion"] as? Int, 6)

        var untouched: [String: Any] = ["schemaVersion": 6]
        try OpenShareDocumentMigrator.migrate(&untouched, from: 6, to: 6, using: table)
        XCTAssertEqual(untouched.count, 1)

        var gap: [String: Any] = [:]
        XCTAssertThrowsError(try OpenShareDocumentMigrator.migrate(&gap, from: 2, to: 6, using: table)) { error in
            XCTAssertTrue((error as? OpenShareError).map(self.isMalformed) ?? false)
        }
    }

    func testNewerSchemaVersionIsReadBestEffortWithAWarning() throws {
        let json = """
        {"format":"OpenShare","schemaVersion":7,"exportedAt":"2030-01-01T00:00:00Z","futureTopLevel":{"x":[1,2,3]},
         "playlist":{"id":"p","title":"From the future","source":{"provider":"file","futureField":true},"mood":"new",
           "tracks":[{"id":"a","title":"One","artists":[{"name":"A","futureArtistField":1}],"position":0,"hologram":{"url":"x"}}]}}
        """
        let decoded = try OpenShareDocumentMigrator.decode(Data(json.utf8))
        XCTAssertEqual(decoded.document.schemaVersion, 7)
        XCTAssertEqual(decoded.document.playlist.tracks.map(\.title), ["One"])
        XCTAssertEqual(decoded.warnings.count, 1)
        XCTAssertTrue(decoded.warnings[0].contains("schema version 7"))

        let file = try OpenShareSerialization.decode(Data(json.utf8), filename: "future.openshare")
        XCTAssertEqual(file.documents.first?.playlist.title, "From the future")
        XCTAssertEqual(file.warnings.filter { $0.contains("schema version 7") }.count, 1)
        let report = OpenShareDocumentValidator.validate(data: Data(json.utf8))
        XCTAssertTrue(report.isValid)
        XCTAssertFalse(report.warnings.isEmpty)
    }

    func testMigratorRejectsBadVersionsAndFormats() {
        func decode(_ json: String) throws -> OpenShareDocument { try OpenShareDocumentMigrator.decode(Data(json.utf8)).document }
        let body = "\"exportedAt\":\"2024-01-01T00:00:00Z\",\"playlist\":{\"id\":\"p\",\"title\":\"T\",\"source\":{\"provider\":\"file\"},\"tracks\":[]}"
        XCTAssertNoThrow(try decode("{\"format\":\"OpenShare\",\"schemaVersion\":1,\(body)}"))
        for bad in [
            "{\"schemaVersion\":1,\(body)}",
            "{\"format\":\"openshare\",\"schemaVersion\":1,\(body)}",
            "{\"format\":42,\"schemaVersion\":1,\(body)}",
            "{\"format\":\"OpenShare\",\(body)}",
            "{\"format\":\"OpenShare\",\"schemaVersion\":\"1\",\(body)}",
            "{\"format\":\"OpenShare\",\"schemaVersion\":true,\(body)}",
            "{\"format\":\"OpenShare\",\"schemaVersion\":-1,\(body)}",
            "{\"format\":\"OpenShare\",\"schemaVersion\":1.5,\(body)}",
            "{\"format\":\"OpenShare\",\"schemaVersion\":1,\"exportedAt\":\"yesterday\",\"playlist\":{\"id\":\"p\",\"title\":\"T\",\"source\":{\"provider\":\"file\"},\"tracks\":[]}}",
            "[]", "", "not json",
        ] {
            assertThrowsOpenShareError(try decode(bad), isMalformed)
        }
    }
}
