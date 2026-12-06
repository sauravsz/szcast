import AVFoundation
import Foundation
import os
import Speech

/// On-device real-time speech preview recognizer for the floating dictation pill.
/// Runs in parallel with audio recording to provide live visual feedback of what the user is saying.
/// Used for DISPLAY ONLY in the pill — final transcription and polishing are handled by Parakeet + S1.
@available(macOS 26.0, *)
actor DictationLivePreviewRecognizer {
    private var analyzer: SpeechAnalyzer?
    private var streamContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var collectorTask: Task<Void, Never>?
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?
    private var targetFormat: AVAudioFormat?
    private var cachedRequestedLocaleID: String?
    private var cachedEffectiveLocale: Locale?
    private var isSessionActive = false
    private var sessionGeneration: UInt64 = 0
    private var committedText = ""
    private var inFlightText = ""

    // Universal fallback via SFSpeechRecognizer
    private var sfRecognizer: SFSpeechRecognizer?
    private var sfRequest: SFSpeechAudioBufferRecognitionRequest?
    private var sfTask: SFSpeechRecognitionTask?

    init() {
        sourceFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 16000,
            channels: 1,
            interleaved: false
        )
    }

    private func resetAudioPreparationCache() {
        targetFormat = nil
        converter = nil
        cachedEffectiveLocale = nil
        cachedRequestedLocaleID = nil
    }

    /// Sweeps any leaked `AssetInventory` locale reservations other than the single active kept locale (#5167)
    /// so repeated previews or language switches never exhaust per-app locale claim slots (error code 11).
    private func sweepUnkeptLocaleClaims(keeping keptLocale: Locale?) async {
        let reserved = await AssetInventory.reservedLocales
        guard !reserved.isEmpty else { return }
        for locale in reserved {
            if let keptLocale, Self.localesMatch(locale, keptLocale) {
                continue
            }
            await AssetInventory.release(reservedLocale: locale)
        }
    }

    private func claimLocaleIfNeeded(_ locale: Locale) async {
        await sweepUnkeptLocaleClaims(keeping: locale)
        let reserved = await AssetInventory.reservedLocales
        if reserved.contains(where: { Self.localesMatch($0, locale) }) {
            return
        }
        _ = try? await AssetInventory.reserve(locale: locale)
    }

    nonisolated static func localesMatch(_ lhs: Locale, _ rhs: Locale) -> Bool {
        lhs.identifier.caseInsensitiveCompare(rhs.identifier) == .orderedSame
    }

    func prewarm(locale: Locale = .current) async {
        if cachedRequestedLocaleID == locale.identifier, targetFormat != nil { return }
        if cachedRequestedLocaleID != locale.identifier {
            resetAudioPreparationCache()
        }
        guard let source = sourceFormat else { return }
        let effectiveLocale = await resolveEffectiveLocale(locale)
        await claimLocaleIfNeeded(effectiveLocale)
        cachedRequestedLocaleID = locale.identifier
        self.cachedEffectiveLocale = effectiveLocale
        let probe = DictationTranscriber(locale: effectiveLocale, preset: .progressiveLongDictation)
        guard let target = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [probe],
            considering: source
        ) else { return }
        self.targetFormat = target
        self.converter = (source == target) ? nil : AVAudioConverter(from: source, to: target)

        let warmAnalyzer = SpeechAnalyzer(modules: [probe])
        try? await warmAnalyzer.prepareToAnalyze(in: target)
        await warmAnalyzer.cancelAndFinishNow()
    }

    func start(
        locale: Locale = .current,
        shouldContinue: (@Sendable () -> Bool)? = nil,
        onText: @escaping @Sendable (String) -> Void
    ) async {
        stop()
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isSessionActive = true
        committedText = ""
        inFlightText = ""

        func stillValid() -> Bool {
            isSessionActive && sessionGeneration == gen && (shouldContinue?() ?? true)
        }

        if cachedRequestedLocaleID != locale.identifier {
            resetAudioPreparationCache()
        }

        guard let source = sourceFormat else {
            isSessionActive = false
            return
        }
        do {
            let effectiveLocale: Locale
            if let cached = cachedEffectiveLocale {
                effectiveLocale = cached
            } else {
                effectiveLocale = await resolveEffectiveLocale(locale)
                guard stillValid() else {
                    isSessionActive = false
                    return
                }
                await claimLocaleIfNeeded(effectiveLocale)
                guard stillValid() else {
                    isSessionActive = false
                    return
                }
                cachedEffectiveLocale = effectiveLocale
                cachedRequestedLocaleID = locale.identifier
            }

            let module = DictationTranscriber(locale: effectiveLocale, preset: .progressiveLongDictation)

            let target: AVAudioFormat
            if let cachedTarget = targetFormat {
                target = cachedTarget
            } else {
                guard let resolvedTarget = await SpeechAnalyzer.bestAvailableAudioFormat(
                    compatibleWith: [module],
                    considering: source
                ) else {
                    guard stillValid() else {
                        isSessionActive = false
                        return
                    }
                    startSFSpeechFallback(locale: effectiveLocale, onText: onText)
                    return
                }
                guard stillValid() else {
                    isSessionActive = false
                    return
                }
                targetFormat = resolvedTarget
                converter = (source == resolvedTarget) ? nil : AVAudioConverter(from: source, to: resolvedTarget)
                target = resolvedTarget
            }

            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream(
                bufferingPolicy: .bufferingNewest(50)
            )
            self.streamContinuation = continuation

            let analyzer = SpeechAnalyzer(modules: [module])
            try await analyzer.prepareToAnalyze(in: target)
            guard stillValid() else {
                self.streamContinuation?.finish()
                self.streamContinuation = nil
                self.isSessionActive = false
                await analyzer.cancelAndFinishNow()
                return
            }
            try await analyzer.start(inputSequence: stream)
            guard stillValid() else {
                self.streamContinuation?.finish()
                self.streamContinuation = nil
                self.isSessionActive = false
                await analyzer.cancelAndFinishNow()
                return
            }
            self.analyzer = analyzer

            self.collectorTask = Task { [weak self] in
                do {
                    for try await result in module.results {
                        guard let self, await self.isActive(generation: gen) else { break }
                        let text = String(result.text.characters)
                        let isFinal = result.isFinal
                        let current = await self.updateText(piece: text, isFinal: isFinal)
                        guard await self.isActive(generation: gen) else { break }
                        onText(current)
                    }
                } catch {
                    // Preview stream finished or cancelled
                }
            }
        } catch {
            // Clear stale SpeechAnalyzer format/locale caches and sweep unkept claims on failure.
            resetAudioPreparationCache()
            await sweepUnkeptLocaleClaims(keeping: nil)
            self.analyzer = nil
            self.streamContinuation?.finish()
            self.streamContinuation = nil
            guard stillValid() else {
                self.isSessionActive = false
                return
            }
            startSFSpeechFallback(locale: locale, onText: onText)
        }
    }

    private func isActive(generation: UInt64) -> Bool {
        isSessionActive && sessionGeneration == generation
    }

    private func resolveEffectiveLocale(_ locale: Locale) async -> Locale {
        let installed = await DictationTranscriber.installedLocales
        if let matched = Self.matchingInstalledLocale(for: locale, in: installed) {
            return matched
        }
        return (await DictationTranscriber.supportedLocale(equivalentTo: locale))
            ?? Locale(identifier: "en-US")
    }

    /// Distinguishes Cantonese (`zh-HK`, `yue`) from Mandarin (`zh-CN`, `zh-TW`) so fallback
    /// never crosses spoken Chinese languages (#4828).
    static func isCantonese(_ tag: String) -> Bool {
        let parts = Locale.Language.Components(identifier: tag)
        guard let code = parts.languageCode?.identifier else { return false }
        return code == "yue" || (code == "zh" && parts.region?.identifier == "HK")
    }

    static func matchingInstalledLocale(for requested: Locale, in installed: [Locale]) -> Locale? {
        if let exact = installed.first(where: { $0.identifier == requested.identifier }) {
            return exact
        }
        let isChineseGroup = ["zh", "yue"].contains(requested.language.languageCode?.identifier ?? "")
        let wantsCantonese = isCantonese(requested.identifier)
        if let sameLanguage = installed.first(where: { candidate in
            let candidateCode = candidate.language.languageCode?.identifier ?? ""
            if isChineseGroup {
                return ["zh", "yue"].contains(candidateCode) && isCantonese(candidate.identifier) == wantsCantonese
            }
            return candidate.language.languageCode == requested.language.languageCode
        }) {
            return sameLanguage
        }
        return installed.first
    }

    private func startSFSpeechFallback(
        locale: Locale,
        onText: @escaping @Sendable (String) -> Void
    ) {
        let recognizer = SFSpeechRecognizer(locale: locale) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else {
            self.isSessionActive = false
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }
        self.sfRecognizer = recognizer
        self.sfRequest = request
        self.isSessionActive = true

        self.sfTask = Self.makeRecognitionTask(recognizer: recognizer, request: request, onText: onText)
    }

    nonisolated private static func makeRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onText: @escaping @Sendable (String) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, _ in
            if let result {
                let transcription = result.bestTranscription.formattedString
                onText(transcription)
            }
        }
    }

    private static func join(_ a: String, _ b: String) -> String {
        let aTrim = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let bTrim = b.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !aTrim.isEmpty else { return bTrim }
        guard !bTrim.isEmpty else { return aTrim }
        guard let last = aTrim.last, let first = bTrim.first else { return aTrim + bTrim }
        if last.isWhitespace || first.isWhitespace { return aTrim + bTrim }
        if first == "." || first == "," || first == "!" || first == "?" || first == ":" || first == ";" {
            return aTrim + bTrim
        }
        return aTrim + " " + bTrim
    }

    private func updateText(piece: String, isFinal: Bool) -> String {
        if isFinal {
            committedText = Self.join(committedText, piece)
            inFlightText = ""
        } else {
            inFlightText = piece
        }
        let full = Self.join(committedText, inFlightText)
        return Self.applyBound(full)
    }

    private static func applyBound(_ text: String) -> String {
        guard text.count > 2000 else { return text }
        let tail = String(text.suffix(2000))
        guard let space = tail.firstIndex(of: " ") else { return tail }
        return String(tail[tail.index(after: space)...])
    }

    func feed(_ samples: [Float]) {
        guard isSessionActive, !samples.isEmpty else { return }

        // SFSpeechRecognizer fallback feeding
        if let sfRequest, let source = sourceFormat,
           let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
           let channel = buffer.floatChannelData {
            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                channel[0].update(from: base, count: samples.count)
            }
            sfRequest.append(buffer)
            return
        }

        // SpeechAnalyzer feeding
        guard let continuation = streamContinuation, let source = sourceFormat, let target = targetFormat,
              let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let channel = buffer.floatChannelData
        else { return }
        buffer.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            guard let base = src.baseAddress else { return }
            channel[0].update(from: base, count: samples.count)
        }

        let bufferToSend: AVAudioPCMBuffer
        if let converter {
            let ratio = target.sampleRate / source.sampleRate
            let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up) + 512)
            guard let outBuffer = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
            var supplied = false
            var error: NSError?
            nonisolated(unsafe) let inBuf = buffer
            converter.convert(to: outBuffer, error: &error) { _, outStatus in
                if supplied {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                supplied = true
                outStatus.pointee = .haveData
                return inBuf
            }
            guard error == nil, outBuffer.frameLength > 0 else { return }
            bufferToSend = outBuffer
        } else {
            bufferToSend = buffer
        }

        nonisolated(unsafe) let finalBuf = bufferToSend
        continuation.yield(AnalyzerInput(buffer: finalBuf))
    }

    func stop() {
        sessionGeneration &+= 1
        guard isSessionActive else { return }
        isSessionActive = false
        sfTask?.cancel()
        sfTask = nil
        sfRequest?.endAudio()
        sfRequest = nil
        sfRecognizer = nil
        collectorTask?.cancel()
        collectorTask = nil
        streamContinuation?.finish()
        streamContinuation = nil
        if let analyzer {
            let gen = sessionGeneration
            Task { [weak self] in
                await analyzer.cancelAndFinishNow()
                guard let self else { return }
                let stillSameGen = await self.isCurrentGeneration(gen)
                if stillSameGen {
                    await self.sweepUnkeptLocaleClaims(keeping: self.cachedEffectiveLocale)
                }
            }
        }
        analyzer = nil
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        sessionGeneration == gen
    }
}

