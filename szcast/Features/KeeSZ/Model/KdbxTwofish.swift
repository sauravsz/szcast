import Foundation

/// Pure Swift Schneier Twofish-256 ECB and CBC-PKCS7 cipher for KDB and KDBX vaults.
struct KdbxTwofish: Sendable {
    enum TwofishError: Error {
        case invalidKeyOrIV
        case invalidPadding
    }

    private static let q0T0: [UInt8] = [8, 1, 7, 13, 6, 15, 3, 2, 0, 11, 5, 9, 14, 12, 10, 4]
    private static let q0T1: [UInt8] = [14, 12, 11, 8, 1, 2, 3, 5, 15, 4, 10, 6, 7, 0, 9, 13]
    private static let q0T2: [UInt8] = [11, 10, 5, 14, 6, 13, 9, 0, 12, 8, 15, 3, 2, 4, 7, 1]
    private static let q0T3: [UInt8] = [13, 7, 15, 4, 1, 2, 6, 14, 9, 11, 3, 0, 8, 5, 12, 10]

    private static let q1T0: [UInt8] = [2, 8, 11, 13, 15, 7, 6, 14, 3, 1, 9, 4, 0, 10, 12, 5]
    private static let q1T1: [UInt8] = [1, 14, 2, 11, 4, 12, 3, 7, 6, 13, 10, 5, 15, 9, 0, 8]
    private static let q1T2: [UInt8] = [4, 12, 7, 5, 1, 6, 9, 10, 0, 14, 13, 8, 2, 11, 3, 15]
    private static let q1T3: [UInt8] = [11, 9, 5, 1, 12, 3, 13, 14, 6, 4, 7, 15, 2, 0, 8, 10]

    private static let rsMatrix: [[UInt8]] = [
        [0x01, 0xA4, 0x55, 0x87, 0x5A, 0x58, 0xDB, 0x9E],
        [0xA4, 0x56, 0x82, 0xF3, 0x1E, 0xC6, 0x68, 0xE5],
        [0x02, 0xA1, 0xFC, 0xC1, 0x47, 0xAE, 0x3D, 0x19],
        [0xA4, 0x55, 0x87, 0x5A, 0x58, 0xDB, 0x9E, 0x03]
    ]

    private static let q0Table: [UInt8] = buildQTable(q0T0, q0T1, q0T2, q0T3)
    private static let q1Table: [UInt8] = buildQTable(q1T0, q1T1, q1T2, q1T3)
    private static let mdsTable: [[UInt32]] = buildMDSTables()

    private let subkeys: [UInt32]
    private let sBox0: [UInt32]
    private let sBox1: [UInt32]
    private let sBox2: [UInt32]
    private let sBox3: [UInt32]

