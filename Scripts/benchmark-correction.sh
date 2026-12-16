#!/bin/bash
# Synthetic text only. No installed app, audio, clipboard, AX, provider or workspace scan.
set -euo pipefail
cd "$(dirname "$0")/.."
D=szcast/Features/Dictation
sources=(
    "$D"/Model/{CustomWord,CustomWordsCSV,DictationSnippet,VocabularyPack,DictationVocabularyExtractor}.swift
    "$D"/Model/{DictationTextFormatter,DictationS1Settings,DictationIdleRelease,DictationModel}.swift
    "$D"/Model/{DictationBengaliMode,DictationHindiMode,AvroPhoneticConverter,HinglishPhoneticConverter}.swift
    "$D"/Service/{DictationDictionaryStore,DictationWordRepository}.swift
)
case "${1:-}" in
    --sources) printf '%s\n' "${sources[@]}"; exit 0 ;;
    batch1|current) mode=$1 ;;
    *) echo 'Usage: bash Scripts/benchmark-correction.sh {batch1|current}' >&2; exit 2 ;;
esac
mkdir -p build/latency
scratch=$(mktemp -d build/latency/correction.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
flags=(-O -whole-module-optimization -swift-version 6)
if [[ $mode == batch1 ]]; then
    flags+=(-D BATCH_ONE)
    for i in "${!sources[@]}"; do
        path=${sources[$i]}
        if ! git diff --quiet 3999d501 -- "$path"; then
            git show "3999d501:$path" > "$scratch/${path##*/}"
            sources[$i]="$scratch/${path##*/}"
        fi
    done
fi
swiftc "${flags[@]}" "${sources[@]}" Tests/dictation-correction-performance.swift -o "$scratch/correction"
(cd "$scratch" && ./correction)
