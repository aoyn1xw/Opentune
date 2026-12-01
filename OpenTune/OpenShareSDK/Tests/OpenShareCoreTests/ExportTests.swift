import Foundation
import Testing
@testable import OpenShareCore

@Suite struct ExportTests {
    static func samplePlaylist() -> OpenSharePlaylist {
        func track(_ index: Int, _ title: String, _ artist: String, seconds: Int, isrc: String) -> OpenShareTrack {
            OpenShareTrack(
                id: "t\(index)", title: title, artists: [OpenShareArtist(name: artist)],
                album: OpenShareAlbum(title: "Album \(artist)"), durationMs: Int64(seconds) * 1000, isrc: isrc,
                sourceID: "src-\(title.lowercased())", sourceURL: URL(string: "https://example.com/track/\(index)"),
                artwork: OpenShareArtwork(url: URL(string: "https://example.com/art/\(index).jpg")!, width: 600, height: 600),
                position: index, identifiers: [OpenShareIdentifier(provider: .library, value: "cat-\(title.lowercased())")]
            )
        }
        return OpenSharePlaylist(
            id: "playlist-1", title: "Road Trip", description: "Songs for the drive",
            source: OpenShareSource(provider: .library, playlistID: "pl-1", url: URL(string: "https://example.com/pl/1"), ownerName: "Dylan"),
            artwork: OpenShareArtwork(url: URL(string: "https://example.com/art/cover.jpg")!),
            tracks: [
                track(0, "Alpha", "One", seconds: 181, isrc: "USAAA0000001"),
                track(1, "Beta", "Two", seconds: 202, isrc: "USAAA0000002"),
                track(2, "Alpha", "One", seconds: 181, isrc: "USAAA0000001"),
                track(3, "Gamma, \"Delta\"", "Three", seconds: 240, isrc: "USAAA0000003"),
                track(4, "Alpha", "One", seconds: 181, isrc: "USAAA0000001"),
            ]
        )
    }

