import Foundation

/// Binary VariantDictionary codec used in KDBX 4 KDF parameters and public custom data.
enum KdbxVariantDictionary {
    enum Value: Sendable, Equatable {
        case uint32(UInt32)
        case uint64(UInt64)
        case bool(Bool)
        case int32(Int32)
        case int64(Int64)
        case string(String)
        case data(Data)
        case unknown(UInt8, Data)

        var typeByte: UInt8 {
            switch self {
            case .uint32: 0x04
            case .uint64: 0x05
            case .bool: 0x08
            case .int32: 0x0C
            case .int64: 0x0D
            case .string: 0x18
            case .data: 0x42
            case .unknown(let code, _): code
            }
        }

        var uint32Value: UInt32? {
            switch self {
            case .uint32(let v): v
            case .int32(let v): v >= 0 ? UInt32(v) : nil
            case .uint64(let v): UInt32(exactly: v)
            case .int64(let v): UInt32(exactly: v)
            default: nil
            }
        }

        var uint64Value: UInt64? {
            switch self {
            case .uint64(let v): v
            case .uint32(let v): UInt64(v)
            case .int64(let v): v >= 0 ? UInt64(v) : nil
            case .int32(let v): v >= 0 ? UInt64(v) : nil
            default: nil
            }
        }

        var dataValue: Data? {
            if case .data(let d) = self { return d }
            return nil
        }
    }

    enum DictionaryError: Error {
        case truncated
        case unsupportedVersion
        case invalidEncoding
    }

    static func decode(_ data: Data) throws -> [String: Value] {
        let bytes = [UInt8](data)
        guard bytes.count >= 3 else { throw DictionaryError.truncated }
        let versionMajor = bytes[1]
        guard versionMajor == 1 else { throw DictionaryError.unsupportedVersion }

        var offset = 2
        var result: [String: Value] = [:]

        while offset < bytes.count {
            let typeByte = bytes[offset]
            offset += 1
            if typeByte == 0x00 { break }

            guard offset + 4 <= bytes.count else { throw DictionaryError.truncated }
            let keyLen = Int(loadLE32(bytes, offset))
            offset += 4
            guard keyLen >= 0, offset + keyLen <= bytes.count else {
                throw DictionaryError.truncated
            }
            guard let key = String(bytes: bytes[offset..<(offset + keyLen)], encoding: .utf8) else {
                throw DictionaryError.invalidEncoding
            }
            offset += keyLen

            guard offset + 4 <= bytes.count else { throw DictionaryError.truncated }
            let valLen = Int(loadLE32(bytes, offset))
            offset += 4
            guard valLen >= 0, offset + valLen <= bytes.count else {
                throw DictionaryError.truncated
            }
            let valSlice = Array(bytes[offset..<(offset + valLen)])
            offset += valLen

            result[key] = try parseValue(typeByte: typeByte, bytes: valSlice)
        }
        return result
    }

    static func encode(_ dictionary: [String: Value]) -> Data {
        var out = Data([0x00, 0x01])
        for key in dictionary.keys.sorted() {
            guard let value = dictionary[key] else { continue }
            out.append(value.typeByte)
            let keyBytes = [UInt8](key.utf8)
            appendLE32(UInt32(keyBytes.count), to: &out)
            out.append(contentsOf: keyBytes)
            let payload = serializeValue(value)
            appendLE32(UInt32(payload.count), to: &out)
            out.append(payload)
        }
        out.append(0x00)
        return out
    }

    private static func parseValue(typeByte: UInt8, bytes: [UInt8]) throws -> Value {
        switch typeByte {
        case 0x04:
            guard bytes.count == 4 else { throw DictionaryError.truncated }
            return .uint32(loadLE32(bytes, 0))
        case 0x05:
            guard bytes.count == 8 else { throw DictionaryError.truncated }
            return .uint64(loadLE64(bytes, 0))
        case 0x08:
            guard bytes.count == 1 else { throw DictionaryError.truncated }
            return .bool(bytes[0] != 0)
        case 0x0C:
            guard bytes.count == 4 else { throw DictionaryError.truncated }
            return .int32(Int32(bitPattern: loadLE32(bytes, 0)))
        case 0x0D:
            guard bytes.count == 8 else { throw DictionaryError.truncated }
            return .int64(Int64(bitPattern: loadLE64(bytes, 0)))
        case 0x18:
            guard let str = String(bytes: bytes, encoding: .utf8) else {
                throw DictionaryError.invalidEncoding
            }
            return .string(str)
        case 0x42:
            return .data(Data(bytes))
        default:
            return .unknown(typeByte, Data(bytes))
        }
    }

    private static func serializeValue(_ value: Value) -> Data {
        var data = Data()
        switch value {
        case .uint32(let v): appendLE32(v, to: &data)
        case .uint64(let v): appendLE64(v, to: &data)
        case .bool(let v): data.append(v ? 1 : 0)
        case .int32(let v): appendLE32(UInt32(bitPattern: v), to: &data)
        case .int64(let v): appendLE64(UInt64(bitPattern: v), to: &data)
        case .string(let v): data.append(Data(v.utf8))
        case .data(let v): data.append(v)
        case .unknown(_, let v): data.append(v)
        }
        return data
    }

    private static func loadLE32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }

    private static func loadLE64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(loadLE32(bytes, offset)) | (UInt64(loadLE32(bytes, offset + 4)) << 32)
    }

    private static func appendLE32(_ value: UInt32, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    private static func appendLE64(_ value: UInt64, to data: inout Data) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
