import AppKit

extension DictationCoordinator {
    func postPasteLearningTask(
        pastedText: String,
        baselineText: String,
        target: InjectionTarget?,
        settings: AppSettings,
        isSecureInput: @escaping @MainActor () -> Bool
    ) -> Task<Void, Never>? {
        let pastedClean = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pastedClean.isEmpty, baselineText.count <= 8_000 else { return nil }
        let appBundleID = target?.externalApp?.bundleIdentifier
        let appName = target?.externalApp?.localizedName
        guard !DictationInsertionContext.isEventOnlyTarget(appBundleID),
              !DictationVocabularyExtractor.isSensitiveApp(bundleID: appBundleID, appName: appName)
        else { return nil }
        return Task { @MainActor [weak self] in
            let activeBaseline = baselineText
            var expectedSegment = pastedClean

            for delaySeconds in [3, 5] {
                try? await Task.sleep(for: .seconds(delaySeconds))
                guard let self, !Task.isCancelled, !isSecureInput() else { return }
                guard let updatedText = DictationInsertionContext.readFieldText(in: target),
                      updatedText != activeBaseline,
                      updatedText.count + 4 >= activeBaseline.count
                else { continue }

                let editedSegment = Self.extractInsertedSegment(baseline: activeBaseline, updated: updatedText)
                let expectedWords = expectedSegment.split(whereSeparator: \.isWhitespace).count
                let editedWords = editedSegment.split(whereSeparator: \.isWhitespace).count
                guard !editedSegment.isEmpty,
                      editedSegment != expectedSegment,
                      editedWords <= max(expectedWords * 2 + 2, expectedWords + 4),
                      editedSegment.count <= max(expectedSegment.count * 2 + 12, expectedSegment.count + 24)
                else { continue }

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