    @Test(arguments: OpenShareExportFormat.allCases)
    func roundTripKeepsOrderDuplicatesAndSupportedFields(_ export: OpenShareExportFormat) throws {
        let playlist = Self.samplePlaylist()
        let bundle = OpenShareExporter.export([playlist], format: export.format)
        #expect(bundle.failures.isEmpty)
        let file = try #require(bundle.files.first)
        #expect(file.suggestedFilename.hasSuffix(".\(export.fileExtension)"))
        #expect(file.lossReport.omittedTrackCount == 0)

        let decoded = try OpenShareSerialization.decode(file.data, filename: file.suggestedFilename)
        #expect(decoded.format == export.format)
        let result = try #require(decoded.documents.first).playlist
        #expect(result.tracks.map(\.title) == playlist.tracks.map(\.title))
        #expect(result.tracks.filter { $0.title == "Alpha" }.count == 3)
        #expect(result.tracks.map(\.position) == [0, 1, 2, 3, 4])

        let fields = try #require(OpenShareSerialization.codec(for: export.format)).supportedFields
        #expect(fields.contains(.trackTitle) && fields.contains(.trackArtists) && fields.contains(.trackAlbum) && fields.contains(.trackDuration))
        #expect(result.tracks.map(\.artistText) == playlist.tracks.map(\.artistText))
        #expect(result.tracks.map { $0.album?.title } == playlist.tracks.map { $0.album?.title })
        #expect(result.tracks.map(\.durationMs) == playlist.tracks.map(\.durationMs))
        if fields.contains(.trackISRC) { #expect(result.tracks.map(\.isrc) == playlist.tracks.map(\.isrc)) }
        if fields.contains(.trackSourceID) { #expect(result.tracks.map(\.sourceID) == playlist.tracks.map(\.sourceID)) }
        if fields.contains(.trackSourceURL) { #expect(result.tracks.map(\.sourceURL) == playlist.tracks.map(\.sourceURL)) }
        if fields.contains(.trackIdentifiers) { #expect(result.tracks.map(\.identifiers) == playlist.tracks.map(\.identifiers)) }
        if fields.contains(.trackArtwork) { #expect(result.tracks.map { $0.artwork?.url } == playlist.tracks.map { $0.artwork?.url }) }
        if fields.contains(.playlistTitle) { #expect(result.title == playlist.title) }
        if fields.contains(.playlistDescription) { #expect(result.description == playlist.description) }
        if fields.contains(.playlistArtwork) { #expect(result.artwork?.url == playlist.artwork?.url) }
        if fields.contains(.playlistSource) { #expect(result.source.provider == playlist.source.provider) }

        let used = OpenShareSerialization.fieldsUsed(by: OpenShareExporter.document(for: playlist))
        let expectedLoss = used.subtracting(fields)
        #expect(Set(file.lossReport.lostFields) == expectedLoss)
        #expect(Set(OpenShareExporter.lossReport(for: [playlist], format: export.format).lostFields) == expectedLoss)
    }

    @Test func losslessFormatsCarryEverything() throws {
        let playlist = Self.samplePlaylist()
        for export in [OpenShareExportFormat.openShare, .propertyList] {
            let file = try #require(OpenShareExporter.export([playlist], format: export.format).files.first)
            #expect(file.lossReport.keepsEverything)
            let result = try #require(try OpenShareSerialization.decode(file.data, filename: file.suggestedFilename).documents.first).playlist
            #expect(result == playlist)
        }
        #expect(!OpenShareExporter.lossReport(for: [playlist], format: .csv).lostFieldNames.isEmpty)
    }

    @Test func openShareDocumentIsVersionedAndIntegrityChecked() throws {
        let playlist = Self.samplePlaylist()
        let file = try #require(OpenShareExporter.export([playlist], format: .openShare).files.first)
        let object = try #require(try JSONSerialization.jsonObject(with: file.data) as? [String: Any])
        #expect(object["format"] as? String == OpenShareDocument.formatName)
        #expect(object["schemaVersion"] as? Int == OpenShareDocument.currentSchemaVersion)
        #expect(object["integrity"] != nil)

        let decoded = try OpenShareDocumentMigrator.decode(file.data)
        #expect(decoded.warnings.isEmpty)
        #expect(OpenShareDocumentIntegrity.verify(decoded.document))
        #expect(OpenShareDocumentValidator.validate(decoded.document).isValid)

        var tampered = decoded.document
        tampered.playlist.tracks.swapAt(0, 1)
        #expect(!OpenShareDocumentIntegrity.verify(tampered))
        #expect(!OpenShareDocumentValidator.validate(tampered).isValid)
    }

    @Test func migratesVersionZeroAndToleratesNewerSchemas() throws {
        let legacy: [String: Any] = [
            "format": "OpenShare", "version": 0, "exportedAt": "2024-01-01T00:00:00Z",
            "playlist": [
                "title": "Old", "source": ["provider": "file"],
                "tracks": [["title": "Alpha", "artist": "One, Two"], ["title": "Alpha", "artist": "One, Two"]],
            ],
        ]
        let migrated = try OpenShareDocumentMigrator.decode(try JSONSerialization.data(withJSONObject: legacy))
        #expect(migrated.document.schemaVersion == OpenShareDocument.currentSchemaVersion)
        #expect(migrated.document.playlist.tracks.map(\.artistText) == ["One, Two", "One, Two"])
        #expect(migrated.document.playlist.tracks.map(\.position) == [0, 1])
        #expect(!migrated.warnings.isEmpty)

        let file = try #require(OpenShareExporter.export([Self.samplePlaylist()], format: .openShare).files.first)
        var newer = try #require(try JSONSerialization.jsonObject(with: file.data) as? [String: Any])
        newer["schemaVersion"] = OpenShareDocument.currentSchemaVersion + 5
        newer["futureField"] = ["a": 1]
        let decoded = try OpenShareDocumentMigrator.decode(try JSONSerialization.data(withJSONObject: newer))
        #expect(decoded.document.playlist.tracks.count == 5)
        #expect(decoded.warnings.count == 1)

        newer["schemaVersion"] = -1
        #expect(throws: OpenShareError.self) { try OpenShareDocumentMigrator.decode(try JSONSerialization.data(withJSONObject: newer)) }
    }

    @Test func exportsOneFilePerPlaylistWithUniqueNames() throws {
        var second = Self.samplePlaylist()
        second.id = "playlist-2"
        let bundle = OpenShareExporter.export([Self.samplePlaylist(), second], format: .csv)
        #expect(bundle.files.count == 2)
        #expect(Set(bundle.files.map(\.suggestedFilename)).count == 2)
        let storage = temporaryStorage()
        let urls = try OpenShareExporter.writeTemporaryFiles(bundle.files, storage: storage)
        #expect(urls.count == 2)
        #expect(urls.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        let otherURLs = try OpenShareExporter.writeTemporaryFiles(bundle.files, storage: storage)
        #expect(Set(otherURLs).isDisjoint(with: urls))
        #expect(try Data(contentsOf: urls[0]) == bundle.files[0].data)
        #expect(storage.temporaryUsage().files == 4)
        OpenShareExporter.removeTemporaryFiles(storage: storage)
        #expect(storage.temporaryUsage().files == 0)
        try? FileManager.default.removeItem(at: storage.rootDirectory)
    }

    @Test func exportReportsPlaylistsThatCannotBeWritten() {
        var playlist = Self.samplePlaylist()
        playlist.metadata = ["access_token": .string("abcdefghijklmnopqrstuvwxyz")]
        let bundle = OpenShareExporter.export([playlist], format: .openShare)
        #expect(bundle.files.isEmpty)
        #expect(bundle.failures.count == 1)
    }
}
