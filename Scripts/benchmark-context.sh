#!/bin/bash
# Synthetic context index, scanner, ranking, and correction benchmark.
# No installed app launch, personal workspace scan, Application Support access, or network calls.
set -euo pipefail
cd "$(dirname "$0")/.."

D=szcast/Features/Dictation
sources=(
    "$D"/Model/{CustomWord,CustomWordsCSV,DictationSnippet,VocabularyPack,DictationVocabularyExtractor}.swift
    "$D"/Model/{DictationTextFormatter,DictationTextFormatter+Punctuation,DictationTextFormatter+SelfRepair,DictationS1Settings,DictationIdleRelease,DictationModel}.swift
    "$D"/Model/{DictationSourcePolicy,DictationContextRanking,DictationContextGate}.swift
    "$D"/Service/{DictationContextIndex,DictationContextLookup,DictationSourceScanner}.swift
    "$D"/Service/{DictationDictionaryStore,DictationDictionaryStore+Rules,DictationDictionaryStore+Phonetic,DictationDictionaryStore+Persistence,DictationWordRepository}.swift
    Tests/DictationAccuracyCases.swift
)

case "${1:-}" in
    --sources) printf '%s\n' "${sources[@]}"; exit 0 ;;
    current) mode=$1 ;;
    *) echo "Usage: bash Scripts/benchmark-context.sh {--sources|current}" >&2; exit 2 ;;
esac

mkdir -p build/context
scratch=$(mktemp -d build/context/compile.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
flags=(-O -whole-module-optimization -swift-version 6)

swiftc "${flags[@]}" "${sources[@]}" Tests/dictation-context-performance.swift -o "$scratch/context"
"$scratch/context" "${@:2}"
