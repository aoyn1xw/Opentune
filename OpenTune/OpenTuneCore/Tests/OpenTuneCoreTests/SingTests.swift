import XCTest
@testable import OpenTuneCore

/// Tests for OpenTune Sing's platform-independent parts: SHA-256 vectors,
/// FFT/STFT round-trips, WAV writing, the model catalog, the stem cache,
/// and the model manager's disk state. The Core ML engine itself is only
/// testable where Core ML exists (see the gated test at the bottom) — on
/// Linux `separate` throws `.unsupportedPlatform` by design, and nothing
/// here pretends otherwise.
final class SingTests: XCTestCase {

    // MARK: SHA-256 (NIST vectors)

    func testSHA256Empty() {
        XCTAssertEqual(
            SingSHA256.hash(Data()),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
    }

    func testSHA256Abc() {
        XCTAssertEqual(
            SingSHA256.hash(Data("abc".utf8)),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
    }

    func testSHA256MillionA() {
        let data = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        XCTAssertEqual(
            SingSHA256.hash(data),
            "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0"
        )
    }

    func testSHA256FileMatchesData() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sing-sha-test-\(UUID().uuidString).bin")
        let bytes = Data((0..<10_000).map { UInt8($0 % 251) })
        try bytes.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(SingSHA256.hashFile(at: url), SingSHA256.hash(bytes))
        XCTAssertNil(SingSHA256.hashFile(at: url.appendingPathComponent("missing")))
    }

    func testSHA256StreamingMatchesOneShot() {
        var hasher = SingSHA256.Hasher()
        hasher.update(Data("abc".utf8))
        hasher.update(Data("def".utf8))
        XCTAssertEqual(
            hasher.finalizeHex(),
            "bef57ec7f53a6d40beb640a780a639c83bc29ac8a9816f1fc6c5c6dcd93c4721"
        )
    }

    // MARK: FFT / STFT

    func testFFTRoundTrip() {
        var real: [Float] = (0..<1024).map { Float(sin(Double($0) * 0.11)) + Float($0 % 7) * 0.13 }
        var imag = [Float](repeating: 0, count: 1024)
        let original = real
        SingFFT.transform(real: &real, imag: &imag, inverse: false)
        SingFFT.transform(real: &real, imag: &imag, inverse: true)
        for (a, b) in zip(real, original) {
            XCTAssertEqual(a, b, accuracy: 1e-3)
        }
        for value in imag {
            XCTAssertEqual(value, 0, accuracy: 1e-3)
        }
    }

    func testSTFTISTFTIdentity() {
        // A sine plus noise, 2 seconds at 44.1 kHz.
        let samples: [Float] = (0..<88_200).map { i in
            Float(sin(2 * Double.pi * 440 * Double(i) / 44_100)) * 0.7
                + Float(sin(2 * Double.pi * 1234 * Double(i) / 44_100)) * 0.3
        }
        let spec = SingDSP.stft(samples, fftSize: 4096, hopSize: 1024)
        XCTAssertEqual(spec.bins, 2049)
        let rebuilt = SingDSP.istft(spec, fftSize: 4096, hopSize: 1024, length: samples.count)
        XCTAssertEqual(rebuilt.count, samples.count)
        var maxError: Float = 0
        for (a, b) in zip(rebuilt, samples) {
            maxError = max(maxError, abs(a - b))
        }
        // Window-edge samples reconstruct less precisely; the interior must be tight.
        XCTAssertLessThan(maxError, 0.05)
        let interiorError = zip(rebuilt.dropFirst(4096).dropLast(4096), samples.dropFirst(4096).dropLast(4096))
            .map { abs($0 - $1) }.max() ?? 1
        XCTAssertLessThan(interiorError, 1e-3)
    }

    func testSTFTFrameCount() {
        // 485,100 samples (SCNet's 11 s segment) at hop 1024.
        let samples = [Float](repeating: 0.5, count: 485_100)
        let spec = SingDSP.stft(samples, fftSize: 4096, hopSize: 1024)
        XCTAssertEqual(spec.frames, 474)
    }

    func testDSPAddSubtract() {
        XCTAssertEqual(SingDSP.add([0.5, -0.5], [0.5, -0.5]), [1.0, -1.0])
        XCTAssertEqual(SingDSP.subtract([0.5, -0.5], [0.5, -0.5]), [0.0, 0.0])
    }

    // MARK: WAV writer

    func testWAVWriterRoundTrip() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("sing-wav-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try SingWAVWriter(url: url, sampleRate: 44_100, channels: 2)
        try writer.append([0.5, -0.5, 1.0, -1.0, 0.0, 0.25])
        try writer.finalize()
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data.count, 44 + 12)
        XCTAssertEqual(String(bytes: data[0..<4], encoding: .utf8), "RIFF")
        XCTAssertEqual(String(bytes: data[8..<12], encoding: .utf8), "WAVE")
        XCTAssertEqual(String(bytes: data[36..<40], encoding: .utf8), "data")
        let dataSize = data[40..<44].withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
        XCTAssertEqual(dataSize, 12)
        // 0.5 -> 16384 (0x4000), -0.5 -> -16384 (0xC000).
        let first = data[44..<46].withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
        XCTAssertEqual(first, 16384)
        let second = data[46..<48].withUnsafeBytes { $0.load(as: Int16.self).littleEndian }
        XCTAssertEqual(second, -16384)
    }

