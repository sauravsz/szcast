import CryptoKit
import Foundation

/// Pure Swift RFC 8439 ChaCha20 cipher for KDBX outer payload and inner protected stream.
struct KdbxChaCha20: Sendable {
    private static let constants: (UInt32, UInt32, UInt32, UInt32) = (
        0x6170_7865, 0x3320_646e, 0x7962_2d32, 0x6b20_6574
    )

    private var state: [UInt32]
    private var keystream = [UInt8](repeating: 0, count: 64)
    private var keystreamOffset = 64

    /// Builds a cipher from a 32-byte key and 12-byte IETF nonce.
    init?(key: Data, nonce: Data, initialCounter: UInt32 = 0) {
        guard key.count == 32, nonce.count == 12 else { return nil }
        let k = [UInt8](key)
        let n = [UInt8](nonce)
        state = [
            Self.constants.0, Self.constants.1, Self.constants.2, Self.constants.3,
            Self.loadLE32(k, 0), Self.loadLE32(k, 4), Self.loadLE32(k, 8), Self.loadLE32(k, 12),
            Self.loadLE32(k, 16), Self.loadLE32(k, 20), Self.loadLE32(k, 24), Self.loadLE32(k, 28),
            initialCounter,
            Self.loadLE32(n, 0), Self.loadLE32(n, 4), Self.loadLE32(n, 8)
        ]
    }

    /// KDBX 4 inner stream expands the raw key with SHA-512 into a 32-byte key + 12-byte IV.
    static func innerStream(fromProtectedKey key: Data) -> KdbxChaCha20? {
        let digest = Data(SHA512.hash(data: key))
        let streamKey = digest.subdata(in: 0..<32)
        let streamNonce = digest.subdata(in: 32..<44)
        return KdbxChaCha20(key: streamKey, nonce: streamNonce)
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
            Self.quarterRound(&x, 1, 5, 9, 13)
            Self.quarterRound(&x, 2, 6, 10, 14)
            Self.quarterRound(&x, 3, 7, 11, 15)
            Self.quarterRound(&x, 0, 5, 10, 15)
            Self.quarterRound(&x, 1, 6, 11, 12)
            Self.quarterRound(&x, 2, 7, 8, 13)
            Self.quarterRound(&x, 3, 4, 9, 14)
        }
        for i in 0..<16 {
            let word = x[i] &+ state[i]
            let b = i * 4
            keystream[b] = UInt8(truncatingIfNeeded: word)
            keystream[b + 1] = UInt8(truncatingIfNeeded: word >> 8)
            keystream[b + 2] = UInt8(truncatingIfNeeded: word >> 16)
            keystream[b + 3] = UInt8(truncatingIfNeeded: word >> 24)
        }
        state[12] &+= 1
        keystreamOffset = 0
    }

    @inline(__always)
    private static func quarterRound(_ x: inout [UInt32], _ a: Int, _ b: Int, _ c: Int, _ d: Int) {
        @inline(__always) func rotl(_ v: UInt32, _ n: UInt32) -> UInt32 {
            (v << n) | (v >> (32 - n))
        }
        x[a] &+= x[b]; x[d] = rotl(x[d] ^ x[a], 16)
        x[c] &+= x[d]; x[b] = rotl(x[b] ^ x[c], 12)
        x[a] &+= x[b]; x[d] = rotl(x[d] ^ x[a], 8)
        x[c] &+= x[d]; x[b] = rotl(x[b] ^ x[c], 7)
    }

    private static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
}
