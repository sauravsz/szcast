#!/bin/bash
# A standalone Swift harness. No app launch, recording, personal index or network access.
set -euo pipefail
cd "$(dirname "$0")/.."
L=szcast/Features/Launcher/Model
F=szcast/Features/FileSearch
D=szcast/Features/Dictation
sources=(
    "$L"/{SearchRelevance,ScriptRomanization,LauncherMatch,EntryNaming,LauncherOrder,LauncherRankingStore}.swift
    "$F"/Model/*.swift "$F"/Service/{FileIndex,FileIndexSnapshot,FileIndexCrawler,FileSearchSession}.swift
    szcast/Features/Learning/Model/*.swift szcast/Features/Learning/Service/BehaviorLearningStore.swift
    szcast/Platform/AppPaths.swift
    "$D"/Model/{CustomWord,CustomWordsCSV,DictationSnippet,VocabularyPack,DictationVocabularyExtractor}.swift
    "$D"/Service/{DictationDictionaryStore,DictationDictionaryStore+Rules,DictationDictionaryStore+Phonetic,DictationDictionaryStore+Persistence,DictationWordRepository}.swift
)
case "${1:-}" in
    --sources) printf '%s\n' "${sources[@]}"; exit 0 ;;
    current|baseline|phase1) mode=$1 ;;
    *) echo "Usage: bash Scripts/benchmark-latency.sh {current|baseline|phase1}" >&2; exit 2 ;;
esac

mkdir -p build/latency
scratch=$(mktemp -d build/latency/compile.XXXXXXXX)
trap 'rm -rf "$scratch"' EXIT
flags=(-O -whole-module-optimization -swift-version 6)
if [[ $mode != current ]]; then
    # Compile the old implementations with this same harness, never checking out over the worktree.
    if [[ $mode == baseline ]]; then
        revision=f4b9e0eb
        flags+=(-D PRE_RELIABILITY)
    else
        revision=140df8c5
        flags+=(-D PHASE_ONE)
    fi
    for i in "${!sources[@]}"; do
        path=${sources[$i]}
        if ! git diff --quiet "$revision" -- "$path"; then
            git show "$revision:$path" > "$scratch/${path##*/}"
            sources[$i]="$scratch/${path##*/}"
        fi
    done
else
    sources+=(Tests/LauncherOrderReference.swift)
fi
swiftc "${flags[@]}" "${sources[@]}" Tests/latency-performance.swift -o "$scratch/latency"
"$scratch/latency" "${@:2}"