    // MARK: Catalog

    func testCatalogFallbackOrder() {
        XCTAssertEqual(SingModelID.fallbackOrder, [.scnet, .uvrmdxVocFT, .umxhq])
    }

    func testCatalogDownloadability() {
        // UVR is the only model downloadable today: its hashes are verified.
        XCTAssertTrue(SingModelCatalog.uvrmdxVocFT.downloadable)
        XCTAssertEqual(SingModelCatalog.uvrmdxVocFT.totalDownloadSizeBytes, 115_669 + 33_377_792 + 617)
        // SCNet awaits conversion; UMX-HQ awaits a recorded hash.
        XCTAssertFalse(SingModelCatalog.scnet.downloadable)
        XCTAssertFalse(SingModelCatalog.umxhq.downloadable)
        XCTAssertNotNil(SingModelCatalog.scnet.onnxSource)
        XCTAssertEqual(SingModelCatalog.scnet.onnxSource?.sha256Hex?.count, 64)
    }

    func testCatalogHashesAreHex() {
        for descriptor in SingModelCatalog.all {
            for file in descriptor.files {
                if let hash = file.sha256Hex {
                    XCTAssertEqual(hash.count, 64, "\(file.relativePath) hash is not 64 hex chars")
                    XCTAssertTrue(hash.allSatisfy { $0.isHexDigit }, "\(file.relativePath) hash is not hex")
                }
            }
            if let hash = descriptor.onnxSource?.sha256Hex {
                XCTAssertEqual(hash.count, 64)
            }
        }
    }

    func testCatalogURLsAreHTTPS() {
        for descriptor in SingModelCatalog.all {
            XCTAssertEqual(descriptor.sourceURL.scheme, "https")
            for file in descriptor.files {
                XCTAssertEqual(file.url.scheme, "https")
            }
        }
    }

    // MARK: Model manager (disk state only — no network in tests)

    func testManagerStateForMissingModel() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sing-manager-test-\(UUID().uuidString)", isDirectory: true)
        let manager = SingModelManager(baseDirectory: dir)
        XCTAssertEqual(manager.state(of: SingModelCatalog.uvrmdxVocFT), .notDownloaded)
        XCTAssertNil(manager.preferredReadyModel())
        XCTAssertEqual(manager.preferredDownloadableModel()?.id, .uvrmdxVocFT)
        XCTAssertEqual(manager.totalSizeBytes(), 0)
    }

    func testManagerRefusesUndownloadableModel() async {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sing-manager-test-\(UUID().uuidString)", isDirectory: true)
        let manager = SingModelManager(baseDirectory: dir)
        do {
            try await manager.download(SingModelCatalog.scnet)
            XCTFail("SCNet download should throw before conversion")
        } catch let error as SingError {
            if case .modelNotConfigured = error { /* expected */ }
            else { XCTFail("Wrong error: \(error)") }
        }
    }

    // MARK: Stem cache

    func testStemCacheRoundTripAndStaleness() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sing-cache-test-\(UUID().uuidString)", isDirectory: true)
        let cache = SingStemCache(baseDirectory: dir)
        let sourceURL = dir.appendingPathComponent("source.m4a")
        try Data("fake-audio-bytes".utf8).write(to: sourceURL)

        // Write two tiny stems with the WAV writer, then store them.
        let vocalsTemp = dir.appendingPathComponent("v.wav")
        let instrumentalTemp = dir.appendingPathComponent("i.wav")
        for (url, value) in [(vocalsTemp, Float(0.5)), (instrumentalTemp, Float(-0.5))] {
            let writer = try SingWAVWriter(url: url, sampleRate: 44_100, channels: 2)
            try writer.append([value, value])
            try writer.finalize()
        }
        let stored = try await cache.store(
            videoId: "vid1", sourceURL: sourceURL, modelID: .uvrmdxVocFT,
            sampleRate: 44_100, durationSeconds: 0.01,
            vocalsTempURL: vocalsTemp, instrumentalTempURL: instrumentalTemp
        )
        XCTAssertEqual(stored.modelID, .uvrmdxVocFT)

        // Same source: a hit.
        let hit = await cache.stems(for: "vid1", sourceURL: sourceURL)
        XCTAssertNotNil(hit)
        XCTAssertEqual(hit?.vocalsURL, stored.vocalsURL)
        XCTAssertEqual(await cache.entryCount(), 1)
        XCTAssertGreaterThan(await cache.totalSizeBytes(), 0)

        // The source changed: stale, no hit.
        try Data("different-audio-bytes".utf8).write(to: sourceURL)
        XCTAssertNil(await cache.stems(for: "vid1", sourceURL: sourceURL))

        // Unknown id: no hit. Removal works.
        XCTAssertNil(await cache.stems(for: "other", sourceURL: sourceURL))
        await cache.remove(videoId: "vid1")
        XCTAssertEqual(await cache.entryCount(), 0)
        await cache.removeAll()
    }

    // MARK: Error messages

    func testSingErrorMessagesAreUserFacing() {
        XCTAssertTrue(SingError.noLocalFile.localizedDescription.contains("Download"))
        XCTAssertFalse(SingError.modelNotReady.localizedDescription.isEmpty)
        XCTAssertFalse(SingError.unsupportedPlatform.localizedDescription.isEmpty)
    }
}