/// Coordinator bridging audio recording with the live preview recognizer.
final class DictationLivePreviewCoordinator: @unchecked Sendable {
    private struct CoordinatorState: @unchecked Sendable {
        var generation: UInt64 = 0
        var lastTask: Task<Void, Never>?
        var onPreviewText: (@Sendable (String) -> Void)?
    }

    private var liveRecognizer: Any?
    private let stateLock = OSAllocatedUnfairLock(initialState: CoordinatorState())

    var onPreviewText: (@Sendable (String) -> Void)? {
        get { stateLock.withLock { $0.onPreviewText } }
        set { stateLock.withLock { $0.onPreviewText = newValue } }
    }

    init() {
        if #available(macOS 26.0, *) {
            self.liveRecognizer = DictationLivePreviewRecognizer()
        }
    }

    private func currentGeneration() -> UInt64 {
        stateLock.withLock { $0.generation }
    }

    private func enqueue(_ operation: @escaping @Sendable () async -> Void) {
        stateLock.withLock { state in
            let previous = state.lastTask
            let next = Task {
                _ = await previous?.value
                await operation()
            }
            state.lastTask = next
        }
    }

    func prewarm(locale: Locale = .current) {
        if #available(macOS 26.0, *) {
            if let recognizer = liveRecognizer as? DictationLivePreviewRecognizer {
                enqueue {
                    await recognizer.prewarm(locale: locale)
                }
            }
        }
    }

    func start(locale: Locale = .current) {
        if #available(macOS 26.0, *) {
            if let recognizer = liveRecognizer as? DictationLivePreviewRecognizer {
                let gen = stateLock.withLock { state -> UInt64 in
                    state.generation &+= 1
                    return state.generation
                }
                enqueue { [weak self] in
                    guard let self, self.currentGeneration() == gen else { return }
                    await recognizer.start(
                        locale: locale,
                        shouldContinue: { [weak self] in
                            self?.currentGeneration() == gen
                        }
                    ) { [weak self] text in
                        guard let self, self.currentGeneration() == gen else { return }
                        self.onPreviewText?(text)
                    }
                }
            }
        }
    }

    func feed(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        if #available(macOS 26.0, *) {
            if let recognizer = liveRecognizer as? DictationLivePreviewRecognizer {
                let gen = currentGeneration()
                enqueue { [weak self] in
                    guard let self, self.currentGeneration() == gen else { return }
                    await recognizer.feed(samples)
                }
            }
        }
    }

    func stop() {
        if #available(macOS 26.0, *) {
            if let recognizer = liveRecognizer as? DictationLivePreviewRecognizer {
                stateLock.withLock { $0.generation &+= 1 }
                enqueue {
                    await recognizer.stop()
                }
            }
        }
    }
}
