---
title: How szcast Compares
description: Honest comparison of szcast against Raycast, Alfred, and built-in macOS Dictation.
---

No single Mac launcher fits everyone. This page lays out where **szcast** differs from established alternatives, including the trade-offs of a free self-signed beta.

## At a Glance

| Tool | Cost & License | Strengths | Trade-offs |
| --- | --- | --- | --- |
| **szcast** | Free, AGPL-3.0 open source | Native Swift app combining launcher, offline Core ML dictation, notes, clipboard, window layouts, workflows, and Raycast extension support | Self-signed beta (requires clearing Gatekeeper once), Apple silicon + macOS 26+ only, smaller community |
| **Raycast** | Free core, paid Pro/Teams | Huge store, polished notarized app, cloud sync, mature teams support | Closed source; AI/clipboard history sync/advanced features require subscription |
| **Alfred** | Free core, paid Powerpack | Rock-solid speed, legendary Powerpack workflows, low memory footprint | Closed source; no built-in offline ASR dictation or Raycast React extensions |
| **macOS Dictation** | Built in | Zero setup, notarized by Apple, works everywhere | Limited custom dictionaries, no deterministic self-repair rules, fewer cleanup controls |

## When to Pick szcast

- You want **native Swift speed** without Electron, plus offline speech-to-text, notes, clipboard history, and Raycast extension compatibility in one free open-source app.
- You prefer keeping notes, clipboard history, and voice transcripts on your Mac with a transparent, opt-out daily usage count.

## When to Pick Another Tool

- You need **Intel Mac** or **macOS 15** support, **Homebrew** installation, or an **Apple-notarized** corporate-managed app today.
- You rely on Raycast cloud sync, team shared commands, or specific Alfred Powerpack workflows.
