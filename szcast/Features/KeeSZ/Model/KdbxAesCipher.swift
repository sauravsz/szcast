import CommonCrypto
import CryptoKit
import Foundation

/// CommonCrypto AES-256-CBC cipher and AES-ECB KDF transform for KDB/KDBX.
enum KdbxAesCipher {
    enum AesError: Error {
        case invalidKeyOrIV
        case cryptFailed(CCCryptorStatus)
    }

    static func encryptCBC(_ data: Data, key: Data, iv: Data) throws -> Data {
        try cryptCBC(operation: CCOperation(kCCEncrypt), data: data, key: key, iv: iv)
    }

    static func decryptCBC(_ data: Data, key: Data, iv: Data) throws -> Data {
        try cryptCBC(operation: CCOperation(kCCDecrypt), data: data, key: key, iv: iv)
    }

    /// Runs `rounds` iterations of AES-256-ECB over the 32-byte composite key, then hashes with SHA-256.
    static func deriveTransformKey(compositeKey: Data, seed: Data, rounds: UInt64) throws -> Data {
        guard compositeKey.count == kCCKeySizeAES256, seed.count == kCCKeySizeAES256 else {
            throw AesError.invalidKeyOrIV
        }
        var cryptor: CCCryptorRef?
        let createStatus = seed.withUnsafeBytes { seedRaw in
            CCCryptorCreate(
                CCOperation(kCCEncrypt),
                CCAlgorithm(kCCAlgorithmAES),
                CCOptions(kCCOptionECBMode),
                seedRaw.baseAddress,
                kCCKeySizeAES256,
                nil,
                &cryptor)
        }
        guard createStatus == kCCSuccess, let cryptor else {
            throw AesError.cryptFailed(createStatus)
        }
        defer { CCCryptorRelease(cryptor) }

        var derived = [UInt8](compositeKey)
        var moved = 0
        for _ in 0..<rounds {
            let status = derived.withUnsafeMutableBytes { buf in
                CCCryptorUpdate(cryptor, buf.baseAddress, 32, buf.baseAddress, 32, &moved)
            }
            guard status == kCCSuccess else {
                throw AesError.cryptFailed(status)
            }
        }
        let finalStatus = derived.withUnsafeMutableBytes { buf in
            CCCryptorFinal(cryptor, buf.baseAddress, 32, &moved)
        }
        guard finalStatus == kCCSuccess else {
            throw AesError.cryptFailed(finalStatus)
        }
        return Data(SHA256.hash(data: derived))
    }

    private static func cryptCBC(
        operation: CCOperation, data: Data, key: Data, iv: Data
    ) throws -> Data {
        guard key.count == kCCKeySizeAES256, iv.count == kCCBlockSizeAES128 else {
            throw AesError.invalidKeyOrIV
        }
        let capacity = data.count + kCCBlockSizeAES128
        var output = Data(count: capacity)
        var outLength = 0
        let status = data.withUnsafeBytes { dataRaw in
            key.withUnsafeBytes { keyRaw in
                iv.withUnsafeBytes { ivRaw in
                    output.withUnsafeMutableBytes { outRaw in
                        CCCrypt(
                            operation,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(kCCOptionPKCS7Padding),
                            keyRaw.baseAddress, key.count,
                            ivRaw.baseAddress,
                            dataRaw.baseAddress, data.count,
                            outRaw.baseAddress, capacity,
                            &outLength)
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw AesError.cryptFailed(status)
        }
        output.count = outLength
        return output
    }
}
