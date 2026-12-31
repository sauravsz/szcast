#!/bin/bash
# Synthetic text only. No installed app, audio, clipboard, AX, provider or workspace scan.
set -euo pipefail
cd "$(dirname "$0")/.."
D=szcast/Features/Dictation
sources=(
    "$D"/Model/{CustomWord,CustomWordsCSV,DictationSnippet,VocabularyPack,DictationVocabularyExtractor}.swift
    "$D"/Model/{DictationTextFormatter,DictationTextFormatter+Punctuation,DictationTextFormatter+SelfRepair,DictationS1Settings,DictationIdleRelease,DictationModel}.swift
    "$D"/Service/{DictationDictionaryStore,DictationDictionaryStore+Rules,DictationDictionaryStore+Phonetic,DictationDictionaryStore+Persistence,DictationWordRepository}.swift
)
case "${1:-}" in
    --sources) printf '%s\n' "${sources[@]}"; exit 0 ;;
    batch1|batch2|current) mode=$1 ;;
    *) echo 'Usage: bash Scripts/benchmark-correction.sh {batch1|batch2|current}' >&2; exit 2 ;;
esac
mkdir -p build/latency
scratch=$(mktemp -d build/latency/correction.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
flags=(-O -whole-module-optimization -swift-version 6)
if [[ $mode != current ]]; then
    if [[ $mode == batch1 ]]; then
        revision=3999d501
        flags+=(-D BATCH_ONE)
    else
        revision=659ff149
        flags+=(-D BATCH_TWO)
    fi
    for i in "${!sources[@]}"; do
        path=${sources[$i]}
        if ! git diff --quiet "$revision" -- "$path"; then
            git show "$revision:$path" > "$scratch/${path##*/}"
            sources[$i]="$scratch/${path##*/}"
        fi
    done
fi
swiftc "${flags[@]}" "${sources[@]}" Tests/DictationAccuracyCases.swift Tests/dictation-correction-performance.swift \
    -o "$scratch/correction"
(cd "$scratch" && ./correction)
