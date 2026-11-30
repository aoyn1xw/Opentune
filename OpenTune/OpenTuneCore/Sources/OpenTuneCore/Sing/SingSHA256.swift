import Foundation

/**
 * SHA-256 (FIPS 180-4), pure Swift, so model and stem integrity can be
 * verified on every platform OpenTuneCore builds on — including Linux,
 * where CryptoKit does not exist. Verified against the NIST test vectors
 * in `SingTests` (`""`, `"abc"`, and the million-`"a"` message).
 *
 * `SingSHA256.hash` is the one-shot form; `Hasher` streams, so a
 * multi-hundred-megabyte model file is never held in memory to hash it.
 */
public enum SingSHA256 {
    public static let digestLength = 32

    private static let k: [UInt32] = [
        0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
        0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
        0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
        0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
        0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
        0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
        0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
        0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2
    ]

    private static let initialHash: [UInt32] = [
        0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
        0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
    ]

    /** SHA-256 of [data], as lowercase hex. */
    public static func hash(_ data: Data) -> String {
        var hasher = Hasher()
        hasher.update(data)
        return hasher.finalizeHex()
    }

    /** SHA-256 of the file at [url], streamed in 1 MiB chunks. Nil when the file cannot be read. */
    public static func hashFile(at url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Hasher()
        while true {
            guard let chunk = try? handle.read(upToCount: 1024 * 1024), !chunk.isEmpty else { break }
            hasher.update(chunk)
        }
        return hasher.finalizeHex()
    }

    public struct Hasher {
        private var h = SingSHA256.initialHash
        private var buffer = Data()
        private var totalBytes: UInt64 = 0

        public init() {}

        public mutating func update(_ data: Data) {
            totalBytes += UInt64(data.count)
            buffer.append(data)
            while buffer.count >= 64 {
                processBlock(buffer.prefix(64))
                buffer.removeFirst(64)
            }
        }

        public mutating func finalize() -> [UInt8] {
            var padded = buffer
            let bitLength = totalBytes * 8
            padded.append(0x80)
            while padded.count % 64 != 56 { padded.append(0) }
            var lengthBigEndian = bitLength.bigEndian
            withUnsafeBytes(of: &lengthBigEndian) { padded.append(contentsOf: $0) }
            var index = padded.startIndex
            while index < padded.endIndex {
                processBlock(padded[index..<(index + 64)])
                index += 64
            }
            var digest = [UInt8]()
            digest.reserveCapacity(32)
            for value in h {
                digest.append(UInt8((value >> 24) & 0xff))
                digest.append(UInt8((value >> 16) & 0xff))
                digest.append(UInt8((value >> 8) & 0xff))
                digest.append(UInt8(value & 0xff))
            }
            return digest
        }

        public mutating func finalizeHex() -> String {
            finalize().map { String(format: "%02x", $0) }.joined()
        }

        private mutating func processBlock(_ block: Data) {
            var w = [UInt32](repeating: 0, count: 64)
            for i in 0..<16 {
                let offset = block.startIndex + i * 4
                w[i] = UInt32(block[offset]) << 24
                    | UInt32(block[offset + 1]) << 16
                    | UInt32(block[offset + 2]) << 8
                    | UInt32(block[offset + 3])
            }
            for i in 16..<64 {
                let s0 = w[i - 15].rotateRight(7) ^ w[i - 15].rotateRight(18) ^ (w[i - 15] >> 3)
                let s1 = w[i - 2].rotateRight(17) ^ w[i - 2].rotateRight(19) ^ (w[i - 2] >> 10)
                w[i] = w[i - 16] &+ s0 &+ w[i - 7] &+ s1
            }
            var (a, b, c, d, e, f, g, hh) = (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7])
            for i in 0..<64 {
                let s1 = e.rotateRight(6) ^ e.rotateRight(11) ^ e.rotateRight(25)
                let ch = (e & f) ^ (~e & g)
                let temp1 = hh &+ s1 &+ ch &+ SingSHA256.k[i] &+ w[i]
                let s0 = a.rotateRight(2) ^ a.rotateRight(13) ^ a.rotateRight(22)
                let maj = (a & b) ^ (a & c) ^ (b & c)
                let temp2 = s0 &+ maj
                hh = g
                g = f
                f = e
                e = d &+ temp1
                d = c
                c = b
                b = a
                a = temp1 &+ temp2
            }
            h[0] = h[0] &+ a
            h[1] = h[1] &+ b
            h[2] = h[2] &+ c
            h[3] = h[3] &+ d
            h[4] = h[4] &+ e
            h[5] = h[5] &+ f
            h[6] = h[6] &+ g
            h[7] = h[7] &+ hh
        }
    }
}

private extension UInt32 {
    func rotateRight(_ n: UInt32) -> UInt32 {
        (self >> n) | (self << (32 - n))
    }
}
