import Foundation

/**
 * Downloads, verifies, and stores Sing's Core ML models, on demand.
 *
 * Models are never bundled with the app and never downloaded silently:
 * the user asks for one (or Sing asks, once, when first used), sees its
 * size first, and the download is verified before it is kept. Downloads
 * are resumable — a partial file survives an interruption and the next
 * attempt continues from the bytes already on disk (HTTP Range).
 *
 * Integrity follows the Vitrine pattern (R1 §1): a file is kept only if
 * its size matches AND its SHA-256 matches the catalog. A mismatch deletes
 * the file and throws `.hashMismatch`; nothing unverified is ever loaded.
 * Small package-metadata files (a `.mlpackage` Manifest.json) carry no
 * published hash and are verified by exact size plus the package loading.
 *
 * Layout: `Application Support/OpenTune/SingModels/<model-id>/`, one
 * folder per model, plus a `download.json` sidecar written only after
 * every file verified. The engine compiles a `.mlpackage` into
 * `compiled.mlmodelc` next to it on first use.
 */
public final class SingModelManager: @unchecked Sendable {
    public static let shared = SingModelManager()

    /** What the UI shows for one model. */
    public enum ModelState: Equatable, Sendable {
        case notDownloaded
        case downloading(progress: Double)
        case ready
        case failed(SingError)
    }

    private struct DownloadSidecar: Codable {
        var modelID: SingModelID
        var downloadedAt: Date
        var files: [String: String] // relativePath -> sha256 hex (or "size:<bytes>" for size-only files)
    }

    private let baseDirectory: URL
    private let session: URLSession
    private let lock = NSLock()
    private var downloadTasks: [SingModelID: Task<Void, Error>] = [:]
    private var downloadProgress: [SingModelID: Double] = [:]
    private var downloadErrors: [SingModelID: SingError] = [:]

    /** 1 MiB chunks: small enough to report progress, large enough to be efficient. */
    private static let chunkSize: Int64 = 1024 * 1024

    public init(baseDirectory: URL? = nil, session: URLSession = .shared) {
        let base = baseDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        self.baseDirectory = base
        self.session = session
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
    }

    // MARK: Locations

    public var modelsDirectory: URL {
        baseDirectory.appendingPathComponent("SingModels", isDirectory: true)
    }

    public func modelDirectory(for id: SingModelID) -> URL {
        modelsDirectory.appendingPathComponent(id.rawValue, isDirectory: true)
    }

    /** The `.mlpackage` directory for [id], when the model is downloaded. */
    public func packageURL(for id: SingModelID) -> URL? {
        let dir = modelDirectory(for: id)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else { return nil }
        return contents.first { $0.pathExtension == "mlpackage" }
    }

    /** Where the compiled `.mlmodelc` lives (created by the engine on first use). */
    public func compiledModelURL(for id: SingModelID) -> URL {
        modelDirectory(for: id).appendingPathComponent("compiled.mlmodelc")
    }

    // MARK: State

    /** Current state of [descriptor], from disk. A failed download is remembered until retried. */
    public func state(of descriptor: SingModelDescriptor) -> ModelState {
        lock.lock()
        defer { lock.unlock() }
        if let progress = downloadProgress[descriptor.id] {
            return .downloading(progress: progress)
        }
        if let error = downloadErrors[descriptor.id] {
            return .failed(error)
        }
        return isReadyOnDisk(descriptor) ? .ready : .notDownloaded
    }

    /** True when every file is present with the expected size and a verified-download sidecar exists. */
    public func isReadyOnDisk(_ descriptor: SingModelDescriptor) -> Bool {
        guard readSidecar(for: descriptor.id) != nil else { return false }
        for file in descriptor.files {
            let url = modelDirectory(for: descriptor.id).appendingPathComponent(file.relativePath)
            guard let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64,
                  file.expectedSizeBytes.map({ $0 == size }) ?? true else {
                return false
            }
        }
        return true
    }

    /** The first model that is ready, in fallback order — or nil when none is. */
    public func preferredReadyModel() -> SingModelDescriptor? {
        SingModelID.fallbackOrder
            .compactMap { SingModelCatalog.descriptor(for: $0) }
            .first { isReadyOnDisk($0) }
    }