    init(key: Data) throws {
        guard key.count == 32 else { throw TwofishError.invalidKeyOrIV }
        let bytes = [UInt8](key)
        var me = [UInt32](repeating: 0, count: 4)
        var mo = [UInt32](repeating: 0, count: 4)
        var sVec = [UInt32](repeating: 0, count: 4)

        for i in 0..<4 {
            let evenWord = Self.loadLE32(bytes, i * 8)
            let oddWord = Self.loadLE32(bytes, i * 8 + 4)
            me[i] = evenWord
            mo[i] = oddWord
            sVec[3 - i] = Self.rsMultiply(bytes, offset: i * 8)
        }

        let rho: UInt32 = 0x0101_0101
        var keys = [UInt32](repeating: 0, count: 40)
        for i in 0..<20 {
            let a = Self.hWord(UInt32(i * 2) &* rho, lVec: me)
            let b = Self.rotl32(Self.hWord(UInt32(i * 2 + 1) &* rho, lVec: mo), 8)
            let sum = a &+ b
            keys[i * 2] = sum
            keys[i * 2 + 1] = Self.rotl32(sum &+ b, 9)
        }
        self.subkeys = keys

        var box0 = [UInt32](repeating: 0, count: 256)
        var box1 = [UInt32](repeating: 0, count: 256)
        var box2 = [UInt32](repeating: 0, count: 256)
        var box3 = [UInt32](repeating: 0, count: 256)
        let sBytes = sVec.flatMap { Self.bytesLE($0) }

        for i in 0..<256 {
            let x0 = Int(Self.q0Table[i])
            let x1 = Int(Self.q1Table[i])
            let a0 = Self.q0Table[Int(Self.q1Table[x1 ^ Int(sBytes[12])] ^ sBytes[8])]
            let y0 = Self.q0Table[Int(a0 ^ sBytes[4])] ^ sBytes[0]
            let a1 = Self.q1Table[Int(Self.q1Table[x0 ^ Int(sBytes[13])] ^ sBytes[9])]
            let y1 = Self.q0Table[Int(a1 ^ sBytes[5])] ^ sBytes[1]
            let a2 = Self.q0Table[Int(Self.q0Table[x0 ^ Int(sBytes[14])] ^ sBytes[10])]
            let y2 = Self.q1Table[Int(a2 ^ sBytes[6])] ^ sBytes[2]
            let a3 = Self.q1Table[Int(Self.q0Table[x1 ^ Int(sBytes[15])] ^ sBytes[11])]
            let y3 = Self.q1Table[Int(a3 ^ sBytes[7])] ^ sBytes[3]
            box0[i] = Self.mdsTable[0][Int(Self.q1Table[Int(y0)])]
            box1[i] = Self.mdsTable[1][Int(Self.q0Table[Int(y1)])]
            box2[i] = Self.mdsTable[2][Int(Self.q1Table[Int(y2)])]
            box3[i] = Self.mdsTable[3][Int(Self.q0Table[Int(y3)])]
        }
        self.sBox0 = box0
        self.sBox1 = box1
        self.sBox2 = box2
        self.sBox3 = box3
    }

    func encryptBlock(_ block: [UInt8]) -> [UInt8] {
        var r0 = Self.loadLE32(block, 0) ^ subkeys[0]
        var r1 = Self.loadLE32(block, 4) ^ subkeys[1]
        var r2 = Self.loadLE32(block, 8) ^ subkeys[2]
        var r3 = Self.loadLE32(block, 12) ^ subkeys[3]

        for round in 0..<16 {
            let (t0, t1) = gPair(r0, r1)
            let kIdx = 8 + round * 2
            let f0 = (t0 &+ t1 &+ subkeys[kIdx])
            let f1 = (t0 &+ (t1 << 1) &+ subkeys[kIdx + 1])
            let newR2 = Self.rotr32(r2 ^ f0, 1)
            let newR3 = Self.rotl32(r3, 1) ^ f1
            r2 = r0
            r3 = r1
            r0 = newR2
            r1 = newR3
        }

        let out0 = r2 ^ subkeys[4]
        let out1 = r3 ^ subkeys[5]
        let out2 = r0 ^ subkeys[6]
        let out3 = r1 ^ subkeys[7]
        return Self.bytesLE(out0) + Self.bytesLE(out1) + Self.bytesLE(out2) + Self.bytesLE(out3)
    }

    func decryptBlock(_ block: [UInt8]) -> [UInt8] {
        var r2 = Self.loadLE32(block, 0) ^ subkeys[4]
        var r3 = Self.loadLE32(block, 4) ^ subkeys[5]
        var r0 = Self.loadLE32(block, 8) ^ subkeys[6]
        var r1 = Self.loadLE32(block, 12) ^ subkeys[7]

        for round in (0..<16).reversed() {
            let (t0, t1) = gPair(r2, r3)
            let kIdx = 8 + round * 2
            let f0 = t0 &+ t1 &+ subkeys[kIdx]
            let f1 = t0 &+ (t1 << 1) &+ subkeys[kIdx + 1]
            let oldR0 = r2
            let oldR1 = r3
            r2 = Self.rotl32(r0, 1) ^ f0
            r3 = Self.rotr32(r1 ^ f1, 1)
            r0 = oldR0
            r1 = oldR1
        }

        let out0 = r0 ^ subkeys[0]
        let out1 = r1 ^ subkeys[1]
        let out2 = r2 ^ subkeys[2]
        let out3 = r3 ^ subkeys[3]
        return Self.bytesLE(out0) + Self.bytesLE(out1) + Self.bytesLE(out2) + Self.bytesLE(out3)
    }

