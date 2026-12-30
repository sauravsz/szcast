import AppKit
import Foundation
import Synchronization
import Vision

@MainActor
final class ScreenCaptureService {
    static let shared = ScreenCaptureService()

    enum Mode: Sendable {
        case textOCR
        case qrCode
        case any
    }

    private var isCapturing = false

    /// Interactive crosshair screen capture to clipboard without temporary files on disk
    func capture(
        mode: Mode = .any,
        showMessage: (@MainActor (String) -> Void)? = nil,
        completion: (@MainActor (ScreenCaptureResult?) -> Void)? = nil
    ) {
        guard !isCapturing else { return }
        isCapturing = true
        let initialChangeCount = NSPasteboard.general.changeCount

        let process = Process()
        let state = Mutex<(launched: Bool, exited: Bool)>((false, false))
        let queue = DispatchQueue(label: "com.sauravsz.szcast.screen-capture", qos: .userInitiated)
        queue.async { [weak self] in
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = ["-i", "-c"] // interactive selection straight to clipboard

            let timeoutWork = DispatchWorkItem {
                let shouldTerminate = state.withLock { $0.launched && !$0.exited && process.isRunning }
                guard shouldTerminate else { return }
                process.terminate()
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                    let needsKill = state.withLock { !$0.exited && process.isRunning }
                    guard needsKill else { return }
                    Darwin.kill(process.processIdentifier, SIGKILL)
                }
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 120, execute: timeoutWork)

            do {
                let exit = try process.runObservingExit()
                state.withLock { $0.launched = true }
                exit.wait()
                state.withLock { $0.exited = true }
                timeoutWork.cancel()

                guard process.terminationStatus == 0 else {
                    Task { @MainActor in
                        self?.isCapturing = false
                        completion?(nil)
                    }
                    return
                }

                // Require an actual clipboard write from screencapture; cancel keeps the old board.
                Task { @MainActor [weak self] in
                    guard NSPasteboard.general.changeCount != initialChangeCount,
                          let image = NSImage(pasteboard: .general),
                          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    else {
                        self?.isCapturing = false
                        completion?(nil)
                        return
                    }
                    do {
                        let result = try await Self.processImage(cgImage, mode: mode)
                        self?.isCapturing = false
                        if let result {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(result.rawText, forType: .string)
                            let charCount = result.rawText.count
                            let message = result.isURL
                                ? String(localized: "Scanned URL (\(result.rawText))")
                                : String(localized: "Copied \(charCount) character\(charCount == 1 ? "" : "s") to clipboard")
                            showMessage?(message)
                            completion?(result)
                        } else {
                            showMessage?(String(localized: "No text or QR code detected"))
                            completion?(nil)
                        }
                    } catch {
                        self?.isCapturing = false
                        completion?(nil)
                    }
                }
            } catch {
                state.withLock { $0.exited = true }
                timeoutWork.cancel()
                Task { @MainActor in
                    self?.isCapturing = false
                    completion?(nil)
                }
            }
        }
    }

    nonisolated static func processImage(_ image: CGImage, mode: Mode) async throws -> ScreenCaptureResult? {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        // 1. If QR code or any mode, check barcodes first
        if mode == .qrCode || mode == .any {
            let barcodeRequest = VNDetectBarcodesRequest()
            barcodeRequest.symbologies = [.qr, .aztec, .dataMatrix, .code128, .ean13]
            try handler.perform([barcodeRequest])

            if let results = barcodeRequest.results, let first = results.first, let payload = first.payloadStringValue,
                !payload.isEmpty
            {
                return ScreenCaptureResult(kind: .qrCode(payload: payload), rawText: payload)
            }
        }

        // 2. OCR text detection
        if mode == .textOCR || mode == .any {
            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = true
            try handler.perform([textRequest])

            if let observations = textRequest.results, !observations.isEmpty {
                // Sort vertically top to bottom (VN coordinates: origin is bottom-left)
                let sorted = observations.sorted { obs1, obs2 in
                    obs1.boundingBox.origin.y > obs2.boundingBox.origin.y
                }
                let recognizedLines = sorted.compactMap { $0.topCandidates(1).first?.string }
                let text = recognizedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    return ScreenCaptureResult(kind: .text(text), rawText: text)
                }
            }
        }

        return nil
    }
}
