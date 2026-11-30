import Foundation
import XCTest
@testable import OpenShareCore

final class NativeDocumentCodecTests: XCTestCase {
    func testOpenShareRoundTripIsLossless() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .openShare)
        XCTAssertTrue(encoded.lossReport.isLossless)
        XCTAssertEqual(encoded.suggestedFilename, "Road Trip 🚗 — 夏の歌.openshare")

        let decoded = try OpenShareSerialization.decode(encoded.data, filename: "x.openshare")
        XCTAssertEqual(decoded.format, .openShare)
        XCTAssertEqual(decoded.warnings, [])
        let result = try XCTUnwrap(decoded.documents.first)
        XCTAssertEqual(result.playlist, document.playlist)
        XCTAssertEqual(result.exportedAt, document.exportedAt)
        XCTAssertEqual(result.generator, document.generator)
        XCTAssertEqual(result.schemaVersion, 1)
        XCTAssertEqual(result.integrity, OpenShareDocumentIntegrity.digest(for: document.playlist))
        XCTAssertTrue(OpenShareDocumentIntegrity.verify(result))
    }

    func testOpenShareJSONConventions() throws {
        var document = SerializationFixtures.richDocument()
        document.playlist.tracks[4].position = 99
        let pretty = SerializationFixtures.text(try SerializationFixtures.encode(document, .openShare))
        XCTAssertTrue(pretty.contains("\"format\" : \"OpenShare\""))
        XCTAssertTrue(pretty.contains("\"schemaVersion\" : 1"))
        XCTAssertTrue(pretty.contains("https://open.spotify.com/track/"), "slashes aren't escaped")
        XCTAssertTrue(pretty.contains("\"exportedAt\" : \"2023-11-14T22:15:00Z\""))
        XCTAssertFalse(pretty.contains("null"), "nil optionals are omitted")
        XCTAssertFalse(pretty.contains("\"position\" : 99"), "positions are renumbered on write")
        // Keys are sorted, so the output is stable.
        let exportedAt = try XCTUnwrap(pretty.range(of: "\"exportedAt\""))
        let format = try XCTUnwrap(pretty.range(of: "\"format\""))
        let playlist = try XCTUnwrap(pretty.range(of: "\"playlist\""))
        XCTAssertTrue(exportedAt.lowerBound < format.lowerBound && format.lowerBound < playlist.lowerBound)

        let compact = try SerializationFixtures.encode(document, .openShare, options: OpenShareEncodingOptions(prettyPrinted: false, includesIntegrity: false))
        XCTAssertFalse(SerializationFixtures.text(compact).contains("\n"))
        XCTAssertFalse(SerializationFixtures.text(compact).contains("\"integrity\""))
        XCTAssertEqual(try SerializationFixtures.encode(document, .openShare).data, try SerializationFixtures.encode(document, .openShare).data)
    }

    func testFractionalSecondDatesAreAccepted() throws {
        let json = """
        {"format":"OpenShare","schemaVersion":1,"exportedAt":"2024-05-01T10:20:30.123Z",
         "playlist":{"id":"p","title":"T","source":{"provider":"file"},"createdAt":"2024-05-01T10:20:30+02:00","tracks":[]}}
        """
        let decoded = try OpenShareSerialization.decode(Data(json.utf8), filename: "a.openshare")
        let document = try XCTUnwrap(decoded.documents.first)
        XCTAssertEqual(document.exportedAt.timeIntervalSince1970, 1_714_558_830.123, accuracy: 0.01)
        XCTAssertEqual(document.playlist.createdAt?.timeIntervalSince1970, 1_714_551_630)
    }

    func testTamperingIsDetected() throws {
        let document = SerializationFixtures.richDocument()
        let encoded = try SerializationFixtures.encode(document, .openShare)
        let tampered = Data(SerializationFixtures.text(encoded).replacingOccurrences(of: "Blinding Lights", with: "Blinding Nights").utf8)

        let lenient = try OpenShareSerialization.decode(tampered, filename: "a.openshare")
        XCTAssertEqual(lenient.documents.first?.playlist.tracks.first?.title, "Blinding Nights")
        XCTAssertTrue(lenient.warnings.contains { $0.contains("integrity") })
        XCTAssertFalse(OpenShareDocumentIntegrity.verify(try XCTUnwrap(lenient.documents.first)))

        assertThrowsOpenShareError(
            try OpenShareSerialization.decode(tampered, filename: "a.openshare", options: OpenShareDecodingOptions(requiresValidIntegrity: true)),
            isValidationFailure
        )
        XCTAssertNoThrow(try OpenShareSerialization.decode(encoded.data, options: OpenShareDecodingOptions(requiresValidIntegrity: true)))
        XCTAssertFalse(OpenShareDocumentValidator.validate(data: tampered).isValid)
    }

    func testIntegrityDigestIsCanonical() throws {
        let document = SerializationFixtures.richDocument()
        let digest = OpenShareDocumentIntegrity.digest(for: document.playlist)
        XCTAssertEqual(digest.algorithm, "sha256")
        XCTAssertEqual(digest.digest.count, 64)
        XCTAssertEqual(digest, OpenShareDocumentIntegrity.digest(for: document.playlist))
        XCTAssertEqual(digest.digest, OpenShareSHA256.hex(OpenShareSHA256.hash(OpenShareDocumentIntegrity.canonicalData(for: document.playlist))))

        var changed = document.playlist
        changed.tracks.swapAt(0, 1)
        XCTAssertNotEqual(OpenShareDocumentIntegrity.digest(for: changed), digest, "order is part of the digest")

        var withoutIntegrity = document
        withoutIntegrity.integrity = nil
        XCTAssertTrue(OpenShareDocumentIntegrity.verify(withoutIntegrity))
        withoutIntegrity.integrity = OpenShareIntegrity(algorithm: "md5", digest: digest.digest)
        XCTAssertFalse(OpenShareDocumentIntegrity.verify(withoutIntegrity))
        withoutIntegrity.integrity = OpenShareIntegrity(digest: digest.digest.uppercased())
        XCTAssertTrue(OpenShareDocumentIntegrity.verify(withoutIntegrity))
    }

    func testPropertyListRoundTrips() throws {
        let document = SerializationFixtures.richDocument()
        for format in [OpenShareFileFormat.propertyListXML, .propertyListBinary] {
            let encoded = try SerializationFixtures.encode(document, format)
            XCTAssertTrue(encoded.lossReport.isLossless, "\(format)")
            let decoded = try OpenShareSerialization.decode(encoded.data, filename: nil)
            XCTAssertEqual(decoded.format, format)
            let result = try XCTUnwrap(decoded.documents.first)
            XCTAssertEqual(result.playlist, document.playlist, "\(format)")
            XCTAssertEqual(result.exportedAt, document.exportedAt)
            XCTAssertTrue(OpenShareDocumentIntegrity.verify(result))
            XCTAssertNotNil(result.integrity)
        }
        XCTAssertTrue(SerializationFixtures.text(try SerializationFixtures.encode(document, .propertyListXML)).contains("<plist"))
        XCTAssertEqual(Array(try SerializationFixtures.encode(document, .propertyListBinary).data.prefix(8)), Array("bplist00".utf8))
    }

    func testPropertyListRejectsForeignAndDamagedFiles() throws {
        let foreign = try PropertyListSerialization.data(fromPropertyList: ["hello": "world"], format: .xml, options: 0)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(foreign, filename: "a.plist"), isMalformed)
        let encoded = try SerializationFixtures.encode(SerializationFixtures.richDocument(), .propertyListBinary)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(encoded.data.prefix(200), filename: "a.bplist"), isMalformed)
    }

    func testCredentialsAreNeverWritten() throws {
        var document = SerializationFixtures.richDocument()
        document.playlist.tracks[1].metadata = ["auth": .object(["access_token": .string("abc")])]
        for format in OpenShareSerialization.encodableFormats {
            assertThrowsOpenShareError(try OpenShareSerialization.encode(document, format: format)) { error in
                guard case let .validationFailed(messages) = error else { return false }
                return messages.contains { $0.contains("credentials") } && !messages.contains { $0.contains("abc") }
            }
        }
        // The codec refuses on its own too, not only the router.
        assertThrowsOpenShareError(try OpenShareJSONDocumentCodec().encode(document, options: .default), isValidationFailure)
        assertThrowsOpenShareError(try OpenSharePropertyListCodec(binary: true).encode(document, options: .default), isValidationFailure)
    }

    func testMalformedNativeDocumentsThrow() throws {
        let encoded = try SerializationFixtures.encode(SerializationFixtures.richDocument(), .openShare)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(encoded.data.prefix(encoded.data.count / 2), filename: "a.openshare"), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("[1,2]".utf8), format: .openShare), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("{\"schemaVersion\":1}".utf8), format: .openShare), isMalformed)
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data("{\"format\":\"Other\",\"schemaVersion\":1}".utf8), format: .openShare), isMalformed)
        // A required key is missing: the message names it.
        assertThrowsOpenShareError(
            try OpenShareSerialization.decode(Data("{\"format\":\"OpenShare\",\"schemaVersion\":1,\"exportedAt\":\"2024-01-01T00:00:00Z\"}".utf8), format: .openShare)
        ) { error in
            guard case let .malformedFile(detail) = error else { return false }
            return detail.contains("playlist")
        }
    }

    func testDecodedOpenShareDocumentIsValidated() throws {
        let json = """
        {"format":"OpenShare","schemaVersion":1,"exportedAt":"2024-05-01T10:20:30Z",
         "playlist":{"id":"p","title":"T","source":{"provider":"file"},"tracks":[
           {"id":"a","title":"One","artists":[],"position":5,"sourceURL":"javascript:alert(1)"}]}}
        """
        assertThrowsOpenShareError(try OpenShareSerialization.decode(Data(json.utf8), filename: "a.openshare")) { error in
            guard case let .validationFailed(messages) = error else { return false }
            return messages.contains { $0.contains("http") }
        }
        let fixed = json.replacingOccurrences(of: "javascript:alert(1)", with: "https://example.com/a")
        let decoded = try OpenShareSerialization.decode(Data(fixed.utf8), filename: "a.openshare")
        XCTAssertEqual(decoded.documents.first?.playlist.tracks.first?.position, 0)
        XCTAssertTrue(decoded.warnings.contains { $0.contains("renumbered") })
    }
}
