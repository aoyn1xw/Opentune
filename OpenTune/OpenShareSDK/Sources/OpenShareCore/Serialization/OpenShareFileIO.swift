import Foundation

/** File I/O with limits and path-traversal protection. */
package enum OpenShareFileIO {
    /** Reads at most `OpenShareLimits.maxFileBytes`; throws `.fileTooLarge` otherwise. Only file URLs. */
    package static func read(_ url: URL) throws -> Data {
        try read(url, maxBytes: OpenShareLimits.maxFileBytes)
    }

    static func read(_ url: URL, maxBytes: Int64) throws -> Data {
        guard url.isFileURL else {
            throw OpenShareError.invalidURL(reason: "Only files on this device can be opened as playlist files.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw OpenShareError.notFound("The file “\(url.lastPathComponent)”")
        }
        if isDirectory.boolValue {
            throw OpenShareError.malformedFile("“\(url.lastPathComponent)” is a folder, not a playlist file.")
        }
        if let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber, size.int64Value > maxBytes {
            throw OpenShareError.fileTooLarge(limitBytes: maxBytes)
        }
        // The size can change (or be unknown) between the check and the read, so the read itself is capped too.
        let handle: FileHandle
        do {
            handle = try FileHandle(forReadingFrom: url)
        } catch {
            throw OpenShareError.malformedFile("“\(url.lastPathComponent)” couldn't be opened.")
        }
        defer { try? handle.close() }
        let data: Data
        do {
            data = try handle.read(upToCount: Int(maxBytes) + 1) ?? Data()
        } catch {
            throw OpenShareError.malformedFile("“\(url.lastPathComponent)” couldn't be read.")
        }
        if Int64(data.count) > maxBytes { throw OpenShareError.fileTooLarge(limitBytes: maxBytes) }
        return data
    }

    /**
     * Writes atomically into [directory] (created if needed) under a unique safe name; the result is
     * guaranteed to be inside [directory]. [filename] (default: the file's suggested name) is sanitized:
     * directories in it are never followed. An existing file is never replaced; " 2", " 3"… is appended.
     */
    @discardableResult
    package static func write(_ file: OpenShareEncodedFile, toDirectory directory: URL, filename: String? = nil) throws -> URL {
        guard directory.isFileURL else {
            throw OpenShareError.invalidURL(reason: "Playlist files can only be saved to a folder on this device.")
        }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw OpenShareError.storage("the folder “\(directory.lastPathComponent)” couldn't be created.")
        }
        let root = directory.standardizedFileURL.resolvingSymlinksInPath()
        let defaultExtension = OpenShareSerialization.codec(for: file.format)?.fileExtensions.first ?? file.format.rawValue
        let name = OpenShareSerialization.sanitizedFilename(filename ?? file.suggestedFilename, defaultExtension: defaultExtension)
        let ns = name as NSString
        let stem = ns.deletingPathExtension
        let ext = ns.pathExtension

        // Written whole to a temporary name first, then moved into place: readers never see a partial file,
        // and the move fails rather than replacing a file that appeared in the meantime.
        let temporary = root.appendingPathComponent(".openshare-\(UUID().uuidString).tmp", isDirectory: false)
        do {
            try file.data.write(to: temporary, options: [.atomic])
        } catch {
            throw OpenShareError.storage("the file couldn't be written to “\(directory.lastPathComponent)”.")
        }
        for attempt in 1...10_000 {
            let candidateName = attempt == 1 ? name : (ext.isEmpty ? "\(stem) \(attempt)" : "\(stem) \(attempt).\(ext)")
            let candidate = root.appendingPathComponent(candidateName, isDirectory: false)
            guard candidate.standardizedFileURL.deletingLastPathComponent().path == root.path else {
                try? fm.removeItem(at: temporary)
                throw OpenShareError.storage("the file name would leave the chosen folder.")
            }
            if fm.fileExists(atPath: candidate.path) { continue }
            do {
                try fm.moveItem(at: temporary, to: candidate)
                return candidate
            } catch {
                if fm.fileExists(atPath: candidate.path) { continue }
                try? fm.removeItem(at: temporary)
                throw OpenShareError.storage("the file couldn't be saved in “\(directory.lastPathComponent)”.")
            }
        }
        try? fm.removeItem(at: temporary)
        throw OpenShareError.storage("too many files named “\(name)” already exist.")
    }
}
