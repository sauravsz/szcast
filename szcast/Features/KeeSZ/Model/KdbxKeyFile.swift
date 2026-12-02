import CryptoKit
import Foundation

/// Parses and generates KeePass keyfiles (XML v2.0, XML v1.0, raw 32-byte, 64-char hex, binary hash).
enum KdbxKeyFile {
    enum KeyFileError: LocalizedError {
        case invalidXmlKeyFile
        case invalidHashCheck

        var errorDescription: String? {
            switch self {
            case .invalidXmlKeyFile:
                return String(localized: "The selected keyfile is invalid or unreadable.")
            case .invalidHashCheck:
                return String(localized: "Keyfile integrity check failed (Hash mismatch).")
            }
        }
    }

    private static let streamThreshold = 16 * 1024

    static func digest(fromFileAt url: URL, checkForXml: Bool = true) throws -> Data {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
        if size > streamThreshold {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                let chunk = try handle.read(upToCount: 4096) ?? Data()
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return Data(hasher.finalize())
        }
        let data = try Data(contentsOf: url)
        return try digest(from: data, checkForXml: checkForXml)
    }

    static func digest(from data: Data, checkForXml: Bool = true) throws -> Data {
        if checkForXml, data.count <= streamThreshold, let xmlKey = try parseXmlKey(data) {
            return xmlKey
        }
        if data.count == 32 {
            return data
        }
        if let hexKey = parseHex64Key(data) {
            return hexKey
        }
        return Data(SHA256.hash(data: data))
    }

    /// Generates a random 32-byte KeePass v2.0 XML keyfile with an 8-hex-char SHA-256 verification hash.
    static func generateV2Xml() -> (keyData: Data, xmlData: Data) {
        var rng = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: 32)
        for i in 0..<32 {
            bytes[i] = UInt8.random(in: 0...255, using: &rng)
        }
        let keyData = Data(bytes)
        let hashHex = SHA256.hash(data: keyData).prefix(4)
            .map { String(format: "%02X", $0) }.joined()
        let formattedHex = formatV2Hex(bytes)
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <KeyFile>
        \t<Meta>
        \t\t<Version>2.0</Version>
        \t</Meta>
        \t<Key>
        \t\t<Data Hash="\(hashHex)">
        \(formattedHex)
        \t\t</Data>
        \t</Key>
        </KeyFile>
        """
        return (keyData, Data(xml.utf8))
    }

    static func compositeKey(
        password: String?, keyFileDigest: Data?, isKdb1: Bool = false
    ) -> Data {
        if isKdb1 {
            if let password, !password.isEmpty, keyFileDigest == nil {
                return Data(SHA256.hash(data: Data(password.utf8)))
            }
            if let keyFileDigest, password?.isEmpty != false {
                return keyFileDigest
            }
            var hasher = SHA256()
            if let password {
                let pwHash = Data(SHA256.hash(data: Data(password.utf8)))
                hasher.update(data: pwHash)
            }
            if let keyFileDigest {
                hasher.update(data: keyFileDigest)
            }
            return Data(hasher.finalize())
        }

        var hasher = SHA256()
        if let password {
            let pwHash = Data(SHA256.hash(data: Data(password.utf8)))
            hasher.update(data: pwHash)
        }
        if let keyFileDigest {
            hasher.update(data: keyFileDigest)
        }
        return Data(hasher.finalize())
    }

    private static func formatV2Hex(_ bytes: [UInt8]) -> String {
        let hex = bytes.map { String(format: "%02X", $0) }.joined()
        var out = ""
        for (idx, ch) in hex.enumerated() {
            if idx & 0x1F == 0 {
                if idx > 0 { out.append("\n") }
                out.append("\t\t\t")
            } else if idx & 0x07 == 0 {
                out.append(" ")
            }
            out.append(ch)
        }
        return out
    }

    private static func parseHex64Key(_ data: Data) -> Data? {
        guard data.count == 64, let text = String(data: data, encoding: .utf8) else { return nil }
        return decodeHex(text)
    }

    static func decodeHex(_ hexString: String) -> Data? {
        let stripped = hexString.unicodeScalars.filter {
            !CharacterSet.whitespacesAndNewlines.contains($0)
        }
        let clean = String(String.UnicodeScalarView(stripped))
        guard !clean.isEmpty, clean.count.isMultiple(of: 2) else { return nil }
        var out = Data()
        out.reserveCapacity(clean.count / 2)
        var idx = clean.startIndex
        while idx < clean.endIndex {
            let next = clean.index(idx, offsetBy: 2)
            guard let byte = UInt8(clean[idx..<next], radix: 16) else { return nil }
            out.append(byte)
            idx = next
        }
        return out
    }

    private static func parseXmlKey(_ data: Data) throws -> Data? {
        let delegate = KeyFileXmlDelegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse(), delegate.foundKeyFileRoot, let rawText = delegate.dataText else {
            return nil
        }
        if delegate.version?.hasPrefix("2") == true {
            guard let key = decodeHex(rawText) else {
                throw KeyFileError.invalidXmlKeyFile
            }
            if let expectedHash = delegate.hashAttribute?.uppercased() {
                let actualPrefix = SHA256.hash(data: key).prefix(4)
                    .map { String(format: "%02X", $0) }.joined()
                guard actualPrefix == expectedHash else {
                    throw KeyFileError.invalidHashCheck
                }
            }
            return key
        }
        return Data(base64Encoded: rawText, options: .ignoreUnknownCharacters)
    }

    private final class KeyFileXmlDelegate: NSObject, XMLParserDelegate {
        var foundKeyFileRoot = false
        var version: String?
        var dataText: String?
        var hashAttribute: String?
        private var path: [String] = []
        private var textBuffer = ""

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String]
        ) {
            path.append(elementName)
            textBuffer = ""
            if path == ["KeyFile"] {
                foundKeyFileRoot = true
            } else if path == ["KeyFile", "Key", "Data"] {
                hashAttribute = attributeDict["Hash"]
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            textBuffer += string
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            if path == ["KeyFile", "Meta", "Version"] {
                version = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if path == ["KeyFile", "Key", "Data"] {
                dataText = textBuffer
            }
            textBuffer = ""
            if !path.isEmpty { path.removeLast() }
        }
    }
}
