import CryptoKit
import Foundation

/// Pure Swift Salsa20/20 inner stream cipher for KDBX 3.1 protected XML strings.
struct KdbxSalsa20: Sendable {
    private static let fixedIV: [UInt8] = [0xE8, 0x30, 0x09, 0x4B, 0x97, 0x20, 0x5D, 0x2A]
    private static let constants: (UInt32, UInt32, UInt32, UInt32) = (
        0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574
    )

    private var state: [UInt32]
    private var keystream = [UInt8](repeating: 0, count: 64)
    private var keystreamOffset = 64

    init(protectedKey: Data) {
        let k = [UInt8](SHA256.hash(data: protectedKey))
        let iv = Self.fixedIV
        state = [
            Self.constants.0,
            Self.loadLE32(k, 0), Self.loadLE32(k, 4), Self.loadLE32(k, 8), Self.loadLE32(k, 12),
            Self.constants.1,
            Self.loadLE32(iv, 0), Self.loadLE32(iv, 4),
            0, 0,
            Self.constants.2,
            Self.loadLE32(k, 16), Self.loadLE32(k, 20), Self.loadLE32(k, 24), Self.loadLE32(k, 28),
            Self.constants.3
        ]
    }

    mutating func process(_ data: Data) -> Data {
        var out = [UInt8](data)
        for i in 0..<out.count {
            if keystreamOffset >= 64 {
                generateBlock()
            }
            out[i] ^= keystream[keystreamOffset]
            keystreamOffset += 1
        }
        return Data(out)
    }

    private mutating func generateBlock() {
        var x = state
        for _ in 0..<10 {
            Self.quarterRound(&x, 0, 4, 8, 12)
            Self.quarterRound(&x, 5, 9, 13, 1)
            Self.quarterRound(&x, 10, 14, 2, 6)
            Self.quarterRound(&x, 15, 3, 7, 11)
            Self.quarterRound(&x, 0, 1, 2, 3)
            Self.quarterRound(&x, 5, 6, 7, 4)
            Self.quarterRound(&x, 10, 11, 8, 9)
            Self.quarterRound(&x, 15, 12, 13, 14)
        }
        for i in 0..<16 {
            let word = x[i] &+ state[i]
            let b = i * 4
            keystream[b] = UInt8(truncatingIfNeeded: word)
            keystream[b + 1] = UInt8(truncatingIfNeeded: word >> 8)
            keystream[b + 2] = UInt8(truncatingIfNeeded: word >> 16)
            keystream[b + 3] = UInt8(truncatingIfNeeded: word >> 24)
        }
        state[8] &+= 1
        if state[8] == 0 {
            state[9] &+= 1
        }
        keystreamOffset = 0
    }

    @inline(__always)
    private static func quarterRound(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        @inline(__always) func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 {
            (v << n) | (v >> (32 - n))
        }
        x[b] ^= rotl(x[a] &+ x[d], 7)
        x[c] ^= rotl(x[b] &+ x[a], 9)
        x[d] ^= rotl(x[c] &+ x[b], 13)
        x[a] ^= rotl(x[d] &+ x[c], 18)
    }

    private static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
