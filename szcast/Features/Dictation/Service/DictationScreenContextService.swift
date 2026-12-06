import AppKit
// `@preconcurrency` downgrades AX diagnostics: the attribute keys are constant C globals.
@preconcurrency import ApplicationServices
import Foundation
import OSLog
import ScreenCaptureKit
import Vision
import os

enum DictationScreenContextService {
    private static let logger = Logger(subsystem: "com.sauravsz.szcast", category: "ScreenContext")
    private static let axWalkTimeout: Float = 0.25

    private struct CachedOCR: Sendable {
        let key: String
        let text: String
        let terms: [String]
        let capturedAt: Date
    }

    private static let ocrCacheLock = OSAllocatedUnfairLock<[String: CachedOCR]>(initialState: [:])
    private static let ocrCacheMaxEntries = 12
    private static let ocrCacheTTL: TimeInterval = 10

    /// Captures fast Accessibility-backed context (title, document/URL, cursor neighborhood, visible UI labels).
    @MainActor
    static func captureFastAXContext(
        for app: NSRunningApplication?,
        includeVisibleTree: Bool = true
    ) -> DictationScreenContext {
        guard let app, !app.isTerminated,
              !DictationInsertionContext.isSecureInputActive
        else { return .empty }
        return captureFastAXContextOffMain(
            pid: app.processIdentifier,
            appName: app.localizedName,
            bundleID: app.bundleIdentifier,
            includeVisibleTree: includeVisibleTree
        )
    }

    /// Off-main-actor Accessibility context capture safe to run concurrently alongside audio capture startup.
    nonisolated static func captureFastAXContextOffMain(
        pid: pid_t,
        appName: String?,
        bundleID: String?,
        includeVisibleTree: Bool = true
    ) -> DictationScreenContext {
        guard pid > 0,
              !DictationVocabularyExtractor.isSensitiveApp(
                  bundleID: bundleID,
                  appName: appName
              )
        else {
            return .empty
        }

        let meta = AccessibilityText.focusedWindowMetadata(pid: pid, bundleID: bundleID)
        if DictationVocabularyExtractor.isSensitiveTextOrPath(meta.windowTitle)
            || DictationVocabularyExtractor.isSensitiveTextOrPath(meta.documentURL)
        {
            return .empty
        }

        guard includeVisibleTree else {
            let titleTerms = DictationVocabularyExtractor.extractContextSymbols(fromWindowTitle: meta.windowTitle)
            return DictationScreenContext(
                appName: appName,
                bundleID: bundleID,
                windowTitle: meta.windowTitle,
                documentURL: meta.documentURL,
                selectedText: nil,
                surroundingText: nil,
                visibleScreenText: nil,
                terms: titleTerms,
                usedOCR: false
            )
        }

        let focusedInfo = readFocusedFieldSnapshot(pid: pid)
        if focusedInfo.isSecure {
            return .empty
        }

        let visibleText = readVisibleWindowText(
            pid: pid,
            maxNodes: 90,
            maxDepth: 5,
            deadlineNanoseconds: DispatchTime.now().uptimeNanoseconds + 25_000_000,
            maxChars: 2_800
        )

        var combinedCorpus = [String]()
        if let title = meta.windowTitle { combinedCorpus.append(title) }
        if let doc = meta.documentURL,
           let last = URL(string: doc)?.lastPathComponent
               ?? doc.split(separator: "/").last.map(String.init)
        {
            combinedCorpus.append(last)
        }
        if let selected = focusedInfo.selected { combinedCorpus.append(selected) }
        if let surrounding = focusedInfo.surrounding { combinedCorpus.append(surrounding) }
        if let visible = visibleText { combinedCorpus.append(visible) }

        let corpusText = combinedCorpus.joined(separator: "\n")
        if DictationVocabularyExtractor.isSensitiveTextOrPath(corpusText) {
            return .empty
        }

        let terms = mergeTerms(
            DictationVocabularyExtractor.extractContextSymbols(fromWindowTitle: meta.windowTitle),
            DictationVocabularyExtractor.extractScreenContextTerms(
                from: corpusText,
                maxTerms: 28,
                isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
            ),
            limit: 32
        )

        return DictationScreenContext(
            appName: appName,
            bundleID: bundleID,
            windowTitle: meta.windowTitle,
            documentURL: meta.documentURL,
            selectedText: focusedInfo.selected,
            surroundingText: focusedInfo.surrounding,
            visibleScreenText: visibleText,
            terms: terms,
            usedOCR: false
        )
    }

