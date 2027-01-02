#!/usr/bin/env python3
"""Benchmark Groq dictation polish models on matched transcripts (stdlib only).

Reads GROQ_API_KEY from the environment and never prints or writes the key.
Matches GroqPolishService.swift request parameters and AIConnection reasoning_effort rules.

Usage:
  GROQ_API_KEY=... python3 Scripts/benchmark-groq-polish.py
  GROQ_API_KEY=... python3 Scripts/benchmark-groq-polish.py \\
    --models openai/gpt-oss-120b,openai/gpt-oss-20b,llama-3.1-8b-instant \\
    --runs 3 --out build/dictation-fixtures/groq-benchmark.jsonl
  python3 Scripts/benchmark-groq-polish.py --dry-run
"""

from __future__ import annotations

import argparse
import json
import math
import os
import statistics
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ENDPOINT = "https://api.groq.com/openai/v1/chat/completions"
DEFAULT_MODELS = [
    "openai/gpt-oss-120b",
    "openai/gpt-oss-20b",
    "qwen/qwen3.8-27b",
]
DEFAULT_FIXTURES = [
    "short_clean",
    "self_repair",
    "stutter_and_filler",
    "code_identifiers",
    "numbers_prices_times",
    "mail_medium_prose",
    "negative_control_mentions",
]
SYSTEM_PROMPT = (
    "You are a speech transcript cleaner. Fix punctuation, capitalization, grammar, "
    "and minor transcription errors without changing meaning or adding commentary. "
    "Remove filler words and preserve technical identifiers, numbers, and names. "
    "Output ONLY the cleaned transcript text."
)


def reasoning_effort(model: str) -> str | None:
    lower = model.lower()
    if lower.startswith("openai/gpt-oss"):
        return "low"
    if lower.startswith("qwen/qwen3"):
        return "none"
    return None


def percentile(values: list[float], p: float) -> float:
    if not values:
        return 0.0
    ordered = sorted(values)
    idx = min(len(ordered) - 1, max(0, math.ceil(p / 100.0 * len(ordered)) - 1))
    return ordered[idx]


def load_cases(fixtures_dir: Path, names: list[str], jsonl_path: Path | None) -> list[tuple[str, str]]:
    cases: list[tuple[str, str]] = []
    if jsonl_path:
        seen: set[str] = set()
        for line in jsonl_path.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            if row.get("run") != "warm":
                continue
            name = Path(row["audioFile"]).stem
            if name in seen or (names and name not in names):
                continue
            text = (row.get("rulesText") or row.get("rawText") or "").strip()
            if text:
                seen.add(name)
                cases.append((name, text))
        return cases

    for name in names:
        path = fixtures_dir / f"{name}.txt"
        if path.is_file():
            text = path.read_text(encoding="utf-8").strip()
            if text:
                cases.append((name, text))
    return cases


def build_payload(model: str, transcript: str) -> dict:
    words = len(transcript.split())
    cap = max(1024, min(4096, words * 4 + 512))
    payload: dict = {
        "model": model,
        "messages": [
            {"role": "system", "content": SYSTEM_PROMPT},
            {"role": "user", "content": f"Context: general\nTranscript:\n{transcript}"},
        ],
        "temperature": 0.0,
        "max_tokens": cap,
        "stream": False,
    }
    effort = reasoning_effort(model)
    if effort is not None:
        payload["reasoning_effort"] = effort
    return payload


def call_groq(api_key: str, payload: dict, timeout_sec: float) -> tuple[int, float, dict | None, str | None]:
    body = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(
        ENDPOINT,
        data=body,
        method="POST",
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "User-Agent": "szcast-groq-benchmark/1.0",
        },
    )
    started = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=timeout_sec) as resp:
            raw = resp.read()
            ms = (time.perf_counter() - started) * 1000.0
            return resp.status, ms, json.loads(raw.decode("utf-8")), None
    except urllib.error.HTTPError as err:
        ms = (time.perf_counter() - started) * 1000.0
        detail = err.read().decode("utf-8", errors="replace")[:200]
        return err.code, ms, None, detail
    except Exception as err:  # noqa: BLE001
        ms = (time.perf_counter() - started) * 1000.0
        return 0, ms, None, str(err)[:200]


