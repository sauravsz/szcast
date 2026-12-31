#!/bin/bash
set -euo pipefail

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)

if [ "${1:-}" = "" ] || [ "${1:-}" = "--ci" ] || [ "${1:-}" = "--synthetic" ]; then
    tmp_src=$(mktemp /tmp/szcast-bench.XXXXXX.swift)
    tmp_bin=$(mktemp /tmp/szcast-bench-bin.XXXXXX)
    trap 'rm -f "$tmp_src" "$tmp_bin"' EXIT
    cat > "$tmp_src" << 'SWIFT'
import Accelerate
import Foundation

@main
@MainActor
struct DictationPipelineBenchmark {
    static func main() {
        let sampleRate = 16_000
        let audio30s = (0..<(sampleRate * 30)).map { i -> Float in
            Float(0.05 * sin(2 * .pi * 240 * Double(i) / Double(sampleRate)))
        }
        let prepStart = CFAbsoluteTimeGetCurrent()
        let conditioned = DictationAudioChunks.conditionForTranscription(audio30s, whisperMode: false)
        let prepMs = (CFAbsoluteTimeGetCurrent() - prepStart) * 1000
        precondition(conditioned.count == audio30s.count, "Conditioning length mismatch")

        let mel = try! DictationMel()
        let melStart = CFAbsoluteTimeGetCurrent()
        for c in stride(from: 0, to: 16_000 * 30, by: 16_000 * 15) {
            _ = try! mel.features(conditioned[c..<min(c + 16_000 * 15, conditioned.count)])
        }
        let melMs = (CFAbsoluteTimeGetCurrent() - melStart) * 1000

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("szcast-bench-\(UUID())")
        let store = DictationDictionaryStore(
            fileURL: dir.appending(path: "words.json"),
            snippetsFileURL: dir.appending(path: "snippets.json")
        )
        defer { try? FileManager.default.removeItem(at: dir) }
        for i in 0..<80 {
            store.addWord(canonical: "Term\(i)", aliases: ["tirm\(i)"])
        }
        let rawTranscript = String(repeating: "Um, we use kubernetis and tirm12 for b-b-because at three fifteen pm, sorry I mean four pm. ", count: 25)
        let fmtStart = CFAbsoluteTimeGetCurrent()
        var formatted = ""
        for _ in 0..<10 {
            var s = DictationTextFormatter.stripHallucinations(rawTranscript)
            s = DictationTextFormatter.resolveBacktracks(s)
            s = DictationTextFormatter.collapseRepetitions(s)
            s = DictationTextFormatter.convertSpokenPunctuation(s)
            s = DictationTextFormatter.removeFillerWords(s)
            s = store.applyDictionaryAndPacks(s)
            formatted = DictationTextFormatter.format(s, context: nil)
        }
        let fmtMs = ((CFAbsoluteTimeGetCurrent() - fmtStart) * 1000) / 10.0
        precondition(!formatted.isEmpty)

        print("Synthetic Pipeline Benchmark (30s audio DSP + Mel + 80-hotword Trie + Formatter):")
        print(String(format: "  DSP Condition (30s): %.2f ms (%.4fx RTF)", prepMs, prepMs / 30_000.0))
        print(String(format: "  Mel 2x15s Chunks:    %.2f ms (%.4fx RTF)", melMs, melMs / 30_000.0))
        print(String(format: "  NLP+Hotword Avg:     %.2f ms", fmtMs))
    }
}
SWIFT
    swiftc -O -swift-version 6 -target "$(uname -m)-apple-macos26.0" \
        "$tmp_src" \
        "$repo/szcast/Features/Dictation/Model/DictationProvider.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationModel.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationSupportModel.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationLanguage.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationAudioChunks.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextFormatter.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextFormatter+Punctuation.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextFormatter+SelfRepair.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationS1Settings.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationIdleRelease.swift" \
        "$repo/szcast/Features/Dictation/Model/CustomWord.swift" \
        "$repo/szcast/Features/Dictation/Model/CustomWordsCSV.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationSnippet.swift" \
        "$repo/szcast/Features/Dictation/Model/VocabularyPack.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore+Rules.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore+Phonetic.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore+Persistence.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationWordRepository.swift" \
        "$repo/szcast/Features/Dictation/Helper/DictationTensor.swift" \
        "$repo/szcast/Features/Dictation/Helper/DictationMel.swift" \
        "$repo/szcast/Platform/AppPaths.swift" \
        -o "$tmp_bin"
    "$tmp_bin"
    exit 0
