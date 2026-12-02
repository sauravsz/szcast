import Foundation

/// Pure Swift RFC 7693 BLAKE2b digest and RFC 9106 variable-length H' helper.
struct KdbxBlake2b: Sendable {
    private static let iv: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
        0x6a09_e667_f3bc_c908, 0xbb67_ae85_84ca_a73b,
        0x3c6e_f372_fe94_f82b, 0xa54f_f53a_5f1d_36f1,
        0x510e_527f_ade6_82d1, 0x9b05_688c_2b3e_6c1f,
        0x1f83_d9ab_fb41_bd6b, 0x5be0_cd19_137e_2179
    )

    private static let sigma: [[Int]] = [
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3],
        [11, 8, 12, 0, 5, 2, 15, 13, 10, 14, 3, 6, 7, 1, 9, 4],
        [7, 9, 3, 1, 13, 12, 11, 14, 2, 6, 5, 10, 4, 0, 15, 8],
        [9, 0, 5, 7, 2, 4, 10, 15, 14, 1, 11, 12, 6, 8, 3, 13],
        [2, 12, 6, 10, 0, 11, 8, 3, 4, 13, 7, 5, 15, 14, 1, 9],
        [12, 5, 1, 15, 14, 13, 4, 10, 0, 7, 6, 3, 9, 2, 8, 11],
        [13, 11, 7, 14, 12, 1, 3, 9, 5, 0, 15, 4, 8, 6, 2, 10],
        [6, 15, 14, 9, 11, 3, 0, 8, 12, 2, 13, 7, 1, 4, 10, 5],
        [10, 2, 8, 4, 7, 6, 1, 5, 15, 11, 9, 14, 3, 12, 13, 0],
        [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15],
        [14, 10, 4, 8, 9, 15, 13, 6, 1, 12, 0, 2, 11, 7, 5, 3]
    ]

    private var state: [UInt64]
    private var buffer = [UInt8](repeating: 0, count: 128)
    private var bufferLength = 0
    private var totalLow: UInt64 = 0
    private var totalHigh: UInt64 = 0
    let outputLength: Int

    init(outputLength: Int = 64, key: [UInt8] = []) {
        let outLen = min(max(outputLength, 1), 64)
        self.outputLength = outLen
        self.state = [
            Self.iv.0, Self.iv.1, Self.iv.2, Self.iv.3,
            Self.iv.4, Self.iv.5, Self.iv.6, Self.iv.7
        ]
        let keyLen = min(key.count, 64)
        self.state[0] ^= 0x0101_0000 ^ (UInt64(keyLen) << 8) ^ UInt64(outLen)
        if keyLen > 0 {
            var padded = [UInt8](repeating: 0, count: 128)
            for i in 0..<keyLen { padded[i] = key[i] }
            update(padded)
        }
    }

    mutating func update(_ bytes: [UInt8]) {
        bytes.withUnsafeBytes { raw in
            update(raw)
        }
    }

    mutating func update(_ data: Data) {
        data.withUnsafeBytes { raw in
            update(raw)
        }
    }

    mutating func update(_ raw: UnsafeRawBufferPointer) {
        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self), !raw.isEmpty else {
            return
        }
        var offset = 0
        var remaining = raw.count

        if bufferLength > 0 {
            let space = 128 - bufferLength
            if remaining > space {
                for i in 0..<space {
                    buffer[bufferLength + i] = base[offset + i]
                }
                addBytes(128)
                buffer.withUnsafeBytes { bufRaw in
                    if let bufBase = bufRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                        compress(bufBase, isLast: false)
                    }
                }
                bufferLength = 0
                offset += space
                remaining -= space
            }
        }

        while remaining > 128 {
            addBytes(128)
            compress(base + offset, isLast: false)
            offset += 128
            remaining -= 128
        }

        if remaining > 0 {
            for i in 0..<remaining {
                buffer[bufferLength + i] = base[offset + i]
            }
            bufferLength += remaining
        }
    }

    mutating func finalize() -> [UInt8] {
        addBytes(UInt64(bufferLength))
        if bufferLength < 128 {
            for i in bufferLength..<128 {
                buffer[i] = 0
            }
        }
        buffer.withUnsafeBytes { bufRaw in
            if let bufBase = bufRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) {
                compress(bufBase, isLast: true)
            }
        }

        var result = [UInt8](repeating: 0, count: outputLength)
        for i in 0..<outputLength {
            let word = state[i >> 3]
            result[i] = UInt8(truncatingIfNeeded: word >> ((i & 7) * 8))
        }
        return result
    }

    static func hash(_ data: Data, key: [UInt8] = [], outputLength: Int = 64) -> [UInt8] {
        var hasher = KdbxBlake2b(outputLength: outputLength, key: key)
        hasher.update(data)
        return hasher.finalize()
    }

    static func hash(_ bytes: [UInt8], key: [UInt8] = [], outputLength: Int = 64) -> [UInt8] {
        var hasher = KdbxBlake2b(outputLength: outputLength, key: key)
        hasher.update(bytes)
        return hasher.finalize()
    }

    /// RFC 9106 variable-length H' hash built on top of BLAKE2b.
    static func longHash(_ input: [UInt8], outputLength: Int) -> [UInt8] {
        var outLenLE = UInt32(outputLength).littleEndian
        if outputLength <= 64 {
            var hasher = KdbxBlake2b(outputLength: outputLength)
            withUnsafeBytes(of: &outLenLE) { hasher.update($0) }
            hasher.update(input)
            return hasher.finalize()
        }

        var result = [UInt8]()
        result.reserveCapacity(outputLength)

        var first = KdbxBlake2b(outputLength: 64)
        withUnsafeBytes(of: &outLenLE) { first.update($0) }
        first.update(input)
        var v = first.finalize()
        result.append(contentsOf: v.prefix(32))

        var remaining = outputLength - 32
        while remaining > 64 {
            v = hash(v, outputLength: 64)
            result.append(contentsOf: v.prefix(32))
            remaining -= 32
        }

        let last = hash(v, outputLength: remaining)
        result.append(contentsOf: last)
        return result
    }

    private mutating func addBytes(_ count: UInt64) {
        let (sum, overflow) = totalLow.addingReportingOverflow(count)
        totalLow = sum
        if overflow {
            totalHigh &+= 1
        }
    }

    private mutating func compress(_ block: UnsafePointer<UInt8>, isLast: Bool) {
        var v0 = state[0], v1 = state[1], v2 = state[2], v3 = state[3]
        var v4 = state[4], v5 = state[5], v6 = state[6], v7 = state[7]
        var v8 = Self.iv.0, v9 = Self.iv.1, v10 = Self.iv.2, v11 = Self.iv.3
        var v12 = Self.iv.4 ^ totalLow
        var v13 = Self.iv.5 ^ totalHigh
        var v14 = isLast ? (Self.iv.6 ^ 0xFFFF_FFFF_FFFF_FFFF) : Self.iv.6
        var v15 = Self.iv.7

        let m = UnsafeMutablePointer<UInt64>.allocate(capacity: 16)
        defer { m.deallocate() }
        for i in 0..<16 {
            m[i] = loadLE64(block, wordIndex: i)
        }

        @inline(__always)
        func rotr(_ x: UInt64, _ n: UInt64) -> UInt64 {
            (x >> n) | (x << (64 - n))
        }

        @inline(__always)
        func mix(
            _ a: inout UInt64, _ b: inout UInt64, _ c: inout UInt64, _ d: inout UInt64,
            _ x: UInt64, _ y: UInt64
        ) {
            a = a &+ b &+ x
            d = rotr(d ^ a, 32)
            c = c &+ d
            b = rotr(b ^ c, 24)
            a = a &+ b &+ y
            d = rotr(d ^ a, 16)
            c = c &+ d
            b = rotr(b ^ c, 63)
        }

        for round in 0..<12 {
            let s = Self.sigma[round]
            mix(&v0, &v4, &v8, &v12, m[s[0]], m[s[1]])
            mix(&v1, &v5, &v9, &v13, m[s[2]], m[s[3]])
            mix(&v2, &v6, &v10, &v14, m[s[4]], m[s[5]])
            mix(&v3, &v7, &v11, &v15, m[s[6]], m[s[7]])
            mix(&v0, &v5, &v10, &v15, m[s[8]], m[s[9]])
            mix(&v1, &v6, &v11, &v12, m[s[10]], m[s[11]])
            mix(&v2, &v7, &v8, &v13, m[s[12]], m[s[13]])
            mix(&v3, &v4, &v9, &v14, m[s[14]], m[s[15]])
        }

        state[0] ^= v0 ^ v8
        state[1] ^= v1 ^ v9
        state[2] ^= v2 ^ v10
        state[3] ^= v3 ^ v11
        state[4] ^= v4 ^ v12
        state[5] ^= v5 ^ v13
        state[6] ^= v6 ^ v14
        state[7] ^= v7 ^ v15
    }

    @inline(__always)
    private func loadLE64(_ ptr: UnsafePointer<UInt8>, wordIndex: Int) -> UInt64 {
        let base = wordIndex * 8
        return UInt64(ptr[base])
            | (UInt64(ptr[base + 1]) << 8)
            | (UInt64(ptr[base + 2]) << 16)
            | (UInt64(ptr[base + 3]) << 24)
            | (UInt64(ptr[base + 4]) << 32)
            | (UInt64(ptr[base + 5]) << 40)
            | (UInt64(ptr[base + 6]) << 48)
            | (UInt64(ptr[base + 7]) << 56)
    }
}