    /// Runs optional Vision OCR fallback ONLY when enabled, Screen Recording is granted, and AX yielded sparse context.
    nonisolated static func enrichWithOCRFallbackIfNeeded(
        base: DictationScreenContext,
        pid: pid_t?,
        allowOCR: Bool,
        hasScreenRecordingAccess: Bool,
        isSecureInputActive: Bool
    ) async -> DictationScreenContext {
        guard allowOCR,
              let pid,
              hasScreenRecordingAccess,
              !isSecureInputActive,
              !DictationVocabularyExtractor.isSensitiveApp(bundleID: base.bundleID, appName: base.appName),
              !DictationVocabularyExtractor.isSensitiveTextOrPath(base.windowTitle)
        else {
            return base
        }

        // Skip OCR when Accessibility already surfaced rich context.
        if base.terms.count >= 6 || (base.visibleScreenText?.count ?? 0) >= 160 {
            return base
        }

        let cacheKey = "\(base.bundleID ?? "")|\(base.windowTitle ?? "")|\(pid)"
        if let cached = cachedOCRResult(for: cacheKey) {
            let merged = mergeTerms(base.terms, cached.terms, limit: 36)
            return DictationScreenContext(
                appName: base.appName,
                bundleID: base.bundleID,
                windowTitle: base.windowTitle,
                documentURL: base.documentURL,
                selectedText: base.selectedText,
                surroundingText: base.surroundingText,
                visibleScreenText: base.visibleScreenText ?? cached.text,
                terms: merged,
                usedOCR: true
            )
        }

        guard let ocrText = await captureActiveWindowOCR(pid: pid),
              !ocrText.isEmpty,
              !DictationVocabularyExtractor.isSensitiveTextOrPath(ocrText)
        else {
            return base
        }

        let ocrTerms = DictationVocabularyExtractor.extractScreenContextTerms(
            from: ocrText,
            maxTerms: 24,
            isCommonEnglishWord: { DictationCommonEnglishLexicon.isCommonWord($0) }
        )
        storeOCRCache(CachedOCR(key: cacheKey, text: ocrText, terms: ocrTerms, capturedAt: Date()))
        let merged = mergeTerms(base.terms, ocrTerms, limit: 36)

        return DictationScreenContext(
            appName: base.appName,
            bundleID: base.bundleID,
            windowTitle: base.windowTitle,
            documentURL: base.documentURL,
            selectedText: base.selectedText,
            surroundingText: base.surroundingText,
            visibleScreenText: [base.visibleScreenText, ocrText].compactMap { $0 }.joined(separator: "\n"),
            terms: merged,
            usedOCR: true
        )
    }

    // MARK: - Accessibility Readers

    private struct FocusedFieldSnapshot {
        let isSecure: Bool
        let selected: String?
        let surrounding: String?
    }

    nonisolated private static func readFocusedFieldSnapshot(pid: pid_t) -> FocusedFieldSnapshot {
        guard let element = AccessibilityText.focusedElement(pid: pid) else {
            return FocusedFieldSnapshot(isSecure: false, selected: nil, surrounding: nil)
        }

        if isSecureAXElement(element) {
            return FocusedFieldSnapshot(isSecure: true, selected: nil, surrounding: nil)
        }

        let selected: String? = {
            var selectedVal: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &selectedVal) == .success,
               let sel = selectedVal as? String, !sel.isEmpty {
                return sel.count > 400 ? String(sel.prefix(400)) : sel
            }
            guard case .text(let sel) = AccessibilityText.read(pid: pid), !sel.isEmpty else { return nil }
            return sel.count > 400 ? String(sel.prefix(400)) : sel
        }()

