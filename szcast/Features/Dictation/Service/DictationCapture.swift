import Accelerate
@preconcurrency import AVFoundation
import AudioToolbox
import CoreAudio
import CoreMedia
import os

/// Thread-safe reusable 16 kHz mono resampler box isolated behind an unfair lock.
private final class AudioTapResampler: @unchecked Sendable {
    private let targetFormat: AVAudioFormat
    private let lock = NSLock()
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private var scratch: AVAudioPCMBuffer?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    func convertTo16kHzMono(_ buffer: AVAudioPCMBuffer) -> [Float]? {
        guard buffer.frameLength > 0 else { return nil }
        let bufFormat = buffer.format
        if bufFormat.sampleRate == targetFormat.sampleRate,
           bufFormat.channelCount == 1,
           bufFormat.commonFormat == .pcmFormatFloat32,
           let src = buffer.floatChannelData?[0]
        {
            return Array(UnsafeBufferPointer(start: src, count: Int(buffer.frameLength)))
        }

        lock.lock()
        defer { lock.unlock() }
        if converter == nil || sourceFormat != bufFormat {
            converter = AVAudioConverter(from: bufFormat, to: targetFormat)
            sourceFormat = bufFormat
        }
        guard let converter else { return nil }
        let ratio = targetFormat.sampleRate / max(1, bufFormat.sampleRate)
        let neededCapacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
        if scratch == nil || (scratch?.frameCapacity ?? 0) < neededCapacity {
            scratch = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: max(2048, neededCapacity))
        }
        guard let outBuffer = scratch else { return nil }
        outBuffer.frameLength = 0
        var error: NSError?
        var provided = false
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, error == nil, outBuffer.frameLength > 0,
              let ch0 = outBuffer.floatChannelData?[0]
        else { return nil }
        return Array(UnsafeBufferPointer(start: ch0, count: Int(outBuffer.frameLength)))
    }
}

/// Fixed-capacity lock-free-friendly circular ring buffer for instant 350ms microphone pre-roll.
private final class PreRollRingBuffer: @unchecked Sendable {
    private let capacity: Int
    private let state: OSAllocatedUnfairLock<(storage: [Float], writeIndex: Int, filled: Int)>

    init(capacity: Int = 5_600) {
        self.capacity = max(1, capacity)
        self.state = OSAllocatedUnfairLock(
            initialState: (storage: [Float](repeating: 0, count: max(1, capacity)), writeIndex: 0, filled: 0))
    }

    func append(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        state.withLock { s in
            if samples.count >= capacity {
                let start = samples.count - capacity
                for i in 0..<capacity { s.storage[i] = samples[start + i] }
                s.writeIndex = 0
                s.filled = capacity
                return
            }
            let firstPart = min(samples.count, capacity - s.writeIndex)
            for i in 0..<firstPart { s.storage[s.writeIndex + i] = samples[i] }
            let remaining = samples.count - firstPart
            if remaining > 0 {
                for i in 0..<remaining { s.storage[i] = samples[firstPart + i] }
            }
            s.writeIndex = (s.writeIndex + samples.count) % capacity
            s.filled = min(capacity, s.filled + samples.count)
        }
    }

    func drain() -> [Float] {
        state.withLock { s in
            guard s.filled > 0 else { return [] }
            var out = [Float](repeating: 0, count: s.filled)
            if s.filled < capacity {
                out.replaceSubrange(0..<s.filled, with: s.storage[0..<s.filled])
            } else {
                let tailCount = capacity - s.writeIndex
                for i in 0..<tailCount { out[i] = s.storage[s.writeIndex + i] }
                for i in 0..<s.writeIndex { out[tailCount + i] = s.storage[i] }
            }
            s.writeIndex = 0
            s.filled = 0
            return out
        }
    }

    func clear() {
        state.withLock { s in
            s.writeIndex = 0
            s.filled = 0
        }
    }
}

@MainActor
final class DictationCapture {
    enum Failure: LocalizedError {
        case microphoneUnavailable
        case microphoneDenied
        case captureUnavailable

        var errorDescription: String? {
            switch self {
            case .microphoneUnavailable: String(localized: "No microphone is available.")
            case .microphoneDenied:
                String(localized: "Allow szcast to use the microphone in System Settings.")
            case .captureUnavailable: String(localized: "Couldn't start recording from this microphone.")
            }
        }
    }

