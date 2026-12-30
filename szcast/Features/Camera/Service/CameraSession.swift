import AVFoundation
import AppKit
import Synchronization

/// `AVCaptureSession` is not `Sendable`, so the blocking calls go off main behind a box.
@MainActor
final class CameraSession {
    /// What the session is built for; taking a photo costs a larger preset and an extra output.
    enum Purpose {
        case preview
        case capture
    }

    /// Settled before the panel opens, so it never swaps a stage out from under the user.
    enum Feed {
        case live(AVCaptureSession)
        case denied
        case noCamera
    }

    /// Every camera the Mac offers right now, in the order `switchToNextDevice` cycles them.
    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video, position: .unspecified
        ).devices
    }

    private static let sessionQueue = DispatchQueue(
        label: "com.sauravsz.szcast.camera.session",
        qos: .userInitiated
    )
    private static let encodeQueue = DispatchQueue(
        label: "com.sauravsz.szcast.camera.encode",
        qos: .utility,
        attributes: .concurrent
    )

    private let purpose: Purpose
    private var capture: AVCaptureSession?
    private var photoOutput: AVCapturePhotoOutput?
    private var device: AVCaptureDevice?
    private var pendingPhoto: PhotoCapture?
    private var isSwitching = false

    init(_ purpose: Purpose = .preview) {
        self.purpose = purpose
    }

    /// Blocking on `startRunning` is the point: the first frame is video, not black.
    func start() async -> Feed {
        var access = Permissions.cameraAccess()
        if access == .notDetermined {
            _ = await Permissions.requestCameraAccess()
            access = Permissions.cameraAccess()
        }
        guard access == .granted else { return .denied }
        guard let capture = capture ?? configure() else { return .noCamera }
        self.capture = capture
        let box = CaptureBox(session: capture)
        await withCheckedContinuation { continuation in
            // Serial queue guarantees every queued stop finishes before this start runs.
            Self.sessionQueue.async {
                if !box.session.isRunning { box.session.startRunning() }
                continuation.resume()
            }
        }
        guard self.capture === capture else {
            await withCheckedContinuation { continuation in
                Self.sessionQueue.async {
                    if box.session.isRunning { box.session.stopRunning() }
                    continuation.resume()
                }
            }
            return .noCamera
        }
        return .live(capture)
    }

    func stop() {
        pendingPhoto?.cancel()
        pendingPhoto = nil
        guard let capture else { return }
        // A reused session without an output of its own feeds a new preview layer no frames.
        self.capture = nil
        photoOutput = nil
        let box = CaptureBox(session: capture)
        // The camera light must go out with the panel, so this is never left to deallocation.
        Self.sessionQueue.async {
            if box.session.isRunning { box.session.stopRunning() }
        }
    }

    var hasMultipleDevices: Bool { Self.devices.count > 1 }

    /// Only the input swaps: the session keeps running, so the stage never blanks to black.
    func switchToNextDevice() async {
        let devices = Self.devices
        guard !isSwitching, pendingPhoto == nil, devices.count > 1, let capture, let device else {
            return
        }
        // A device the discovery session does not list wraps to the first one rather than sticking.
        let index = devices.firstIndex(of: device) ?? devices.count - 1
        let next = devices[(index + 1) % devices.count]
        guard let input = try? AVCaptureDeviceInput(device: next) else { return }
        isSwitching = true
        defer { isSwitching = false }
        let box = CaptureBox(session: capture, input: input)
        let switched = await withCheckedContinuation { continuation in
            Self.sessionQueue.async {
                guard let input = box.input else {
                    continuation.resume(returning: false)
                    return
                }
                box.session.beginConfiguration()
                let previous = box.session.inputs
                for existing in previous { box.session.removeInput(existing) }
                let added: Bool
                if box.session.canAddInput(input) {
                    box.session.addInput(input)
                    added = true
                } else {
                    for existing in previous where box.session.canAddInput(existing) {
                        box.session.addInput(existing)
                    }
                    added = false
                }
                box.session.commitConfiguration()
                continuation.resume(returning: added)
            }
        }
        if self.capture === capture, switched {
            self.device = next
        }
    }

    /// PNG rather than the camera's own encoding, so the clipboard history records it as an image.
    func capturePhoto(mirrored: Bool) async -> Data? {
        guard !isSwitching, pendingPhoto == nil, let capture, let photoOutput, capture.isRunning
        else { return nil }
        if let connection = photoOutput.connection(with: .video),
            connection.isVideoMirroringSupported
        {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        let photo = PhotoCapture()
        pendingPhoto = photo
        defer {
            if pendingPhoto === photo { pendingPhoto = nil }
        }
        guard let encoded = await photo.take(from: photoOutput), self.capture === capture else {
            return nil
        }
        let png = await withCheckedContinuation { continuation in
            Self.encodeQueue.async {
                let png = NSBitmapImageRep(data: encoded)?.representation(using: .png, properties: [:])
                continuation.resume(returning: png)
            }
        }
        guard self.capture === capture else { return nil }
        return png
    }

    /// Reopens on the camera last switched to, unless it has been unplugged since.
    private func configure() -> AVCaptureSession? {
        let preferred = device?.isConnected == true ? device : AVCaptureDevice.default(for: .video)
        guard let device = preferred, let input = try? AVCaptureDeviceInput(device: device)
        else { return nil }
        let capture = AVCaptureSession()
        capture.sessionPreset = purpose == .capture ? .photo : .medium
        guard capture.canAddInput(input) else { return nil }
        capture.addInput(input)
        self.device = device
        guard purpose == .capture else { return capture }
        let output = AVCapturePhotoOutput()
        guard capture.canAddOutput(output) else { return capture }
        capture.addOutput(output)
        photoOutput = output
        return capture
    }
}

/// Confined to this file: those calls are all that touch capture objects off main.
private struct CaptureBox: @unchecked Sendable {
    let session: AVCaptureSession
    var input: AVCaptureDeviceInput?
}

/// Synchronized via `Mutex` because `NSObject` lacks `Sendable` conformance.
private final class PhotoCapture: NSObject, AVCapturePhotoCaptureDelegate, @unchecked Sendable {
    private let continuation = Mutex<CheckedContinuation<Data?, Never>?>(nil)

    @MainActor
    func take(from output: AVCapturePhotoOutput) async -> Data? {
        await withCheckedContinuation { continuation in
            self.continuation.withLock { $0 = continuation }
            output.capturePhoto(with: AVCapturePhotoSettings(), delegate: self)
        }
    }

    func cancel() {
        finish(with: nil)
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        finish(with: error == nil ? photo.fileDataRepresentation() : nil)
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        finish(with: nil)
    }

    private func finish(with data: Data?) {
        let pending = continuation.withLock { storage -> CheckedContinuation<Data?, Never>? in
            let current = storage
            storage = nil
            return current
        }
        pending?.resume(returning: data)
    }
}