        var valueRef: CFTypeRef?
        let status = AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &valueRef)
        guard status == .success, let fullText = valueRef as? String, !fullText.isEmpty else {
            return FocusedFieldSnapshot(isSecure: false, selected: selected, surrounding: nil)
        }

        let radius = 450
        let surrounding: String
        if let caretLoc = caretUTF16Location(in: element) {
            let utf16 = fullText.utf16
            let clampedLoc = max(0, min(caretLoc, utf16.count))
            let startUTF16 = max(0, clampedLoc - radius)
            let endUTF16 = min(utf16.count, clampedLoc + radius)
            let range = NSRange(location: startUTF16, length: endUTF16 - startUTF16)
            if let swiftRange = Range(range, in: fullText) {
                surrounding = String(fullText[swiftRange])
            } else {
                surrounding = String(fullText.prefix(radius * 2))
            }
        } else {
            surrounding = fullText.count > radius * 2 ? String(fullText.prefix(radius * 2)) : fullText
        }

        return FocusedFieldSnapshot(isSecure: false, selected: selected, surrounding: surrounding)
    }

    nonisolated private static func caretUTF16Location(in element: AXUIElement) -> Int? {
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef,
              CFGetTypeID(rangeRef) == AXValueGetTypeID()
        else { return nil }
        let axRange = unsafeDowncast(rangeRef, to: AXValue.self)
        guard AXValueGetType(axRange) == .cfRange else { return nil }
        var cfRange = CFRange()
        guard AXValueGetValue(axRange, .cfRange, &cfRange), cfRange.location >= 0 else { return nil }
        return cfRange.location
    }

    nonisolated private static func isSecureAXElement(_ element: AXUIElement) -> Bool {
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String,
           subrole == kAXSecureTextFieldSubrole
        {
            return true
        }
        return false
    }

    nonisolated private static func readVisibleWindowText(
        pid: pid_t,
        maxNodes: Int,
        maxDepth: Int,
        deadlineNanoseconds: UInt64,
        maxChars: Int
    ) -> String? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, axWalkTimeout)
        var winRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &winRef) == .success,
              let winRef,
              CFGetTypeID(winRef) == AXUIElementGetTypeID()
        else { return nil }

        let root = unsafeDowncast(winRef, to: AXUIElement.self)
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var visited = 0
        var chunks: [String] = []
        var seenChunks = Set<String>()
        var totalChars = 0

        let textRoles: Set<String> = [
            "AXStaticText", "AXHeading", "AXLink", "AXTextField", "AXTextArea",
            "AXCell", "AXButton", "AXTabButton"
        ]

        while !queue.isEmpty && visited < maxNodes && totalChars < maxChars {
            if DispatchTime.now().uptimeNanoseconds >= deadlineNanoseconds { break }
            let (current, depth) = queue.removeFirst()
            visited += 1
            AXUIElementSetMessagingTimeout(current, axWalkTimeout)

            if isSecureAXElement(current) { continue }

            var roleRef: CFTypeRef?
            let role = (AXUIElementCopyAttributeValue(current, kAXRoleAttribute as CFString, &roleRef) == .success)
                ? (roleRef as? String) : nil

            if depth > 0, let role, textRoles.contains(role) {
                for attr in [kAXTitleAttribute, kAXValueAttribute, kAXDescriptionAttribute] {
                    var ref: CFTypeRef?
                    guard AXUIElementCopyAttributeValue(current, attr as CFString, &ref) == .success,
                          let raw = ref as? String
                    else { continue }
                    let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard clean.count >= 2, clean.count <= 240,
                          !DictationVocabularyExtractor.isSensitiveTextOrPath(clean),
                          seenChunks.insert(clean).inserted
                    else { continue }
                    chunks.append(clean)
                    totalChars += clean.count + 1
                    if totalChars >= maxChars { break }
                }
            }

            guard depth < maxDepth else { continue }
            var childrenRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(current, kAXChildrenAttribute as CFString, &childrenRef) == .success,
                  let children = childrenRef as? [AXUIElement]
            else { continue }
            for child in children.prefix(24) {
                queue.append((child, depth + 1))
            }
        }

        return chunks.isEmpty ? nil : chunks.joined(separator: "\n")
    }

    // MARK: - Window Screen OCR Fallback

    private static func captureActiveWindowOCR(pid: pid_t) async -> String? {
        guard let targetWindowID = frontmostWindowID(for: pid) else { return nil }
        return await Task.detached(priority: .userInitiated) { () -> String? in
            do {
                let shareable = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
                guard let scWindow = shareable.windows.first(where: { $0.windowID == targetWindowID }) else {
                    return nil
                }
                let filter = SCContentFilter(desktopIndependentWindow: scWindow)
                let config = SCStreamConfiguration()
                let rawW = max(1, Int(scWindow.frame.width))
                let rawH = max(1, Int(scWindow.frame.height))
                let maxDim = 1_280
                if rawW > maxDim || rawH > maxDim {
                    let scale = Double(maxDim) / Double(max(rawW, rawH))
                    config.width = max(1, Int(Double(rawW) * scale))
                    config.height = max(1, Int(Double(rawH) * scale))
                } else {
                    config.width = rawW
                    config.height = rawH
                }
                config.showsCursor = false

                let cgImage = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )
                return recognizeText(in: cgImage)
            } catch {
                logger.debug("Screen OCR fallback skipped: \(error.localizedDescription)")
                return nil
            }
        }.value
    }

    private nonisolated static func frontmostWindowID(for pid: pid_t) -> CGWindowID? {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let infoList = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let windowNumber = info[kCGWindowNumber as String] as? CGWindowID
            else { continue }
            if let title = info[kCGWindowName as String] as? String,
               DictationVocabularyExtractor.isSensitiveTextOrPath(title)
            {
                return nil
            }
            return windowNumber
        }
        return nil
    }

    private nonisolated static func recognizeText(in cgImage: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = true
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        guard let observations = request.results, !observations.isEmpty else { return nil }
        let lines = observations
            .sorted { $0.boundingBox.origin.y > $1.boundingBox.origin.y }
            .compactMap { $0.topCandidates(1).first?.string }
            .prefix(80)
        let joined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return joined.isEmpty ? nil : String(joined.prefix(3_000))
    }

    private static func cachedOCRResult(for key: String) -> CachedOCR? {
        ocrCacheLock.withLock { cache in
            guard let entry = cache[key],
                  Date().timeIntervalSince(entry.capturedAt) < ocrCacheTTL
            else {
                cache.removeValue(forKey: key)
                return nil
            }
            return entry
        }
    }

    private static func storeOCRCache(_ entry: CachedOCR) {
        ocrCacheLock.withLock { cache in
            if cache.count >= ocrCacheMaxEntries,
               let oldest = cache.min(by: { $0.value.capturedAt < $1.value.capturedAt })?.key
            {
                cache.removeValue(forKey: oldest)
            }
            cache[entry.key] = entry
        }
    }

    nonisolated private static func mergeTerms(_ primary: [String], _ secondary: [String], limit: Int) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for term in primary + secondary {
            let key = term.lowercased()
            guard seen.insert(key).inserted else { continue }
            out.append(term)
            if out.count >= limit { break }
        }
        return out
    }
}
