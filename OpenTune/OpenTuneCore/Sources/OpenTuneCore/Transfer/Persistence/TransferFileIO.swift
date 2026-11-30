import Foundation

/** Shared file helpers for the transfer stores: atomic writes and moving unreadable files aside. */
enum TransferFileIO {
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func ensureDirectory(_ directory: URL) throws {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw TransferError.storage(error.localizedDescription)
        }
    }

    /** Writes [data] to [url] atomically (temporary file + rename), so a crash never leaves a half-written file. */
    static func writeAtomically(_ data: Data, to url: URL) throws {
        do {
            try ensureDirectory(url.deletingLastPathComponent())
            try data.write(to: url, options: .atomic)
        } catch let error as TransferError {
            throw error
        } catch {
            throw TransferError.storage(error.localizedDescription)
        }
    }

    /** Renames an unreadable file to `<name>.corrupt` (or `<name>.<timestamp>.corrupt` if taken) so it is kept but skipped. */
    @discardableResult
    static func moveAside(_ url: URL) -> URL? {
        let fm = FileManager.default
        var target = url.appendingPathExtension("corrupt")
        if fm.fileExists(atPath: target.path) {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            target = url.appendingPathExtension("\(stamp)").appendingPathExtension("corrupt")
        }
        do {
            try fm.moveItem(at: url, to: target)
            return target
        } catch {
            return nil
        }
    }

    /** Reads only the `schemaVersion` key of a document, if it is a JSON object that has one. */
    static func schemaVersion(of data: Data) -> Int? {
        struct Probe: Decodable { var schemaVersion: Int? }
        return (try? JSONDecoder().decode(Probe.self, from: data))?.schemaVersion
    }
}
