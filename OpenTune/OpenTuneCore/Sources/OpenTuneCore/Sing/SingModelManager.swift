import Foundation

public final class SingModelManager: @unchecked Sendable {
    public static let shared = SingModelManager()

    public enum ModelState: Equatable, Sendable {
        case notDownloaded
        case downloading(progress: Double)
        case ready
        case failed(SingError)
    }

    private struct DownloadSidecar: Codable {
        var modelID: SingModelID
        var downloadedAt: Date
        var files: [String: String]
    }

    private let baseDirectory: URL
    private let session: URLSession
    private let lock = NSLock()
    private var downloadTasks: [SingModelID: Task<Void, Error>] = [:]
    private var downloadProgress: [SingModelID: Double] = [:]
    private var lastReportedProgress: [SingModelID: Double] = [:]
    private var lastProgressEmitTime: [SingModelID: TimeInterval] = [:]
    private var downloadErrors: [SingModelID: SingError] = [:]

    private static let chunkSize: Int64 = 1024 * 1024
    private static let progressMinInterval: TimeInterval = 0.1
    private static let progressMinDelta: Double = 0.01

    public init(baseDirectory: URL? = nil, session: URLSession = OpenTuneNetwork.mediaSession) {
        let base = baseDirectory ?? FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("OpenTune", isDirectory: true)
        self.baseDirectory = base
        self.session = session
        try? FileManager.default.createDirectory(at: modelsDirectory, withIntermediateDirectories: true)
    }

    public var modelsDirectory: URL {
        baseDirectory.appendingPathComponent("SingModels", isDirectory: true)
    }

    public func modelDirectory(for id: SingModelID) -> URL {
        modelsDirectory.appendingPathComponent(id.rawValue, isDirectory: true)
    }

    public func packageURL(for id: SingModelID) -> URL? {
        let dir = modelDirectory(for: id)
        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else { return nil }
        return contents.first { $0.pathExtension == "mlpackage" }
    }

    public func compiledModelURL(for id: SingModelID) -> URL {
        modelDirectory(for: id).appendingPathComponent("compiled.mlmodelc")
    }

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

    public func preferredReadyModel() -> SingModelDescriptor? {
        SingModelID.fallbackOrder
            .compactMap { SingModelCatalog.descriptor(for: $0) }
            .first { isReadyOnDisk($0) }
    }

    public func preferredDownloadableModel() -> SingModelDescriptor? {
        SingModelID.fallbackOrder
            .compactMap { SingModelCatalog.descriptor(for: $0) }
            .first { $0.downloadable }
    }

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

    public func download(
        _ descriptor: SingModelDescriptor,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard descriptor.downloadable else {
            let reason = descriptor.conversionStatus ?? "This model has no verified download yet."
            throw SingError.modelNotConfigured(reason)
        }
        let task = lock.withLock { () -> Task<Void, Error> in
            if let existing = downloadTasks[descriptor.id] {
                return existing
            }
            let newTask = Task<Void, Error> { [weak self] in
                guard let self else { throw SingError.cancelled }
                try await self.performDownload(descriptor, onProgress: onProgress)
            }
            downloadTasks[descriptor.id] = newTask
            return newTask
        }
        try await task.value
    }

    private func performDownload(
        _ descriptor: SingModelDescriptor,
        onProgress: (@Sendable (Double) -> Void)?
    ) async throws {
        defer {
            lock.withLock {
                downloadTasks[descriptor.id] = nil
                downloadProgress[descriptor.id] = nil
                lastReportedProgress[descriptor.id] = nil
                lastProgressEmitTime[descriptor.id] = nil
            }
        }
        lock.withLock {
            downloadErrors[descriptor.id] = nil
            lastReportedProgress[descriptor.id] = nil
            lastProgressEmitTime[descriptor.id] = nil
        }

        do {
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
                reportProgress(downloadedBefore, total: totalExpected, force: true, onProgress: onProgress, id: descriptor.id)
            }

            var sidecarFiles: [String: String] = [:]
            for file in descriptor.files {
                sidecarFiles[file.relativePath] = file.sha256Hex ?? "size:\(file.expectedSizeBytes ?? -1)"
            }
            let sidecar = DownloadSidecar(modelID: descriptor.id, downloadedAt: Date(), files: sidecarFiles)
            let sidecarURL = dir.appendingPathComponent("download.json")
            if let data = try? JSONEncoder().encode(sidecar) {
                try? data.write(to: sidecarURL, options: .atomic)
            }
        } catch is CancellationError {
            throw SingError.cancelled
        } catch let error as SingError {
            if error != .cancelled {
                lock.withLock { downloadErrors[descriptor.id] = error }
            }
            throw error
        } catch {
            let wrapped = SingError.downloadFailed(error.localizedDescription)
            lock.withLock { downloadErrors[descriptor.id] = wrapped }
            throw wrapped
        }
    }

    private func reportProgress(
        _ done: Int64, total: Int64,
        force: Bool = false,
        onProgress: (@Sendable (Double) -> Void)?, id: SingModelID
    ) {
        let progress = total > 0 ? min(1, Double(done) / Double(total)) : 0
        let now = ProcessInfo.processInfo.systemUptime
        let shouldEmit: Bool = lock.withLock {
            downloadProgress[id] = progress
            if force || progress >= 1.0 {
                lastReportedProgress[id] = progress
                lastProgressEmitTime[id] = now
                return true
            }
            guard let prevProgress = lastReportedProgress[id],
                  let prevTime = lastProgressEmitTime[id] else {
                lastReportedProgress[id] = progress
                lastProgressEmitTime[id] = now
                return true
            }
            if (progress - prevProgress) >= Self.progressMinDelta && (now - prevTime) >= Self.progressMinInterval {
                lastReportedProgress[id] = progress
                lastProgressEmitTime[id] = now
                return true
            }
            return false
        }
        if shouldEmit, let onProgress {
            Task { @MainActor in onProgress(progress) }
        }
    }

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
            let (data, http) = try await fetchChunk(request, file: file)
            switch http.statusCode {
            case 200 where offset > 0:
                try? FileManager.default.removeItem(at: partURL)
                offset = 0
                continue
            case 200, 206:
                break
            case 416:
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

    private func fetchChunk(
        _ request: URLRequest,
        file: SingModelDownloadFile
    ) async throws -> (Data, HTTPURLResponse) {
        let policy = RetryPolicy.download
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    throw SingError.downloadFailed("No HTTP response for \(file.relativePath).")
                }
                if policy.isRetryable(status: http.statusCode) {
                    attempt += 1
                    let retryAfter = RetryPolicy.parseRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                    if let delay = policy.delay(forAttempt: attempt, retryAfter: retryAfter) {
                        try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                        continue
                    }
                }
                return (data, http)
            } catch is CancellationError {
                throw SingError.cancelled
            } catch let error as SingError {
                throw error
            } catch {
                attempt += 1
                if policy.isRetryable(error: error), let delay = policy.delay(forAttempt: attempt) {
                    try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    continue
                }
                throw SingError.downloadFailed(error.localizedDescription)
            }
        }
    }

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

    public func delete(_ descriptor: SingModelDescriptor) {
        lock.lock()
        downloadTasks[descriptor.id]?.cancel()
        downloadTasks[descriptor.id] = nil
        downloadProgress[descriptor.id] = nil
        lastReportedProgress[descriptor.id] = nil
        lastProgressEmitTime[descriptor.id] = nil
        downloadErrors[descriptor.id] = nil
        lock.unlock()
        try? FileManager.default.removeItem(at: modelDirectory(for: descriptor.id))
    }
}