    func encryptCBC(_ data: Data, iv: Data) throws -> Data {
        guard iv.count == 16 else { throw TwofishError.invalidKeyOrIV }
        let padLen = 16 - (data.count % 16)
        var padded = [UInt8](data)
        padded.append(contentsOf: repeatElement(UInt8(padLen), count: padLen))

        var chain = [UInt8](iv)
        var out = [UInt8]()
        out.reserveCapacity(padded.count)
        for offset in stride(from: 0, to: padded.count, by: 16) {
            var block = [UInt8](repeating: 0, count: 16)
            for i in 0..<16 {
                block[i] = padded[offset + i] ^ chain[i]
            }
            let encrypted = encryptBlock(block)
            out.append(contentsOf: encrypted)
            chain = encrypted
        }
        return Data(out)
    }

    func decryptCBC(_ data: Data, iv: Data) throws -> Data {
        guard iv.count == 16, !data.isEmpty, data.count % 16 == 0 else {
            throw TwofishError.invalidKeyOrIV
        }
        let ct = [UInt8](data)
        var chain = [UInt8](iv)
        var out = [UInt8]()
        out.reserveCapacity(ct.count)
        for offset in stride(from: 0, to: ct.count, by: 16) {
            let block = Array(ct[offset..<(offset + 16)])
            let dec = decryptBlock(block)
            for i in 0..<16 {
                out.append(dec[i] ^ chain[i])
            }
            chain = block
        }
        guard let padByte = out.last else { throw TwofishError.invalidPadding }
        let padLen = Int(padByte)
        guard padLen >= 1, padLen <= 16, padLen <= out.count else {
            throw TwofishError.invalidPadding
        }
        for i in (out.count - padLen)..<out.count where out[i] != padByte {
            throw TwofishError.invalidPadding
        }
        out.removeLast(padLen)
        return Data(out)
    }

    @inline(__always)
    private func gPair(_ x0: UInt32, _ x1: UInt32) -> (UInt32, UInt32) {
        let g0 = sBox0[Int(x0 & 0xFF)]
            ^ sBox1[Int((x0 >> 8) & 0xFF)]
            ^ sBox2[Int((x0 >> 16) & 0xFF)]
            ^ sBox3[Int((x0 >> 24) & 0xFF)]
        let r1 = Self.rotl32(x1, 8)
        let g1 = sBox0[Int(r1 & 0xFF)]
            ^ sBox1[Int((r1 >> 8) & 0xFF)]
            ^ sBox2[Int((r1 >> 16) & 0xFF)]
            ^ sBox3[Int((r1 >> 24) & 0xFF)]
        return (g0, g1)
    }

    private static func hWord(_ x: UInt32, lVec: [UInt32]) -> UInt32 {
        var b0 = UInt8(x & 0xFF)
        var b1 = UInt8((x >> 8) & 0xFF)
        var b2 = UInt8((x >> 16) & 0xFF)
        var b3 = UInt8((x >> 24) & 0xFF)
        let lBytes = lVec.flatMap { bytesLE($0) }

        b0 = q1Table[Int(b0)] ^ lBytes[12]
        b1 = q0Table[Int(b1)] ^ lBytes[13]
        b2 = q0Table[Int(b2)] ^ lBytes[14]
        b3 = q1Table[Int(b3)] ^ lBytes[15]

        b0 = q1Table[Int(b0)] ^ lBytes[8]
        b1 = q1Table[Int(b1)] ^ lBytes[9]
        b2 = q0Table[Int(b2)] ^ lBytes[10]
        b3 = q0Table[Int(b3)] ^ lBytes[11]

        b0 = q0Table[Int(b0)] ^ lBytes[4]
        b1 = q1Table[Int(b1)] ^ lBytes[5]
        b2 = q0Table[Int(b2)] ^ lBytes[6]
        b3 = q1Table[Int(b3)] ^ lBytes[7]

        b0 = q0Table[Int(b0)] ^ lBytes[0]
        b1 = q0Table[Int(b1)] ^ lBytes[1]
        b2 = q1Table[Int(b2)] ^ lBytes[2]
        b3 = q1Table[Int(b3)] ^ lBytes[3]

        return mdsTable[0][Int(q1Table[Int(b0)])]
            ^ mdsTable[1][Int(q0Table[Int(b1)])]
            ^ mdsTable[2][Int(q1Table[Int(b2)])]
            ^ mdsTable[3][Int(q0Table[Int(b3)])]
    }

