import AppKit
@preconcurrency import ApplicationServices

extension DictationCoordinator {
    func postPasteLearningTask(
        pastedText: String,
        baselineText: String,
        target: InjectionTarget?,
        baselineElement: AXUIElement? = nil,
        settings: AppSettings,
        isSecureInput: @escaping @MainActor () -> Bool,
        pollDelays: [Duration] = [.seconds(3), .seconds(5), .seconds(7), .seconds(10)]
    ) -> Task<Void, Never>? {
        let pastedClean = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pastedClean.isEmpty, baselineText.count <= 16_000 else { return nil }
        let appBundleID = target?.externalApp?.bundleIdentifier
        let appName = target?.externalApp?.localizedName
        guard DictationInsertionContext.supportsPostPasteRead(appBundleID),
              !DictationVocabularyExtractor.isSensitiveApp(bundleID: appBundleID, appName: appName)
        else { return nil }
        return Task { @MainActor [weak self] in
            let activeBaseline = baselineText
            var expectedSegment = pastedClean
            // Require two matching polls so mid-typing partials are not committed.
            var pendingEditedSegment: String?
            let maxShrink = min(pastedClean.count, 32)

            for delay in pollDelays {
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled, !isSecureInput() else { return }
                if let app = target?.externalApp {
                    guard !app.isTerminated else { return }
                    guard app.isActive else { continue }
                    if let baselineElement {
                        guard let currentElement = DictationInsertionContext.focusedElement(in: app),
                              CFEqual(currentElement, baselineElement)
                        else { return }
                    }
                }
                guard let updatedText = DictationInsertionContext.readFieldText(in: target),
                      updatedText != activeBaseline,
                      updatedText.count + maxShrink >= activeBaseline.count
                else {
                    pendingEditedSegment = nil
                    continue
                }

                let editedSegment = Self.extractInsertedSegment(baseline: activeBaseline, updated: updatedText)
                let expectedWords = expectedSegment.split(whereSeparator: \.isWhitespace).count
                let editedWords = editedSegment.split(whereSeparator: \.isWhitespace).count
                guard !editedSegment.isEmpty,
                      editedSegment != expectedSegment,
                      editedWords <= max(expectedWords * 2 + 2, expectedWords + 4),
                      editedSegment.count <= max(expectedSegment.count * 2 + 12, expectedSegment.count + 24)
                else {
                    pendingEditedSegment = nil
                    continue
                }

                guard editedSegment == pendingEditedSegment else {
                    pendingEditedSegment = editedSegment
                    continue
                }
                pendingEditedSegment = nil

                patternStore.ingestPostPasteEdit(
                    pasted: expectedSegment,
                    edited: editedSegment,
                    appBundleID: appBundleID,
                    appName: appName
                )

                if settings.dictationAutoLearnDictionary {
                    let pairs = DictationDictionaryStore.detectEditedWordPairs(
                        original: expectedSegment,
                        edited: editedSegment
                    )
                    if !pairs.isEmpty {
                        dictionaryStore.selfLearningEnabled = true
                        for pair in pairs {
                            guard !dictionaryStore.isBlockedPair(
                                heard: pair.original,
                                canonical: pair.corrected
                            ) else { continue }
                            dictionaryStore.learnCorrection(original: pair.original, corrected: pair.corrected)
                            if settings.dictationEnabled, settings.dictationMacWordRepoEnabled {
                                wordRepository.learnCorrection(
                                    original: pair.original,
                                    corrected: pair.corrected,
                                    bundleID: appBundleID
                                )
                            }
                        }
                    }
                }
                expectedSegment = editedSegment
            }
        }
    }

    /// Isolates the newly inserted or manually edited span between pre-paste and post-edit field text.
    static func extractInsertedSegment(baseline: String, updated: String) -> String {
        let baseWords = baseline.split(whereSeparator: \.isWhitespace).map(String.init)
        let updatedWords = updated.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !baseWords.isEmpty else {
            return updated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var prefix = 0
        let maxPrefix = min(baseWords.count, updatedWords.count)
        while prefix < maxPrefix, baseWords[prefix] == updatedWords[prefix] {
            prefix += 1
        }
        var suffix = 0
        let remainingBase = baseWords.count - prefix
        let remainingUpdated = updatedWords.count - prefix
        let maxSuffix = min(remainingBase, remainingUpdated)
        while suffix < maxSuffix,
              baseWords[baseWords.count - 1 - suffix] == updatedWords[updatedWords.count - 1 - suffix] {
            suffix += 1
        }
        let end = updatedWords.count - suffix
        guard prefix <= end else { return "" }
        return updatedWords[prefix..<end].joined(separator: " ")
    }
}