    /** The first downloadable model in fallback order (for the "download" prompt). */
    public func preferredDownloadableModel() -> SingModelDescriptor? {
        SingModelID.fallbackOrder
            .compactMap { SingModelCatalog.descriptor(for: $0) }
            .first { $0.downloadable }
    }

    /** Bytes of downloaded models on disk. */
    public func totalSizeBytes() -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: modelsDirectory, includingPropertiesForKeys: [.fileSizeKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    // MARK: Download

    /**
     * Downloads [descriptor] with progress (0...1) reported on the main
     * actor. A download already in flight for the same model is shared,
     * not started twice. Throws `.modelNotConfigured` for a model with no
     * downloadable artifact (SCNet before conversion, UMX-HQ before
     * validation), `.downloadFailed` for network/HTTP failures, and
     * `.hashMismatch` when a file fails verification (the file is deleted).
     * Cancellation keeps the partial file, so the next attempt resumes.
     */
    public func download(
        _ descriptor: SingModelDescriptor,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard descriptor.downloadable else {
            let reason = descriptor.conversionStatus ?? "This model has no verified download yet."
            throw SingError.modelNotConfigured(reason)
        }
        lock.lock()
        if let existing = downloadTasks[descriptor.id] {
            lock.unlock()
            try await existing.value
            return
        }
        let task = Task<Void, Error> { [weak self] in
            guard let self else { throw SingError.cancelled }
            try await self.performDownload(descriptor, onProgress: onProgress)
        }
        downloadTasks[descriptor.id] = task
        lock.unlock()
        do {
            try await task.value
        } catch {
            throw error
        }
    }

    private func performDownload(
        _ descriptor: SingModelDescriptor,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws {
        defer {
            lock.lock()
            downloadTasks[descriptor.id] = nil
            downloadProgress[descriptor.id] = nil
            lock.unlock()
        }
        lock.lock()
        downloadErrors[descriptor.id] = nil
        lock.unlock()

        let dir = modelDirectory(for: descriptor.id)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let totalExpected = descriptor.totalDownloadSizeBytes ?? descriptor.files
            .compactMap(\.expectedSizeBytes).reduce(0, +)
        var downloadedBefore: Int64 = 0

        for file in descriptor.files {
            let target = dir.appendingPathComponent(file.relativePath)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let partURL = target.appendingPathExtension("part")
            var existingBytes = (try? FileManager.default.attributesOfItem(atPath: partURL.path)[.size] as? Int64) ?? 0
            if let expected = file.expectedSizeBytes, existingBytes > expected {
                try? FileManager.default.removeItem(at: partURL)
                existingBytes = 0
            }
            // A complete partial is verified, not re-downloaded. A corrupt
            // partial fails verification, is deleted, and downloads fresh.
            if let expected = file.expectedSizeBytes, existingBytes == expected {
                do {
                    try await verify(file: file, at: partURL)
                } catch {
                    existingBytes = 0
                    try? FileManager.default.removeItem(at: partURL)
                }
                if existingBytes == expected {
                    try moveVerified(partURL, to: target)
                    downloadedBefore += expected
                    reportProgress(downloadedBefore, total: totalExpected, onProgress: onProgress, id: descriptor.id)
                    continue
                }
            }
            try await downloadFile(
                file, to: partURL, resumingFrom: existingBytes,
                alreadyDownloaded: downloadedBefore, totalExpected: totalExpected,
                onProgress: onProgress, id: descriptor.id
            )
            try await verify(file: file, at: partURL)
            try moveVerified(partURL, to: target)
            downloadedBefore += (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? 0
            reportProgress(downloadedBefore, total: totalExpected, onProgress: onProgress, id: descriptor.id)
        }

        // All files verified: record the download so `state(of:)` trusts it.
        var sidecarFiles: [String: String] = [:]
        for file in descriptor.files {
            sidecarFiles[file.relativePath] = file.sha256Hex ?? "size:\(file.expectedSizeBytes ?? -1)"
        }
        let sidecar = DownloadSidecar(modelID: descriptor.id, downloadedAt: Date(), files: sidecarFiles)
        let sidecarURL = dir.appendingPathComponent("download.json")
        if let data = try? JSONEncoder().encode(sidecar) {
            try? data.write(to: sidecarURL, options: .atomic)
        }
    }

    private func reportProgress(
        _ done: Int64, total: Int64,
        onProgress: (@Sendable (Double) -> Void)?, id: SingModelID
    ) {
        let progress = total > 0 ? min(1, Double(done) / Double(total)) : 0
        lock.lock()
        downloadProgress[id] = progress
        lock.unlock()
        if let onProgress {
            Task { @MainActor in onProgress(progress) }
        }
    }

    /**
     * Fetches [file] into [partURL] in 1 MiB ranged requests, resuming from
     * [offset] when a partial file exists. A server that ignores the Range
     * header restarts the file from zero — never appended to a stale
     * partial. Progress is reported per chunk.
     */
    private func downloadFile(
        _ file: SingModelDownloadFile, to partURL: URL, resumingFrom offset: Int64,
        alreadyDownloaded: Int64, totalExpected: Int64,
        onProgress: (@Sendable (Double) -> Void)?, id: SingModelID
    ) async throws {
        var offset = offset
        let expected = file.expectedSizeBytes
        while true {
            try Task.checkCancellation()
            if let expected, offset >= expected { return }
            var request = URLRequest(url: file.url)
            if let expected {
                let end = min(offset + Self.chunkSize - 1, expected - 1)
                request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
            } else if offset > 0 {
                request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range")
            }
            let (data, response): (Data, URLResponse)
            do {
                (data, response) = try await session.data(for: request)
            } catch is CancellationError {
                throw SingError.cancelled
            } catch {
                throw SingError.downloadFailed(error.localizedDescription)
            }
            guard let http = response as? HTTPURLResponse else {
                throw SingError.downloadFailed("No HTTP response for \(file.relativePath).")
            }
            switch http.statusCode {
            case 200 where offset > 0:
                // The server ignored the Range header: restart this file, never append to a partial.
                try? FileManager.default.removeItem(at: partURL)
                offset = 0
                continue
            case 200, 206:
                break
            case 416:
                // The server says the range is unsatisfiable — the bytes on disk are all there are.
                return
            default:
                throw SingError.downloadFailed("HTTP \(http.statusCode) for \(file.relativePath).")
            }
            guard !data.isEmpty else { return }
            try append(data, to: partURL)
            offset += Int64(data.count)
            reportProgress(alreadyDownloaded + offset, total: totalExpected, onProgress: onProgress, id: id)
            if let expected, offset >= expected { return }
            if expected == nil, Int64(data.count) < Self.chunkSize { return }
        }
    }

    /** Appends [data] to [url], creating the file for the first chunk. */
    private func append(_ data: Data, to url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            guard let handle = try? FileHandle(forWritingTo: url) else {
                throw SingError.downloadFailed("Could not open the partial download.")
            }
            defer { try? handle.close() }
            do {
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } catch {
                throw SingError.downloadFailed("Could not write the partial download: \(error.localizedDescription)")
            }
        } else {
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                throw SingError.downloadFailed("Could not write the partial download: \(error.localizedDescription)")
            }
        }
    }

    private func verify(file: SingModelDownloadFile, at url: URL) async throws {
        if let expectedSize = file.expectedSizeBytes {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? -1
            guard size == expectedSize else {
                try? FileManager.default.removeItem(at: url)
                throw SingError.hashMismatch(file: file.relativePath)
            }
        }
        if let expectedHash = file.sha256Hex {
            let actual = await Task.detached { SingSHA256.hashFile(at: url) }.value
            guard actual?.lowercased() == expectedHash.lowercased() else {
                try? FileManager.default.removeItem(at: url)
                throw SingError.hashMismatch(file: file.relativePath)
            }
        }
    }

    private func moveVerified(_ partURL: URL, to target: URL) throws {
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: partURL, to: target)
    }

    private func readSidecar(for id: SingModelID) -> DownloadSidecar? {
        let url = modelDirectory(for: id).appendingPathComponent("download.json")
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DownloadSidecar.self, from: data)
    }

    // MARK: Delete

    /** Deletes the model and its compiled form. The sidecar goes with it, so the state returns to `.notDownloaded`. */
    public func delete(_ descriptor: SingModelDescriptor) {
        lock.lock()
        downloadTasks[descriptor.id]?.cancel()
        downloadTasks[descriptor.id] = nil
        downloadProgress[descriptor.id] = nil
        downloadErrors[descriptor.id] = nil
        lock.unlock()
        try? FileManager.default.removeItem(at: modelDirectory(for: descriptor.id))
    }
}
