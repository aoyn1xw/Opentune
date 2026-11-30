import Foundation

enum OpenShareTextDecoding {
    static func decode(_ data: Data) -> (text: String, encoding: String.Encoding)? {
        let bytes = [UInt8](data.prefix(4))
        func at(_ i: Int) -> UInt8? { i < bytes.count ? bytes[i] : nil }

        if at(0) == 0xEF, at(1) == 0xBB, at(2) == 0xBF {
            return finish(data.dropFirst(3), .utf8)
        }
        if at(0) == 0x00, at(1) == 0x00, at(2) == 0xFE, at(3) == 0xFF {
            return finish(data.dropFirst(4), .utf32BigEndian)
        }
        if at(0) == 0xFF, at(1) == 0xFE, at(2) == 0x00, at(3) == 0x00 {
            return finish(data.dropFirst(4), .utf32LittleEndian)
        }
        if at(0) == 0xFE, at(1) == 0xFF {
            return finish(data.dropFirst(2), .utf16BigEndian)
        }
        if at(0) == 0xFF, at(1) == 0xFE {
            return finish(data.dropFirst(2), .utf16LittleEndian)
        }

        if data.isEmpty { return ("", .utf8) }

        let sample = data.prefix(4096)
        var evenNULs = 0
        var oddNULs = 0
        for (i, b) in sample.enumerated() where b == 0 {
            if i % 2 == 0 { evenNULs += 1 } else { oddNULs += 1 }
        }
        let pairs = max(1, sample.count / 2)
        if sample.count >= 2 {
            if oddNULs * 10 >= pairs * 3, evenNULs * 10 < pairs, let r = finish(data, .utf16LittleEndian) { return r }
            if evenNULs * 10 >= pairs * 3, oddNULs * 10 < pairs, let r = finish(data, .utf16BigEndian) { return r }
        }

        if let r = finish(data, .utf8) { return r }
        if !containsUndefinedWindows1252(data), let r = finish(data, .windowsCP1252) { return r }
        return finish(data, .isoLatin1)
    }

    private static func containsUndefinedWindows1252(_ data: Data) -> Bool {
        data.contains { $0 == 0x81 || $0 == 0x8D || $0 == 0x8F || $0 == 0x90 || $0 == 0x9D }
    }

    private static func finish(_ data: Data.SubSequence, _ encoding: String.Encoding) -> (text: String, encoding: String.Encoding)? {
        guard var text = String(data: Data(data), encoding: encoding) else { return nil }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        return (normalizeLineEndings(text), encoding)
    }

    static func normalizeLineEndings(_ text: String) -> String {
        guard text.utf8.contains(0x0D) else { return text }
        var out = [UInt8]()
        out.reserveCapacity(text.utf8.count)
        var previousCR = false
        for b in text.utf8 {
            if b == 0x0D {
                out.append(0x0A)
                previousCR = true
            } else {
                if !(b == 0x0A && previousCR) { out.append(b) }
                previousCR = false
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    static func looksBinary(_ text: String) -> Bool {
        for b in text.utf8 where b < 0x20 || b == 0x7F {
            if b != 0x09 && b != 0x0A && b != 0x0C && b != 0x0D { return true }
        }
        return false
    }
}
