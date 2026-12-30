#!/bin/bash
set -euo pipefail

# Generate strictly synthetic 16 kHz mono WAV fixtures from Tests/DictationFixtures/manifest.json.
# Output defaults to build/dictation-fixtures so no large binary audio blobs pollute git.

repo=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
manifest="$repo/Tests/DictationFixtures/manifest.json"
out_dir="${1:-$repo/build/dictation-fixtures}"
voice="${SZCAST_FIXTURE_VOICE:-Samantha}"

mkdir -p "$out_dir"

python3 - "$manifest" "$out_dir" "$voice" <<'PY'
import json
import os
import subprocess
import sys
import tempfile
import wave

manifest_path, out_dir, voice = sys.argv[1], sys.argv[2], sys.argv[3]
with open(manifest_path, "r", encoding="utf-8") as f:
    manifest = json.load(f)

sample_rate = manifest.get("sampleRate", 16000)

def synth_wav(text: str, dest: str, rate_wpm: int = 170) -> None:
    with tempfile.NamedTemporaryFile(suffix=".aiff", delete=False) as tmp:
        aiff_path = tmp.name
    try:
        subprocess.run(["say", "-v", voice, "-r", str(rate_wpm), "-o", aiff_path, text], check=True)
        subprocess.run(
            ["afconvert", "-f", "WAVE", "-d", f"LEI16@{sample_rate}", "-c", "1", aiff_path, dest],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    finally:
        if os.path.exists(aiff_path):
            os.remove(aiff_path)

def read_pcm(path: str) -> bytes:
    with wave.open(path, "rb") as w:
        assert w.getnchannels() == 1 and w.getsampwidth() == 2 and w.getframerate() == sample_rate
        return w.readframes(w.getnframes())

def write_pcm(path: str, pcm: bytes) -> None:
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(sample_rate)
        w.writeframes(pcm)

def silence(ms: int) -> bytes:
    return b"\x00\x00" * int(sample_rate * (ms / 1000.0))

for case in manifest["cases"]:
    case_id = case["id"]
    wav_path = os.path.join(out_dir, f"{case_id}.wav")
    txt_path = os.path.join(out_dir, f"{case_id}.txt")
    segments = case.get("segments")
    pauses = case.get("pauseMs") or []
    lead_ms = case.get("leadingSilenceMs", 250)
    tail_ms = case.get("trailingSilenceMs", 250)

    chunks = [silence(lead_ms)]
    if segments:
        with tempfile.TemporaryDirectory() as td:
            for idx, seg in enumerate(segments):
                seg_wav = os.path.join(td, f"seg_{idx}.wav")
                synth_wav(seg, seg_wav)
                chunks.append(read_pcm(seg_wav))
                if idx < len(pauses):
                    chunks.append(silence(pauses[idx]))
    else:
        with tempfile.TemporaryDirectory() as td:
            seg_wav = os.path.join(td, "full.wav")
            synth_wav(case["text"], seg_wav)
            chunks.append(read_pcm(seg_wav))
    chunks.append(silence(tail_ms))
    write_pcm(wav_path, b"".join(chunks))
    with open(txt_path, "w", encoding="utf-8") as f:
        f.write(case["text"] + "\n")
    dur = len(b"".join(chunks)) / 2.0 / sample_rate
    print(f"generated {case_id}.wav ({dur:.2f}s)")
PY