fi

if [ "${1:-}" = "--e2e" ]; then
    shift
    if (( $# < 1 || $# > 6 )); then
        printf 'Usage: %s --e2e AUDIO [HELPER_APP] [MODEL_DIRECTORY] [MODEL] [s1|none] [REF_TXT]\n' "${0##*/}" >&2
        exit 2
    fi
    audio="$1"
    helper=${2:-"/Applications/szcast.app/Contents/Helpers/szcast Dictation.app"}
    models=${3:-"$HOME/Library/Caches/com.sauravsz.szcast/Dictation"}
    model=${4:-"redux"}
    s1_arg=${5:-"none"}
    ref_txt=${6:-""}
    binary=$(mktemp /tmp/szcast-dictation-e2e.XXXXXX)
    trap 'rm -f "$binary"' EXIT
    swiftc -O -swift-version 6 -target "$(uname -m)-apple-macos26.0" \
        "$repo/Tests/dictation-e2e-benchmark.swift" \
        "$repo/szcast/Platform/ProcessExit.swift" \
        "$repo/szcast/Platform/AppPaths.swift" \
        "$repo/szcast/Platform/Compression/Zlib.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationProvider.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationModel.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextModel.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationSupportModel.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationLanguage.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationAudioChunks.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextFormatter.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextFormatter+Punctuation.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationTextFormatter+SelfRepair.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationS1Settings.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationIdleRelease.swift" \
        "$repo/szcast/Features/Dictation/Model/OffMainModelTeardown.swift" \
        "$repo/szcast/Features/Dictation/Model/CustomWord.swift" \
        "$repo/szcast/Features/Dictation/Model/CustomWordsCSV.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationSnippet.swift" \
        "$repo/szcast/Features/Dictation/Model/VocabularyPack.swift" \
        "$repo/szcast/Features/Dictation/Model/DictationVocabularyExtractor.swift" \
        "$repo/szcast/Features/Dictation/Model/TimedTranscript.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationWire.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore+Rules.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore+Phonetic.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationDictionaryStore+Persistence.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationWordRepository.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationS1Polisher.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationS1Downloader.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationLlamaServerManager.swift" \
        "$repo/szcast/Features/Dictation/Service/DictationServerIdentity.swift" \
        -o "$binary"
    "$binary" "$audio" "$helper" "$models" "$model" "$s1_arg" "$ref_txt"
    exit 0
fi

if (( $# < 1 || $# > 4 )); then
    printf 'Usage: %s [--ci | --synthetic | --e2e AUDIO [HELPER_APP] [MODEL_DIRECTORY] [MODEL] [s1|none] [REF_TXT] | AUDIO [HELPER_APP] [MODEL_DIRECTORY] [MODEL]]\n' "${0##*/}" >&2
    exit 2
fi
helper=${2:-"$repo/build/DerivedData/Build/Products/Debug/szcast Dev.app/Contents/Helpers/szcast Dev Dictation.app"}
models=${3:-"$HOME/Library/Caches/com.sauravsz.szcast.dev/Dictation"}
binary=$(mktemp /tmp/szcast-dictation-benchmark.XXXXXX)
trap 'rm -f "$binary"' EXIT
swiftc -O -swift-version 6 -target "$(uname -m)-apple-macos26.0" \
    "$repo/Tests/dictation-performance.swift" \
    "$repo/szcast/Platform/ProcessExit.swift" \
    "$repo/szcast/Features/Dictation/Model/DictationProvider.swift" \
    "$repo/szcast/Features/Dictation/Model/DictationModel.swift" \
    "$repo/szcast/Features/Dictation/Model/DictationSupportModel.swift" \
    "$repo/szcast/Features/Dictation/Model/DictationLanguage.swift" \
    "$repo/szcast/Features/Dictation/Model/TimedTranscript.swift" \
    "$repo/szcast/Features/Dictation/Service/DictationWire.swift" -o "$binary"
"$binary" "$1" "$helper" "$models" "${4:-all}"