#if canImport(CoreML) && canImport(AVFoundation)
import AVFoundation
import CoreML

extension SingTests {
    /// End-to-end orchestration with a stub runner that returns the input
    /// unchanged (vocals = mix, instrumental = silence). This tests decode,
    /// chunking, packing, unpacking, crossfading, and caching — NOT model
    /// quality. The stub never stands in for a real model outside tests.
    func testEngineOrchestrationWithStubRunner() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("sing-engine-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // A one-second 440 Hz tone as the "song".
        let sourceURL = dir.appendingPathComponent("tone.wav")
        let writer = try SingWAVWriter(url: sourceURL, sampleRate: 44_100, channels: 2)
        var samples: [Float] = []
        for i in 0..<44_100 {
            let value = Float(sin(2 * Double.pi * 440 * Double(i) / 44_100)) * 0.5
            samples.append(contentsOf: [value, value])
        }
        try writer.append(samples)
        try writer.finalize()

        // A minimal fake descriptor (one 4-byte file) plus a hand-written
        // verified-download sidecar, so the manager reports it ready.
        let modelDir = dir.appendingPathComponent("SingModels").appendingPathComponent("uvr-mdx-voc-ft", isDirectory: true)
        try FileManager.default.createDirectory(at: modelDir, withIntermediateDirectories: true)
        let fakeFile = SingModelDownloadFile(
            relativePath: "Fake.mlpackage/Data/com.apple.CoreML/model.mlmodel",
            url: URL(string: "https://example.invalid/model.mlmodel")!,
            expectedSizeBytes: 4,
            sha256Hex: SingSHA256.hash(Data("test".utf8))
        )
        let fakeFileURL = modelDir.appendingPathComponent(fakeFile.relativePath)
        try FileManager.default.createDirectory(at: fakeFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("test".utf8).write(to: fakeFileURL)
        let sidecar = """
            {"modelID":"uvr-mdx-voc-ft","downloadedAt":0,"files":{"\(fakeFile.relativePath)":"\(fakeFile.sha256Hex!)"}}
            """
        try sidecar.write(to: modelDir.appendingPathComponent("download.json"), atomically: true, encoding: .utf8)

        var descriptor = SingModelCatalog.uvrmdxVocFT
        descriptor.files = [fakeFile]
        descriptor.outputFeatureName = nil

        let manager = SingModelManager(baseDirectory: dir)
        XCTAssertTrue(manager.isReadyOnDisk(descriptor))
        let cache = SingStemCache(baseDirectory: dir)
        let engine = VocalSeparationEngine(modelManager: manager, stemCache: cache)
        XCTAssertTrue(engine.isSupportedOnThisPlatform)
        engine.setTestRunner(IdentityRunner())

        let progressBox = ProgressBox()
        let stems = try await engine.separate(
            sourceURL: sourceURL, videoId: "tone1", model: descriptor
        ) { progressBox.append($0) }
        XCTAssertEqual(stems.videoId, "tone1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: stems.vocalsURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stems.instrumentalURL.path))
        XCTAssertEqual(progressBox.values.last, 1)

        // Second call: the cache answers, the stub never runs again.
        let cached = try await engine.separate(sourceURL: sourceURL, videoId: "tone1", model: descriptor)
        XCTAssertEqual(cached.vocalsURL, stems.vocalsURL)
    }

    private final class IdentityRunner: SingModelRunner {
        func predict(input: MLMultiArray) throws -> MLMultiArray { input }
    }

    /// Sendable box for the `@Sendable` progress closure.
    private final class ProgressBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var values: [Double] = []

        func append(_ value: Double) {
            lock.lock()
            defer { lock.unlock() }
            values.append(value)
        }
    }
}
#endif