def main() -> int:
    parser = argparse.ArgumentParser(description="Benchmark Groq polish models on matched fixtures.")
    parser.add_argument("--models", default=",".join(DEFAULT_MODELS), help="Comma-separated model IDs")
    parser.add_argument("--fixtures-dir", default="build/dictation-fixtures")
    parser.add_argument("--fixtures", default=",".join(DEFAULT_FIXTURES))
    parser.add_argument("--jsonl", default="", help="Optional JSONL to read warm rulesText from")
    parser.add_argument("--runs", type=int, default=3, help="Measured passes per fixture per model")
    parser.add_argument("--timeout", type=float, default=15.0)
    parser.add_argument("--out", default="", help="Optional JSONL output path")
    parser.add_argument("--dry-run", action="store_true", help="Print plan and payload check without network")
    args = parser.parse_args()

    models = [m.strip() for m in args.models.split(",") if m.strip()]
    names = [n.strip() for n in args.fixtures.split(",") if n.strip()]
    jsonl_path = Path(args.jsonl) if args.jsonl else None
    cases = load_cases(Path(args.fixtures_dir), names, jsonl_path)
    if not cases:
        print("No fixture transcripts found.", file=sys.stderr)
        return 2

    if args.dry_run:
        print(f"DRY RUN: {len(cases)} fixtures x {len(models)} models x {args.runs} runs")
        for m in models:
            p = build_payload(m, cases[0][1])
            print(f"  model={m} reasoning_effort={p.get('reasoning_effort', '<omitted>')} max_tokens={p['max_tokens']}")
        return 0

    api_key = os.environ.get("GROQ_API_KEY", "").strip()
    if not api_key:
        print("GROQ_API_KEY is not set in environment. Pass it via GROQ_API_KEY=... or use --dry-run.", file=sys.stderr)
        return 2

    records: list[dict] = []
    for model in models:
        latencies: list[float] = []
        errors = 0
        prompt_tokens: list[int] = []
        completion_tokens: list[int] = []
        for run_idx in range(1, args.runs + 1):
            for name, text in cases:
                payload = build_payload(model, text)
                status, ms, data, err = call_groq(api_key, payload, args.timeout)
                output = ""
                usage = {}
                if data and 200 <= status <= 299:
                    choices = data.get("choices") or []
                    if choices:
                        output = ((choices[0].get("message") or {}).get("content") or "").strip()
                    usage = data.get("usage") or {}
                    latencies.append(ms)
                    if "prompt_tokens" in usage:
                        prompt_tokens.append(int(usage["prompt_tokens"]))
                    if "completion_tokens" in usage:
                        completion_tokens.append(int(usage["completion_tokens"]))
                else:
                    errors += 1
                rec = {
                    "model": model,
                    "reasoningEffort": payload.get("reasoning_effort"),
                    "fixture": name,
                    "run": run_idx,
                    "status": status,
                    "latencyMs": round(ms, 2),
                    "promptTokens": usage.get("prompt_tokens"),
                    "completionTokens": usage.get("completion_tokens"),
                    "input": text,
                    "output": output,
                    "error": err,
                }
                records.append(rec)

        p50 = percentile(latencies, 50)
        p95 = percentile(latencies, 95)
        avg_p = statistics.mean(prompt_tokens) if prompt_tokens else 0.0
        avg_c = statistics.mean(completion_tokens) if completion_tokens else 0.0
        print(
            f"{model:24} ok={len(latencies):2d} err={errors:2d} "
            f"p50={p50:7.1f}ms p95={p95:7.1f}ms "
            f"tok={avg_p:.0f}/{avg_c:.0f}"
        )

    if args.out:
        out_path = Path(args.out)
        out_path.parent.mkdir(parents=True, exist_ok=True)
        with out_path.open("w", encoding="utf-8") as fh:
            for rec in records:
                fh.write(json.dumps(rec, ensure_ascii=False) + "\n")
        print(f"Wrote {len(records)} records to {out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