    nonisolated private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "DictationCapture")

    private struct HardwareCacheState: Sendable {
        var clamshellValue: Bool?
        var clamshellUpdatedAt: CFAbsoluteTime = 0
        var deviceIDsByUID: [String: AudioDeviceID] = [:]
        var deviceIDsUpdatedAt: CFAbsoluteTime = 0
        var discoveryWarming = false
        var discoveryWarmed = false
    }

    nonisolated private static let hardwareCacheLock =
        OSAllocatedUnfairLock<HardwareCacheState>(initialState: HardwareCacheState())
    nonisolated private static let hardwareCacheTTL: CFAbsoluteTime = 15.0
    private static var cachedMicrophones: (devices: [AVCaptureDevice], updatedAt: CFAbsoluteTime)?
    private static var microphonesCacheDirty = false

    nonisolated private static let registerHardwareObservers: Void = {
        let nc = NotificationCenter.default
        _ = nc.addObserver(
            forName: NSNotification.Name("NSApplicationDidChangeScreenParametersNotification"),
            object: nil,
            queue: nil
        ) { _ in
            hardwareCacheLock.withLock {
                $0.clamshellValue = nil
                $0.clamshellUpdatedAt = 0
            }
        }
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            _ = nc.addObserver(forName: name, object: nil, queue: nil) { _ in
                hardwareCacheLock.withLock {
                    $0.deviceIDsByUID.removeAll()
                    $0.deviceIDsUpdatedAt = 0
                    $0.discoveryWarmed = false
                }
                Task { @MainActor in
                    microphonesCacheDirty = true
                    cachedMicrophones = nil
                }
            }
        }
    }()

    /// Warms CoreAudio, AVCaptureDevice discovery, and display clamshell state off `@MainActor`.
    nonisolated static func warmDeviceDiscovery() {
        _ = registerHardwareObservers
        let shouldLaunch = hardwareCacheLock.withLock { state -> Bool in
            if state.discoveryWarmed || state.discoveryWarming { return false }
            state.discoveryWarming = true
            return true
        }
        guard shouldLaunch else { return }
        discoveryQueue.async {
            _ = isClamshellModeActive()
            _ = readAudioDeviceMapOffMain()
            _ = AVCaptureDevice.DiscoverySession(
                deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
            ).devices
            hardwareCacheLock.withLock {
                $0.discoveryWarming = false
                $0.discoveryWarmed = true
            }
            Task { @MainActor in
                _ = microphones
            }
        }
    }

    static var microphones: [AVCaptureDevice] {
        _ = registerHardwareObservers
        let now = CFAbsoluteTimeGetCurrent()
        if !microphonesCacheDirty,
           let cached = cachedMicrophones,
           now - cached.updatedAt < hardwareCacheTTL
        {
            return cached.devices
        }
        let fresh = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices
        microphonesCacheDirty = false
        cachedMicrophones = (fresh, now)
        return fresh
    }

    nonisolated static func isClamshellModeActive() -> Bool {
        _ = registerHardwareObservers
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = hardwareCacheLock.withLock({ state -> Bool? in
            guard let val = state.clamshellValue,
                  now - state.clamshellUpdatedAt < hardwareCacheTTL
            else { return nil }
            return val
        }) {
            return cached
        }
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        let active: Bool
        if count == 0 {
            active = false
        } else {
            var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
            CGGetActiveDisplayList(count, &displays, &count)
            let hasBuiltin = displays.contains { CGDisplayIsBuiltin($0) != 0 }
            let hasExternal = displays.contains { CGDisplayIsBuiltin($0) == 0 }
            active = !hasBuiltin && hasExternal
        }
        hardwareCacheLock.withLock {
            $0.clamshellValue = active
            $0.clamshellUpdatedAt = now
        }
        return active
    }

    static func isBuiltInMicrophone(_ device: AVCaptureDevice) -> Bool {
        if UInt32(bitPattern: device.transportType) == UInt32(kAudioDeviceTransportTypeBuiltIn) { return true }
        let lower = device.localizedName.lowercased()
        return lower.contains("macbook") || lower.contains("built-in") || lower.contains("internal")
    }

    /// Resolves microphone priority: explicit device -> priority fallback list -> external mic in clamshell -> default.
    static func resolveDevice(
        microphoneID: String?,
        prioritizedIDs: [String] = [],
        isClamshell: Bool = isClamshellModeActive()
    ) -> AVCaptureDevice? {
        let available = microphones
        if let id = microphoneID, !id.isEmpty,
           let match = available.first(where: { $0.uniqueID == id }) {
            return match
        }
        for candidateID in prioritizedIDs where !candidateID.isEmpty {
            if let match = available.first(where: { $0.uniqueID == candidateID }) {
                return match
            }
        }
        if isClamshell, let externalMic = available.first(where: { !isBuiltInMicrophone($0) }) {
            return externalMic
        }
        return AVCaptureDevice.default(for: .audio) ?? available.first
    }

    nonisolated private static func readAudioDeviceMapOffMain() -> [String: AudioDeviceID] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
            size > 0
        else { return [:] }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var deviceIDs = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceIDs) == noErr
        else { return [:] }

        var map: [String: AudioDeviceID] = [:]
        map.reserveCapacity(deviceIDs.count)
        for id in deviceIDs {
            var uidAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyDeviceUID,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfUID: Unmanaged<CFString>?
            var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            if AudioObjectGetPropertyData(id, &uidAddress, 0, nil, &uidSize, &cfUID) == noErr,
               let resolvedUID = cfUID?.takeRetainedValue() as String? {
                map[resolvedUID] = id
            }
        }
        let frozenMap = map
        let now = CFAbsoluteTimeGetCurrent()
        hardwareCacheLock.withLock {
            $0.deviceIDsByUID = frozenMap
            $0.deviceIDsUpdatedAt = now
        }
        return frozenMap
    }

    nonisolated private static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        _ = registerHardwareObservers
        let now = CFAbsoluteTimeGetCurrent()
        if let cached = hardwareCacheLock.withLock({ state -> AudioDeviceID? in
            guard now - state.deviceIDsUpdatedAt < hardwareCacheTTL else { return nil }
            return state.deviceIDsByUID[uid]
        }) {
            return cached
        }
        return readAudioDeviceMapOffMain()[uid]
    }

    var onLevels: (([Float]) -> Void)?
    var onLimit: (() -> Void)?
    var onSamples: (@Sendable ([Float]) -> Void)?
    var onPauseBoundary: (@Sendable (_ candidateEndSample: Int) -> Void)?
    var onSilenceWarning: ((Bool) -> Void)?
    var onClippingWarning: ((Bool) -> Void)?
    var onClamshellWarning: ((Bool) -> Void)?
    var onAutoStopSilence: (() -> Void)?
    var isWhisperMode = false
    private(set) var isMuted = false

    private(set) var isBluetooth = false
    private(set) var isClamshellMuffled = false
    private var session: AVCaptureSession?
    private var output: AVCaptureAudioDataOutput?
    private var audioEngine: AVAudioEngine?
    private var collector: AudioCollector?
    private var sessionStartTask: Task<Void, Never>?
    private var sessionStopTask: Task<Void, Never>?
    nonisolated private static let lifecycleQueue = DispatchQueue(
        label: "com.sauravsz.szcast.dictation.lifecycle",
        qos: .userInitiated,
        attributes: .concurrent
    )
    nonisolated private static let discoveryQueue = DispatchQueue(
        label: "com.sauravsz.szcast.dictation.discovery",
        qos: .utility,
        attributes: .concurrent
    )
    private var isCaptureActive = false
    private var captureGeneration: UInt64 = 0
    private var activeDeviceUID: String?
    private var activeVoiceProcessing = false
    private var warmPreRollTask: Task<Void, Never>?
    private var warmPreRollGeneration: UInt64 = 0
    private var warmPreRollActive = false
    private var warmPreRollDeviceUID: String?
    private var warmPreRollVoiceProcessing = false
    private static let sessionStartTimeoutSeconds: Double = 4.0
    private static let staleEngineDrainBudgetSeconds: Double = 0.08

    /// Retires an `AVAudioEngine` (including tap removal & AUHAL stop) strictly off `@MainActor`
    /// so a wedged Bluetooth/CoreAudio driver never stalls UI events or subsequent starts.
    nonisolated private static func retireAudioEngineOffMain(
        _ engine: AVAudioEngine,
        priorStop: Task<Void, Never>?
    ) -> Task<Void, Never> {
        let box = AudioEngineBox(engine)
        return Task {
            _ = await priorStop?.value
            await withCheckedContinuation { continuation in
                lifecycleQueue.async {
                    box.engine.inputNode.removeTap(onBus: 0)
                    box.engine.stop()
                    continuation.resume()
                }
            }
        }
    }

    func setMuted(_ muted: Bool) {
        isMuted = muted
        collector?.setMuted(muted)
    }

    /// Arms or disarms an always-warm 350ms ring buffer using AVAudioEngine when opted in.
    func configureWarmPreRoll(enabled: Bool, microphoneID: String?, voiceProcessing: Bool = false) {
        guard enabled else {
            warmPreRollActive = false
            warmPreRollDeviceUID = nil
            warmPreRollVoiceProcessing = false
            warmPreRollGeneration &+= 1
            warmPreRollTask?.cancel()
            warmPreRollTask = nil
            if !isCaptureActive && session == nil { stopWarmEngineIfNeeded() }
            return
        }
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
        let device = Self.resolveDevice(microphoneID: microphoneID)
        let uid = device?.uniqueID
        if warmPreRollActive, audioEngine?.isRunning == true,
           warmPreRollDeviceUID == uid, warmPreRollVoiceProcessing == voiceProcessing {
            return
        }
        warmPreRollActive = true
        warmPreRollDeviceUID = uid
        warmPreRollVoiceProcessing = voiceProcessing
        guard !isCaptureActive, session == nil else { return }

        if audioEngine != nil {
            stopWarmEngineIfNeeded()
        }
        warmPreRollGeneration &+= 1
        let gen = warmPreRollGeneration
        warmPreRollTask?.cancel()
        warmPreRollTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.warmPreRollGeneration == gen {
                    self.warmPreRollTask = nil
                }
            }
            if let pendingStop = self.sessionStopTask {
                _ = await Self.awaitWithin(seconds: Self.staleEngineDrainBudgetSeconds) {
                    await pendingStop.value
                }
            }
            guard !Task.isCancelled,
                  self.warmPreRollActive,
                  self.warmPreRollGeneration == gen,
                  !self.isCaptureActive,
                  self.session == nil,
                  self.audioEngine == nil,
                  let device
            else { return }
            try? await self.startWarmPreRollEngine(
                device: device, voiceProcessing: voiceProcessing, generation: gen)
        }
    }

    private func startWarmPreRollEngine(
        device: AVCaptureDevice,
        voiceProcessing: Bool,
        generation: UInt64
    ) async throws {
        let isBT = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
            .contains(UInt32(bitPattern: device.transportType))
        let preCollector = try AudioCollector(
            preRollOnly: true,
            onLevels: { _ in },
            onLimit: {}
        )
        let deviceID = Self.audioDeviceID(forUID: device.uniqueID)
        let builtBox: AudioEngineBox = try await withCheckedThrowingContinuation { continuation in
            Self.lifecycleQueue.async {
                do {
                    let engine = try Self.buildAudioEngine(
                        deviceID: deviceID, isBluetooth: isBT, voiceProcessing: voiceProcessing,
                        collector: preCollector)
                    continuation.resume(returning: AudioEngineBox(engine))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        guard !Task.isCancelled,
              warmPreRollActive,
              warmPreRollGeneration == generation,
              !isCaptureActive,
              session == nil,
              audioEngine == nil
        else {
            sessionStopTask = Self.retireAudioEngineOffMain(builtBox.engine, priorStop: sessionStopTask)
            return
        }
        let warmStartLock = OSAllocatedUnfairLock<(started: Bool, finished: Bool, abandoned: Bool)>(
            initialState: (started: false, finished: false, abandoned: false)
        )
        let started = await Self.awaitOnLifecycleQueue(seconds: Self.sessionStartTimeoutSeconds) {
            let shouldSkip = warmStartLock.withLock { state -> Bool in
                if state.abandoned {
                    state.finished = true
                    return true
                }
                return false
            }
            guard !shouldSkip else {
                builtBox.engine.inputNode.removeTap(onBus: 0)
                return
            }
            let didStart = (try? builtBox.engine.start()) != nil
            let stopLate = warmStartLock.withLock { state -> Bool in
                state.finished = true
                if state.abandoned { return true }
                state.started = didStart
                return false
            }
            if stopLate {
                builtBox.engine.inputNode.removeTap(onBus: 0)
                builtBox.engine.stop()
            }
        }
        let warmStillValid = started
            && !Task.isCancelled
            && warmPreRollActive
            && warmPreRollGeneration == generation
            && !isCaptureActive
            && session == nil
            && audioEngine == nil
            && builtBox.engine.isRunning
        let outcome = warmStartLock.withLock { state -> (started: Bool, finished: Bool) in
            if !warmStillValid { state.abandoned = true }
            return (state.started, state.finished)
        }
        guard warmStillValid, outcome.started else {
            if outcome.finished {
                sessionStopTask = Self.retireAudioEngineOffMain(builtBox.engine, priorStop: sessionStopTask)
            }
            return
        }
        self.audioEngine = builtBox.engine
        self.collector = preCollector
        self.activeDeviceUID = device.uniqueID
        self.activeVoiceProcessing = voiceProcessing
    }

    private func stopWarmEngineIfNeeded() {
        guard let engine = audioEngine, !isCaptureActive, session == nil else { return }
        retireEngineSynchronously(engine)
    }

    private func retireEngineSynchronously(_ engine: AVAudioEngine) {
        self.audioEngine = nil
        self.collector = nil
        self.activeDeviceUID = nil
        self.activeVoiceProcessing = false
        sessionStopTask = Self.retireAudioEngineOffMain(engine, priorStop: sessionStopTask)
    }

    func start(
        microphoneID: String?,
        prioritizedMicrophoneIDs: [String] = [],
        whisperMode: Bool = false,
        allowLongCapture: Bool = false,
        startMuted: Bool = false,
        autoStopSilenceSeconds: TimeInterval = 0,
        voiceProcessing: Bool = false
    ) async throws {
        isCaptureActive = true
        captureGeneration &+= 1
        let capGen = captureGeneration
        var startedSuccessfully = false
        defer {
            if !startedSuccessfully && captureGeneration == capGen {
                isCaptureActive = false
            }
        }

        isMuted = startMuted
        let permission = AVCaptureDevice.authorizationStatus(for: .audio)
        let granted: Bool
        if permission == .notDetermined {
            granted = await AVCaptureDevice.requestAccess(for: .audio)
        } else {
            granted = permission == .authorized
        }
        guard isCaptureActive, captureGeneration == capGen else { throw CancellationError() }
        guard granted else { throw Failure.microphoneDenied }

        let isClamshell = Self.isClamshellModeActive()
        guard let device = Self.resolveDevice(
            microphoneID: microphoneID,
            prioritizedIDs: prioritizedMicrophoneIDs,
            isClamshell: isClamshell
        ) else {
            throw Failure.microphoneUnavailable
        }

        if isClamshell && Self.isBuiltInMicrophone(device) {
            isClamshellMuffled = true
            onClamshellWarning?(true)
        } else {
            isClamshellMuffled = false
            onClamshellWarning?(false)
        }

        isBluetooth = [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE]
            .contains(UInt32(bitPattern: device.transportType))

        let samplesHandler = self.onSamples
        let pauseHandler = self.onPauseBoundary
        let maxSamples = allowLongCapture
            ? DictationWire.sampleRate * 3_600 * 6
            : DictationWire.maximumSamples
        let autoStopSamples = autoStopSilenceSeconds > 0
            ? Int(autoStopSilenceSeconds * Double(DictationWire.sampleRate)) : 0

        let callbacks = Self.makeCollectorCallbacks(
            capture: self,
            samplesHandler: samplesHandler,
            pauseHandler: pauseHandler
        )

        // Fast path 1: Warm Pre-Roll promotion (<2ms, includes trailing 350ms spoken before trigger!).
        if warmPreRollActive,
           let engine = audioEngine, engine.isRunning,
           let existingCollector = collector,
           warmPreRollDeviceUID == device.uniqueID,
           warmPreRollVoiceProcessing == voiceProcessing
        {
            existingCollector.promoteFromPreRoll(
                whisperMode: whisperMode,
                maximumSamples: maxSamples,
                startMuted: startMuted,
                autoStopSilenceSamples: autoStopSamples,
                onLevels: callbacks.onLevels,
                onLimit: callbacks.onLimit,
                onSamples: callbacks.onSamples,
                onPauseBoundary: callbacks.onPauseBoundary,
                onSilenceWarning: callbacks.onSilenceWarning,
                onClippingWarning: callbacks.onClippingWarning,
                onAutoStopSilence: callbacks.onAutoStopSilence
            )
            activeDeviceUID = device.uniqueID
            activeVoiceProcessing = voiceProcessing
            startedSuccessfully = true
            Self.logger.debug("DictationCapture promoted warm pre-roll engine in <2ms")
            return
        }

        // Prevent in-flight warm pre-roll engine from installing over capture and retire any mismatched warm engine.
        warmPreRollGeneration &+= 1
        warmPreRollTask?.cancel()
        warmPreRollTask = nil
        if let staleWarmEngine = audioEngine, session == nil {
            _ = collector?.finish()
            retireEngineSynchronously(staleWarmEngine)
        }

        let collector = try AudioCollector(
            preRollOnly: false,
            whisperMode: whisperMode,
            maximumSamples: maxSamples,
            startMuted: startMuted,
            autoStopSilenceSamples: autoStopSamples,
            onLevels: callbacks.onLevels,
            onLimit: callbacks.onLimit,
            onSamples: callbacks.onSamples,
            onPauseBoundary: callbacks.onPauseBoundary,
            onSilenceWarning: callbacks.onSilenceWarning,
            onClippingWarning: callbacks.onClippingWarning,
            onAutoStopSilence: callbacks.onAutoStopSilence)

        if let pendingStop = sessionStopTask {
            let drained = await Self.awaitWithin(seconds: Self.staleEngineDrainBudgetSeconds) {
                await pendingStop.value
            }
            guard isCaptureActive, captureGeneration == capGen else { throw CancellationError() }
            if drained {
                sessionStopTask = nil
            } else {
                Self.logger.debug("Detaching slow AUHAL engine retire in background so capture start proceeds without stall")
            }
        }

        // Fast path 2: Low-latency AVAudioEngine built, prepared & started off `@MainActor` in a single hop.
        let deviceUID = device.uniqueID
        let btFlag = isBluetooth
        let vpFlag = voiceProcessing
        let engineStartLock = OSAllocatedUnfairLock<(box: AudioEngineBox?, started: Bool, finished: Bool, abandoned: Bool)>(
            initialState: (box: nil, started: false, finished: false, abandoned: false)
        )
        let engineStartTask = Task {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                Self.lifecycleQueue.async {
                    defer { continuation.resume() }
                    do {
                        let deviceID = Self.audioDeviceID(forUID: deviceUID)
                        let engine = try Self.buildAudioEngine(
                            deviceID: deviceID,
                            isBluetooth: btFlag,
                            voiceProcessing: vpFlag,
                            collector: collector
                        )
                        let box = AudioEngineBox(engine)
                        let shouldAbort = engineStartLock.withLock { state -> Bool in
                            if state.abandoned {
                                state.finished = true
                                return true
                            }
                            state.box = box
                            return false
                        }
                        guard !shouldAbort else {
                            engine.inputNode.removeTap(onBus: 0)
                            return
                        }
                        try engine.start()
                        let stopLate = engineStartLock.withLock { state -> Bool in
                            state.finished = true
                            if state.abandoned { return true }
                            state.started = true
                            return false
                        }
                        if stopLate {
                            engine.inputNode.removeTap(onBus: 0)
                            engine.stop()
                        }
                    } catch {
                        let engineToClean = engineStartLock.withLock { state -> AudioEngineBox? in
                            state.finished = true
                            return state.abandoned ? state.box : nil
                        }
                        if let engineToClean {
                            engineToClean.engine.inputNode.removeTap(onBus: 0)
                            engineToClean.engine.stop()
                        }
                    }
                }
            }
        }
        sessionStartTask = engineStartTask
        let completedInTime = await Self.awaitWithin(seconds: Self.sessionStartTimeoutSeconds) {
            await engineStartTask.value
        }
        if completedInTime { sessionStartTask = nil }
        let isStillActive = isCaptureActive && captureGeneration == capGen
        let startOutcome = engineStartLock.withLock { state -> (box: AudioEngineBox?, started: Bool, finished: Bool) in
            if !completedInTime || !isStillActive { state.abandoned = true }
            return (state.box, state.started, state.finished)
        }
        guard isStillActive else {
            _ = collector.finish()
            if startOutcome.finished, let engine = startOutcome.box?.engine {
                sessionStopTask = Self.retireAudioEngineOffMain(engine, priorStop: sessionStopTask)
            }
            throw CancellationError()
        }
        if completedInTime, startOutcome.started, let box = startOutcome.box, box.engine.isRunning {
            self.audioEngine = box.engine
            self.collector = collector
            self.activeDeviceUID = device.uniqueID
            self.activeVoiceProcessing = voiceProcessing
            startedSuccessfully = true
            return
        }
        if let engine = startOutcome.box?.engine {
            _ = collector.finish()
            if startOutcome.finished {
                sessionStopTask = Self.retireAudioEngineOffMain(engine, priorStop: sessionStopTask)
            }
        }

        // Fallback path: AVCaptureSession (handles exotic aggregate/virtual drivers gracefully).
        let fallbackCollector = startOutcome.box == nil
            ? collector
            : try AudioCollector(
                preRollOnly: false,
                whisperMode: whisperMode,
                maximumSamples: maxSamples,
                startMuted: startMuted,
                autoStopSilenceSamples: autoStopSamples,
                onLevels: callbacks.onLevels,
                onLimit: callbacks.onLimit,
                onSamples: callbacks.onSamples,
                onPauseBoundary: callbacks.onPauseBoundary,
                onSilenceWarning: callbacks.onSilenceWarning,
                onClippingWarning: callbacks.onClippingWarning,
                onAutoStopSilence: callbacks.onAutoStopSilence
            )

        guard let input = try? AVCaptureDeviceInput(device: device) else {
            throw Failure.captureUnavailable
        }

        let capture = AVCaptureSession()
        let output = AVCaptureAudioDataOutput()
        output.audioSettings = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: DictationWire.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false
        ]
        guard capture.canAddInput(input), capture.canAddOutput(output) else {
            throw Failure.captureUnavailable
        }
        capture.addInput(input)
        capture.addOutput(output)
        output.setSampleBufferDelegate(fallbackCollector, queue: fallbackCollector.queue)
        self.session = capture
        self.output = output
        self.collector = fallbackCollector
        self.activeDeviceUID = device.uniqueID
        self.activeVoiceProcessing = voiceProcessing

        let box = CaptureSessionBox(capture)
        let startTask = Task {
            await withCheckedContinuation { continuation in
                Self.lifecycleQueue.async {
                    box.session.startRunning()
                    continuation.resume()
                }
            }
        }
        sessionStartTask = startTask
        let started = await Self.awaitWithin(seconds: Self.sessionStartTimeoutSeconds) {
            await startTask.value
        }
        if started { sessionStartTask = nil }
        guard isCaptureActive, captureGeneration == capGen else {
            _ = await stop()
            throw CancellationError()
        }
        guard started, self.session === capture, capture.isRunning else {
            _ = await stop()
            throw Failure.captureUnavailable
        }
        startedSuccessfully = true
    }

    private struct CollectorCallbacks: Sendable {
        let onLevels: @Sendable ([Float]) -> Void
        let onLimit: @Sendable () -> Void
        let onSamples: (@Sendable ([Float]) -> Void)?
        let onPauseBoundary: (@Sendable (_ candidateEndSample: Int) -> Void)?
        let onSilenceWarning: (@Sendable (Bool) -> Void)?
        let onClippingWarning: (@Sendable (Bool) -> Void)?
        let onAutoStopSilence: (@Sendable () -> Void)?
    }

    nonisolated private static func makeCollectorCallbacks(
        capture: DictationCapture,
        samplesHandler: (@Sendable ([Float]) -> Void)?,
        pauseHandler: (@Sendable (Int) -> Void)?
    ) -> CollectorCallbacks {
        CollectorCallbacks(
            onLevels: { [weak capture] levels in
                Task { @MainActor [weak capture] in capture?.onLevels?(levels) }
            },
            onLimit: { [weak capture] in
                Task { @MainActor [weak capture] in capture?.onLimit?() }
            },
            onSamples: samplesHandler,
            onPauseBoundary: pauseHandler,
            onSilenceWarning: { [weak capture] silent in
                Task { @MainActor [weak capture] in capture?.onSilenceWarning?(silent) }
            },
            onClippingWarning: { [weak capture] clipping in
                Task { @MainActor [weak capture] in capture?.onClippingWarning?(clipping) }
            },
            onAutoStopSilence: { [weak capture] in
                Task { @MainActor [weak capture] in capture?.onAutoStopSilence?() }
            }
        )
    }

    /// Creates a nonisolated audio tap closure safe for execution on AVAudioEngine's realtime service queue.
    nonisolated static func makeAudioTapBlock(
        targetFormat: AVAudioFormat,
        onPCM16kHz: @escaping @Sendable ([Float]) -> Void
    ) -> (AVAudioPCMBuffer, AVAudioTime) -> Void {
        let resampler = AudioTapResampler(targetFormat: targetFormat)
        return { buffer, _ in
            if let outSamples = resampler.convertTo16kHzMono(buffer), !outSamples.isEmpty {
                onPCM16kHz(outSamples)
            }
        }
    }

    nonisolated private static func buildAudioEngine(
        deviceID: AudioDeviceID?,
        isBluetooth: Bool,
        voiceProcessing: Bool,
        collector: AudioCollector
    ) throws -> AVAudioEngine {
        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        if voiceProcessing, !isBluetooth {
            try? inputNode.setVoiceProcessingEnabled(true)
        }

        if let au = inputNode.audioUnit, var devID = deviceID {
            let status = AudioUnitSetProperty(
                au,
                kAudioOutputUnitProperty_CurrentDevice,
                kAudioUnitScope_Global,
                0,
                &devID,
                UInt32(MemoryLayout<AudioDeviceID>.size)
            )
            if status != noErr {
                Self.logger.debug("AudioUnit device binding returned status \(status); using AVAudioEngine default route")
            }
        }

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0,
              let targetFormat = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: Double(DictationWire.sampleRate),
                  channels: 1,
                  interleaved: false
              )
        else {
            throw Failure.captureUnavailable
        }

        let tapBlock = makeAudioTapBlock(targetFormat: targetFormat) { [collector] outSamples in
            collector.enqueuePCM16kHz(outSamples)
        }
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil, block: tapBlock)
        engine.prepare()
        return engine
    }

    func stop() async -> [Float] {
        isCaptureActive = false
        captureGeneration &+= 1
        // Warm pre-roll engine keeps running cleanly only when active device & voice-processing match warm config.
        if let engine = audioEngine {
            let matchesWarmConfig = warmPreRollActive
                && activeDeviceUID == warmPreRollDeviceUID
                && activeVoiceProcessing == warmPreRollVoiceProcessing
            if matchesWarmConfig {
                let samples = collector?.demoteToPreRoll() ?? []
                return samples
            }
            self.audioEngine = nil
            self.activeDeviceUID = nil
            self.activeVoiceProcessing = false
            let samples = collector?.finish() ?? []
            collector = nil
            let previousStart = sessionStartTask
            sessionStartTask = nil
            let previousStop = sessionStopTask
            let box = AudioEngineBox(engine)
            sessionStopTask = Task {
                await previousStop?.value
                await previousStart?.value
                await withCheckedContinuation { continuation in
                    Self.lifecycleQueue.async {
                        box.engine.inputNode.removeTap(onBus: 0)
                        box.engine.stop()
                        continuation.resume()
                    }
                }
            }
            return samples
        }

        guard let session else { return [] }
        self.session = nil
        self.activeDeviceUID = nil
        self.activeVoiceProcessing = false
        output?.setSampleBufferDelegate(nil, queue: nil)
        output = nil
        let samples = collector?.finish() ?? []
        collector = nil
        let box = CaptureSessionBox(session)
        let previousStart = sessionStartTask
        sessionStartTask = nil
        let previousStop = sessionStopTask
        sessionStopTask = Task {
            await previousStop?.value
            await previousStart?.value
            await withCheckedContinuation { continuation in
                Self.lifecycleQueue.async {
                    box.session.stopRunning()
                    continuation.resume()
                }
            }
        }
        return samples
    }

    private static func awaitOnLifecycleQueue(
        seconds: Double,
        operation: @escaping @Sendable () -> Void
    ) async -> Bool {
        let settled = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { continuation in
            lifecycleQueue.asyncAfter(deadline: .now() + seconds) {
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    continuation.resume(returning: false)
                }
            }
            lifecycleQueue.async {
                operation()
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    continuation.resume(returning: true)
                }
            }
        }
    }

    private static func awaitWithin(
        seconds: Double,
        operation: @escaping @Sendable () async -> Void
    ) async -> Bool {
        let settled = OSAllocatedUnfairLock(initialState: false)
        return await withCheckedContinuation { continuation in
            let timeout = Task {
                try? await Task.sleep(for: .seconds(seconds))
                guard !Task.isCancelled else { return }
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    continuation.resume(returning: false)
                }
            }
            Task {
                await operation()
                timeout.cancel()
                if settled.withLock({ let was = $0; $0 = true; return !was }) {
                    continuation.resume(returning: true)
                }
            }
        }
    }

    nonisolated static func verifyPostFinishAudioChunkSafety() -> Bool {
        let levelsFired = OSAllocatedUnfairLock(initialState: false)
        guard let collector = try? AudioCollector(
            preRollOnly: false,
            onLevels: { _ in levelsFired.withLock { $0 = true } },
            onLimit: {}
        ) else {
            return false
        }
        let initial = [Float](repeating: 0.05, count: 1_024)
        collector.enqueuePCM16kHz(initial)
        // Drain serial audio queue to ensure initial chunk updates waveformStartIndex = 1_024.
        _ = collector.snapshot()
        let collected = collector.finish()
        guard collected.count == 1_024 else { return false }

        levelsFired.withLock { $0 = false }
        // Simulate a late AUHAL tap buffer (smaller than prior waveformStartIndex) arriving post-finish.
        let lateChunk = [Float](repeating: 0.05, count: 341)
        collector.enqueuePCM16kHz(lateChunk)
        let postFinishSnapshot = collector.snapshot()
        return postFinishSnapshot.isEmpty && !levelsFired.withLock { $0 }
    }

    func snapshot() -> [Float] {
        let hasSource = session != nil || audioEngine != nil
        guard isCaptureActive, hasSource else { return [] }
        return collector?.snapshot() ?? []
    }

    func slice(from startSample: Int, upTo candidateEndSample: Int) -> (endSample: Int, samples: [Float])? {
        let hasSource = session != nil || audioEngine != nil
        guard isCaptureActive, hasSource else { return nil }
        return collector?.slice(from: startSample, upTo: candidateEndSample)
    }
}

