import AppKit
import Foundation
import Vision

/// Decodes 2FA QR codes from image files, clipboard images, or private screen capture without touching clipboard history.
enum TOTPQRScanner {
    static func isSupportedImageExtension(_ ext: String) -> Bool {
        ["png", "jpg", "jpeg", "heic", "webp", "tiff", "tif", "gif", "bmp"].contains(ext.lowercased())
    }

    static func decodeQRCodes(in imageData: Data) -> [String] {
        guard let image = NSImage(data: imageData),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return [] }
        return decodeQRCodes(in: cgImage)
    }

    static func decodeQRCodesFromPasteboard() -> [String] {
        guard let image = NSImage(pasteboard: .general),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return [] }
        return decodeQRCodes(in: cgImage)
    }

    nonisolated static func decodeQRCodes(in cgImage: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let results = request.results
        else { return [] }
        return results.compactMap { $0.payloadStringValue }.filter { !$0.isEmpty }
    }

    /// Captures a screen region to an isolated temporary PNG (no clipboard write) and extracts all QR payloads.
    static func captureScreenQRCodes() async -> [String]? {
        let captureDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("szcast-qr-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: captureDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return nil
        }

        let fileURL = captureDir.appendingPathComponent("capture.png")
        let capturedData: Data? = await Task.detached {
            defer {
                try? FileManager.default.removeItem(at: captureDir)
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-x", "-t", "png", fileURL.path]
            do {
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0,
                      FileManager.default.fileExists(atPath: fileURL.path)
                else { return nil }
                return try Data(contentsOf: fileURL)
            } catch {
                return nil
            }
        }.value

        guard let data = capturedData else { return nil }
        return decodeQRCodes(in: data)
    }
}
