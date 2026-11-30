import Foundation
import XCTest
@testable import OpenShareCore

final class FileIOAndConverterTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = try SerializationFixtures.temporaryDirectory()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func isInside(_ url: URL, _ folder: URL) -> Bool {
        url.standardizedFileURL.resolvingSymlinksInPath().deletingLastPathComponent().path == folder.standardizedFileURL.resolvingSymlinksInPath().path
    }

    func testWriteStaysInsideDirectoryAndUniquifies() throws {
        let encoded = try SerializationFixtures.encode(SerializationFixtures.richDocument(), .openShare)
        let output = directory.appendingPathComponent("out/nested", isDirectory: true)
        let first = try OpenShareFileIO.write(encoded, toDirectory: output)
        let second = try OpenShareFileIO.write(encoded, toDirectory: output)
        let third = try OpenShareFileIO.write(encoded, toDirectory: output)
        XCTAssertEqual(first.lastPathComponent, "Road Trip 🚗 — 夏の歌.openshare")
        XCTAssertEqual(second.lastPathComponent, "Road Trip 🚗 — 夏の歌 2.openshare")
        XCTAssertEqual(third.lastPathComponent, "Road Trip 🚗 — 夏の歌 3.openshare")
        for url in [first, second, third] {
            XCTAssertTrue(isInside(url, output))
            XCTAssertEqual(try Data(contentsOf: url), encoded.data)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, 3, "no temporary files are left behind")
        XCTAssertEqual(try OpenShareFileIO.read(first), encoded.data)
    }

    func testHostileFileNamesCannotEscapeTheDirectory() throws {
        let encoded = try SerializationFixtures.encode(SerializationFixtures.richDocument(), .csv)
        let output = directory.appendingPathComponent("sandbox", isDirectory: true)
        let names = ["../../escaped.csv", "/etc/passwd", "..", ".", "", "sub/dir/file.csv", "..\\..\\win.csv", ".hidden", "a\u{0}b.csv", "CON.csv", "~/x.csv", "weird.ex/e"]
        for name in names {
            let url = try OpenShareFileIO.write(encoded, toDirectory: output, filename: name)
            XCTAssertTrue(isInside(url, output), "\(name) → \(url.path)")
            XCTAssertFalse(url.lastPathComponent.hasPrefix("."), name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("escaped.csv").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.deletingLastPathComponent().appendingPathComponent("escaped.csv").path))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), ["sandbox"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path).count, names.count)

        // A mutated suggested name is sanitized as well, and keeps a sensible extension.
        var hostile = encoded
        hostile.suggestedFilename = "../../../tmp/evil"
        let url = try OpenShareFileIO.write(hostile, toDirectory: output)
        XCTAssertTrue(isInside(url, output))
        XCTAssertEqual(url.pathExtension, "csv")

        let explicit = try OpenShareFileIO.write(encoded, toDirectory: output, filename: "My: List.CSV")
        XCTAssertEqual(explicit.lastPathComponent, "My List.csv")
    }

    func testWriteAndReadRefuseNonFileURLs() throws {
        let encoded = try SerializationFixtures.encode(SerializationFixtures.richDocument(), .csv)
        let remote = try XCTUnwrap(URL(string: "https://example.com/folder"))
        assertThrowsOpenShareError(try OpenShareFileIO.write(encoded, toDirectory: remote)) { error in
            if case .invalidURL = error { return true }
            return false
        }
        assertThrowsOpenShareError(try OpenShareFileIO.read(try XCTUnwrap(URL(string: "https://example.com/a.csv")))) { error in
            if case .invalidURL = error { return true }
            return false
        }
        assertThrowsOpenShareError(try OpenShareFileIO.read(directory.appendingPathComponent("missing.csv"))) { error in
            if case .notFound = error { return true }
            return false
        }
        assertThrowsOpenShareError(try OpenShareFileIO.read(directory), isMalformed)
    }

    func testFileSizeLimit() throws {
        let file = directory.appendingPathComponent("big.csv")
        try Data(repeating: 0x41, count: 4096).write(to: file)
        XCTAssertEqual(try OpenShareFileIO.read(file, maxBytes: 4096).count, 4096)
        assertThrowsOpenShareError(try OpenShareFileIO.read(file, maxBytes: 4095)) { $0 == .fileTooLarge(limitBytes: 4095) }

        // The in-memory entry points apply the real limit without needing a 50 MB fixture on disk.
        let oversized = Data(count: Int(OpenShareLimits.maxFileBytes) + 1)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(oversized, filename: "a.csv")) { $0 == .fileTooLarge(limitBytes: OpenShareLimits.maxFileBytes) }
        assertThrowsOpenShareError(try OpenShareDocumentMigrator.decode(oversized)) { $0 == .fileTooLarge(limitBytes: OpenShareLimits.maxFileBytes) }
    }

    func testTrackAndPlaylistLimits() throws {
        var lines = ["Title"]
        for i in 0...OpenShareLimits.maxTracksPerPlaylist { lines.append("Song \(i)") }
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(lines.joined(separator: "\n").utf8), filename: "a.csv")) { error in
            guard case let .validationFailed(messages) = error else { return false }
            return messages.contains { $0.contains("20001") }
        }
        lines.removeLast()
        XCTAssertEqual(try OpenShareSerialization.decode(Data(lines.joined(separator: "\n").utf8), filename: "a.csv").documents.first?.playlist.tracks.count, OpenShareLimits.maxTracksPerPlaylist)

        var rows = ["Playlist,Title"]
        for i in 0...OpenShareLimits.maxPlaylistsPerFile { rows.append("List \(i),Song") }
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(rows.joined(separator: "\n").utf8), filename: "a.csv"), isValidationFailure)
    }

    func testConvertInMemory() throws {
        let document = SerializationFixtures.richDocument()
        let converted = try OpenShareConverter.convert(document, to: .xspf)
        XCTAssertEqual(converted, try OpenShareSerialization.encode(document, format: .xspf))
        assertThrowsOpenShareError(try OpenShareConverter.convert(document, to: .appleMusicXML), isUnsupported)
    }

    func testBatchConversionContinuesPastABadFile() async throws {
        let input = directory.appendingPathComponent("in", isDirectory: true)
        let output = directory.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        let good = input.appendingPathComponent("Good.openshare")
        try SerializationFixtures.encode(SerializationFixtures.richDocument(), .openShare).data.write(to: good)
        let bad = input.appendingPathComponent("Broken.json")
        try Data("{\"name\": \"x\", \"tracks\": [{\"title\": ".utf8).write(to: bad)
        let multi = input.appendingPathComponent("Lists.csv")
        try Data("Playlist,Title,Artist\nMorning,One,A\nEvening,Two,B\nMorning,Three,C\n".utf8).write(to: multi)
        let untitled = input.appendingPathComponent("From File Name.txt")
        try Data("Daft Punk - One More Time\n".utf8).write(to: untitled)
        let missing = input.appendingPathComponent("Missing.csv")
        let garbage = input.appendingPathComponent("noise.bin")
        try Data([0, 1, 2, 3, 255, 254, 0, 9, 8, 7, 0, 0, 1]).write(to: garbage)

        let results = await OpenShareConverter.convert(files: [good, bad, multi, untitled, missing, garbage], to: .csv, directory: output)
        XCTAssertEqual(results.map(\.source), [good, bad, multi, untitled, missing, garbage])

        XCTAssertNil(results[0].error)
        XCTAssertEqual(results[0].outputs.map(\.lastPathComponent), ["Road Trip 🚗 — 夏の歌.csv"])
        XCTAssertEqual(results[0].lossReports.count, 1)
        XCTAssertTrue(results[0].lossReports[0].lostFields.contains(.playlistDescription))

        XCTAssertEqual(results[1].outputs, [])
        XCTAssertTrue(results[1].error.map(isMalformed) ?? false, "\(String(describing: results[1].error))")

        XCTAssertNil(results[2].error)
        XCTAssertEqual(results[2].outputs.map(\.lastPathComponent), ["Morning.csv", "Evening.csv"])
        XCTAssertEqual(results[2].lossReports.count, 2)

        XCTAssertNil(results[3].error)
        XCTAssertEqual(results[3].outputs.map(\.lastPathComponent), ["From File Name.csv"])
        XCTAssertFalse(results[3].warnings.isEmpty, "the ambiguous-order warning is passed on")

        if case .notFound = results[4].error {} else { XCTFail("\(String(describing: results[4].error))") }
        XCTAssertTrue(results[5].error.map(isUnsupported) ?? false, "\(String(describing: results[5].error))")

        let written = try FileManager.default.contentsOfDirectory(atPath: output.path).sorted()
        XCTAssertEqual(written, ["Evening.csv", "From File Name.csv", "Morning.csv", "Road Trip 🚗 — 夏の歌.csv"])
        let morning = try OpenShareSerialization.decode(try OpenShareFileIO.read(results[2].outputs[0]), filename: "Morning.csv")
        XCTAssertEqual(morning.documents.first?.playlist.tracks.map(\.title), ["One", "Three"])
    }

    func testBatchConversionHonorsCancellation() async throws {
        let file = directory.appendingPathComponent("a.txt")
        try Data("A - B\n".utf8).write(to: file)
        let output = directory.appendingPathComponent("out", isDirectory: true)
        let task = Task { () -> [OpenShareConversionResult] in
            withUnsafeCurrentTask { $0?.cancel() }
            return await OpenShareConverter.convert(files: [file, file], to: .json, directory: output)
        }
        let results = await task.value
        XCTAssertEqual(results.map(\.error), [.cancelled, .cancelled])
        XCTAssertTrue(results.allSatisfy { $0.outputs.isEmpty })
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testExportWritesOneFilePerDocument() throws {
        var a = SerializationFixtures.richDocument()
        a.playlist.title = "Same"
        var b = a
        b.playlist.tracks.removeLast()
        let output = directory.appendingPathComponent("export", isDirectory: true)
        let urls = try OpenShareConverter.export([a, b], format: .openShare, directory: output)
        XCTAssertEqual(urls.map(\.lastPathComponent), ["Same.openshare", "Same 2.openshare"])
        XCTAssertEqual(try OpenShareSerialization.decode(try OpenShareFileIO.read(urls[1]), filename: urls[1].lastPathComponent).documents.first?.playlist.tracks.count, 4)
        assertThrowsOpenShareError(try OpenShareConverter.export([a], format: .spotifyExport, directory: output), isUnsupported)
    }
}