private struct AudioEngineBox: @unchecked Sendable {
    let engine: AVAudioEngine
    init(_ engine: AVAudioEngine) { self.engine = engine }
}

// Configuration stays on main; only start/stop run off-main, in sequence.
private struct CaptureSessionBox: @unchecked Sendable {
    let session: AVCaptureSession
    init(_ session: AVCaptureSession) { self.session = session }
}

// Sample buffers and mutable state are confined to the delegate queue, including finish().
private final class AudioCollector: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate,
    @unchecked Sendable
{
    let queue = DispatchQueue(label: "com.sauravsz.szcast.dictation.audio")
    private var samples: [Float] = []
    private var displayedLevels: [Float]
    private let spectrum: DictationSpectrum
    private let preRollRing = PreRollRingBuffer(capacity: 5_600)
    private var preRollOnly: Bool
    private var isFinished = false
    private var waveformStartIndex = 0
    private var lastLevelUpdate: TimeInterval = 0
    private var reachedLimit = false
    private var whisperMode: Bool
    private var silentSamples = 0
    private var silenceReported = false
    private var clippingStreak = 0
    private var nonClippingSamples = 0
    private var clippingReported = false
    private var activeSpeechSinceNotifySamples = 0
    private var trailingPauseSamples = 0
    private var maximumSamples: Int
    private var muted: Bool
    private var autoStopSilenceSamples: Int
    private var trailingSilentSamples = 0
    private var autoStopTriggered = false
    private var heardAnySpeech = false
    private var onLevels: @Sendable ([Float]) -> Void
    private var onLimit: @Sendable () -> Void
    private var onSamples: (@Sendable ([Float]) -> Void)?
    private var onPauseBoundary: (@Sendable (_ candidateEndSample: Int) -> Void)?
    private var onSilenceWarning: (@Sendable (Bool) -> Void)?
    private var onClippingWarning: (@Sendable (Bool) -> Void)?
    private var onAutoStopSilence: (@Sendable () -> Void)?

    init(
        preRollOnly: Bool = false,
        whisperMode: Bool = false,
        maximumSamples: Int = DictationWire.maximumSamples,
        startMuted: Bool = false,
        autoStopSilenceSamples: Int = 0,
        onLevels: @escaping @Sendable ([Float]) -> Void,
        onLimit: @escaping @Sendable () -> Void,
        onSamples: (@Sendable ([Float]) -> Void)? = nil,
        onPauseBoundary: (@Sendable (_ candidateEndSample: Int) -> Void)? = nil,
        onSilenceWarning: (@Sendable (Bool) -> Void)? = nil,
        onClippingWarning: (@Sendable (Bool) -> Void)? = nil,
        onAutoStopSilence: (@Sendable () -> Void)? = nil
    ) throws {
        self.preRollOnly = preRollOnly
        self.whisperMode = whisperMode
        self.maximumSamples = maximumSamples
        self.muted = startMuted
        self.autoStopSilenceSamples = autoStopSilenceSamples
        spectrum = try DictationSpectrum()
        displayedLevels = [Float](repeating: 0, count: DictationSpectrum.barCount)
        self.onLevels = onLevels
        self.onLimit = onLimit
        self.onSamples = onSamples
        self.onPauseBoundary = onPauseBoundary
        self.onSilenceWarning = onSilenceWarning
        self.onClippingWarning = onClippingWarning
        self.onAutoStopSilence = onAutoStopSilence
    }

    func setMuted(_ isMuted: Bool) {
        queue.async { self.muted = isMuted }
    }

    func promoteFromPreRoll(
        whisperMode: Bool,
        maximumSamples: Int,
        startMuted: Bool,
        autoStopSilenceSamples: Int,
        onLevels: @escaping @Sendable ([Float]) -> Void,
        onLimit: @escaping @Sendable () -> Void,
        onSamples: (@Sendable ([Float]) -> Void)?,
        onPauseBoundary: (@Sendable (_ candidateEndSample: Int) -> Void)?,
        onSilenceWarning: (@Sendable (Bool) -> Void)?,
        onClippingWarning: (@Sendable (Bool) -> Void)?,
        onAutoStopSilence: (@Sendable () -> Void)?
    ) {
        queue.sync {
            let prefix = startMuted ? [] : preRollRing.drain()
            self.samples = prefix
            self.waveformStartIndex = prefix.count
            self.lastLevelUpdate = 0
            self.reachedLimit = false
            self.whisperMode = whisperMode
            self.maximumSamples = maximumSamples
            self.muted = startMuted
            self.autoStopSilenceSamples = autoStopSilenceSamples
            self.silentSamples = 0
            self.silenceReported = false
            self.clippingStreak = 0
            self.nonClippingSamples = 0
            self.clippingReported = false
            self.activeSpeechSinceNotifySamples = 0
            self.trailingPauseSamples = 0
            self.trailingSilentSamples = 0
            self.autoStopTriggered = false
            self.heardAnySpeech = false
            self.onLevels = onLevels
            self.onLimit = onLimit
            self.onSamples = onSamples
            self.onPauseBoundary = onPauseBoundary
            self.onSilenceWarning = onSilenceWarning
            self.onClippingWarning = onClippingWarning
            self.onAutoStopSilence = onAutoStopSilence
            self.preRollOnly = false
            self.isFinished = false
            // Keep the live stream aligned with the recording returned by stop().
            if !prefix.isEmpty { onSamples?(prefix) }
        }
    }

    func demoteToPreRoll() -> [Float] {
        queue.sync {
            let out = samples
            samples.removeAll(keepingCapacity: true)
            preRollRing.clear()
            waveformStartIndex = 0
            lastLevelUpdate = 0
            isFinished = false
            preRollOnly = true
            onLevels = { _ in }
            onLimit = {}
            onSamples = nil
            onPauseBoundary = nil
            onSilenceWarning = nil
            onClippingWarning = nil
            onAutoStopSilence = nil
            return out
        }
    }

    func enqueuePCM16kHz(_ incoming: [Float]) {
        queue.async { [weak self] in
            self?.processIncoming(incoming)
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        var blockBuffer: CMBlockBuffer?
        var bufferList = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 0, mData: nil))
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer, bufferListSizeNeededOut: nil, bufferListOut: &bufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0, blockBufferOut: &blockBuffer)
        guard status == noErr, let data = bufferList.mBuffers.mData else { return }
        let count = Int(bufferList.mBuffers.mDataByteSize) / MemoryLayout<Float>.size
        guard count > 0 else { return }
        let floats = data.assumingMemoryBound(to: Float.self)
        let incoming = Array(UnsafeBufferPointer(start: floats, count: count))
        processIncoming(incoming)
    }

    private func processIncoming(_ incoming: [Float]) {
        guard !isFinished else { return }
        if preRollOnly {
            preRollRing.append(incoming)
            return
        }
        guard !incoming.isEmpty, samples.count < maximumSamples else { return }
        let accepted = min(incoming.count, maximumSamples - samples.count)
        var chunk: [Float]
        if muted {
            chunk = [Float](repeating: 0, count: accepted)
        } else {
            chunk = accepted == incoming.count ? incoming : Array(incoming.prefix(accepted))
            if whisperMode {
                for i in 0..<chunk.count {
                    let sample = chunk[i] * 3.2
                    chunk[i] = sample / (1.0 + abs(sample) * 0.2)
                }
            }
        }
        samples.append(contentsOf: chunk)
        onSamples?(chunk)

        var chunkRms: Float = 0
        var chunkPeak: Float = 0
        vDSP_rmsqv(chunk, 1, &chunkRms, vDSP_Length(chunk.count))
        vDSP_maxmgv(chunk, 1, &chunkPeak, vDSP_Length(chunk.count))
        if chunkRms >= 0.003 { heardAnySpeech = true }

        // Clipping detector: warn if >= 4 blocks peak near full scale.
        if !muted && chunkPeak >= 0.992 {
            clippingStreak += 1
            nonClippingSamples = 0
            if clippingStreak >= 4, !clippingReported {
                clippingReported = true
                onClippingWarning?(true)
            }
        } else {
            nonClippingSamples += chunk.count
            if clippingReported, nonClippingSamples >= 24_000 {
                clippingReported = false
                clippingStreak = 0
                onClippingWarning?(false)
            }
        }

        if muted {
            silentSamples = 0
            if silenceReported {
                silenceReported = false
                onSilenceWarning?(false)
            }
        } else {
            let threshold: Float = heardAnySpeech ? 0.0003 : 0.0012
            let requiredSamples = heardAnySpeech ? 48_000 : 24_000
            if chunkRms < threshold {
                silentSamples += chunk.count
                if silentSamples >= requiredSamples, !silenceReported {
                    silenceReported = true
                    onSilenceWarning?(true)
                }
            } else {
                silentSamples = 0
                if silenceReported, chunkRms > 0.003 {
                    silenceReported = false
                    onSilenceWarning?(false)
                }
            }
        }

        // Only notify pause boundaries past the contiguous local buffer limit (120s).
        if !muted, onPauseBoundary != nil {
            if samples.count > DictationAudioChunks.contiguousLocalLimitSamples {
                if chunkRms < 0.002 {
                    trailingPauseSamples += chunk.count
                    if activeSpeechSinceNotifySamples >= 160_000, trailingPauseSamples >= 24_000 {
                        activeSpeechSinceNotifySamples = 0
                        trailingPauseSamples = 0
                        onPauseBoundary?(samples.count)
                    }
                } else if chunkRms >= 0.006 {
                    activeSpeechSinceNotifySamples += chunk.count
                    trailingPauseSamples = 0
                }
            } else {
                activeSpeechSinceNotifySamples = 0
                trailingPauseSamples = 0
            }
        }

        if autoStopSilenceSamples > 0, heardAnySpeech, !muted, !autoStopTriggered {
            if chunkRms < 0.0015 {
                trailingSilentSamples += chunk.count
                if trailingSilentSamples >= autoStopSilenceSamples {
                    autoStopTriggered = true
                    onAutoStopSilence?()
                }
            } else {
                trailingSilentSamples = 0
            }
        }

        if samples.count == maximumSamples, !reachedLimit {
            reachedLimit = true
            onLimit()
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastLevelUpdate >= 0.05 else { return }
        lastLevelUpdate = now
        let safeStart = max(0, min(waveformStartIndex, samples.count))
        let levels = spectrum.levels(for: samples[safeStart...])
        waveformStartIndex = samples.count
        let levelCount = min(levels.count, displayedLevels.count)
        for index in 0..<levelCount {
            let response: Float = levels[index] > displayedLevels[index] ? 0.6 : 0.25
            displayedLevels[index] += (levels[index] - displayedLevels[index]) * response
        }
        onLevels(displayedLevels)
    }

    func finish() -> [Float] {
        queue.sync {
            isFinished = true
            let out = samples
            samples.removeAll(keepingCapacity: false)
            preRollRing.clear()
            waveformStartIndex = 0
            lastLevelUpdate = 0
            onLevels = { _ in }
            onLimit = {}
            onSamples = nil
            onPauseBoundary = nil
            onSilenceWarning = nil
            onClippingWarning = nil
            onAutoStopSilence = nil
            return out
        }
    }

    func snapshot() -> [Float] { queue.sync { samples } }

    func slice(from startSample: Int, upTo candidateEndSample: Int) -> (endSample: Int, samples: [Float])? {
        queue.sync {
            let lower = max(0, startSample)
            let upper = min(samples.count, candidateEndSample)
            guard upper - lower >= DictationAudioChunks.minimumLiveSamples else { return nil }
            let cutIndex = DictationAudioChunks.liveCut(in: samples, from: lower, to: upper)
            guard cutIndex - lower >= DictationAudioChunks.minimumLiveSamples else { return nil }
            return (cutIndex, Array(samples[lower..<cutIndex]))
        }
    }
}