    private static func buildQTable(
        _ t0: [UInt8], _ t1: [UInt8], _ t2: [UInt8], _ t3: [UInt8]
    ) -> [UInt8] {
        func ror4(_ v: UInt8) -> UInt8 { ((v >> 1) | (v << 3)) & 0x0F }
        return (0..<256).map { value in
            let a0 = UInt8(value >> 4)
            let b0 = UInt8(value & 0x0F)
            let a1 = a0 ^ b0
            let b1 = a0 ^ ror4(b0) ^ ((8 &* a0) & 0x0F)
            let a2 = t0[Int(a1)]
            let b2 = t1[Int(b1)]
            let a3 = a2 ^ b2
            let b3 = a2 ^ ror4(b2) ^ ((8 &* a2) & 0x0F)
            let a4 = t2[Int(a3)]
            let b4 = t3[Int(b3)]
            return (b4 << 4) | a4
        }
    }

    private static func buildMDSTables() -> [[UInt32]] {
        let matrix: [[UInt8]] = [
            [0x01, 0xEF, 0x5B, 0x5B],
            [0x5B, 0xEF, 0xEF, 0x01],
            [0xEF, 0x5B, 0x01, 0xEF],
            [0xEF, 0x01, 0xEF, 0x5B]
        ]
        return (0..<4).map { col in
            (0..<256).map { byte in
                let x = UInt8(byte)
                let c0 = gfMul(matrix[0][col], x, poly: 0x169)
                let c1 = gfMul(matrix[1][col], x, poly: 0x169)
                let c2 = gfMul(matrix[2][col], x, poly: 0x169)
                let c3 = gfMul(matrix[3][col], x, poly: 0x169)
                return UInt32(c0) | (UInt32(c1) << 8) | (UInt32(c2) << 16) | (UInt32(c3) << 24)
            }
        }
    }

    private static func rsMultiply(_ bytes: [UInt8], offset: Int) -> UInt32 {
        var result: [UInt8] = [0, 0, 0, 0]
        for row in 0..<4 {
            var acc: UInt8 = 0
            for col in 0..<8 {
                acc ^= gfMul(rsMatrix[row][col], bytes[offset + col], poly: 0x14D)
            }
            result[row] = acc
        }
        return UInt32(result[0])
            | (UInt32(result[1]) << 8)
            | (UInt32(result[2]) << 16)
            | (UInt32(result[3]) << 24)
    }

    private static func gfMul(_ a: UInt8, _ b: UInt8, poly: UInt16) -> UInt8 {
        var x = UInt16(a)
        var y = b
        var res: UInt16 = 0
        for _ in 0..<8 {
            if (y & 1) != 0 { res ^= x }
            x <<= 1
            if (x & 0x100) != 0 { x ^= poly }
            y >>= 1
        }
        return UInt8(res & 0xFF)
    }

    @inline(__always)
    private static func rotl32(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x << n) | (x >> (32 - n))
    }

    @inline(__always)
    private static func rotr32(_ x: UInt32, _ n: UInt32) -> UInt32 {
        (x >> n) | (x << (32 - n))
    }

    private static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func bytesLE(_ word: UInt32) -> [UInt8] {
        [
            UInt8(truncatingIfNeeded: word),
            UInt8(truncatingIfNeeded: word >> 8),
            UInt8(truncatingIfNeeded: word >> 16),
            UInt8(truncatingIfNeeded: word >> 24)
        ]
    }
}
