---
title: Dictation Overview
description: Local Apple silicon speech-to-text with contiguous audio capture, hands-free pill controls, and audio rescue.
---

Dictation turns speech into clean text in whatever app you have focused, running offline on Apple silicon through Core ML and Accelerate. No audio leaves your Mac unless you explicitly select a cloud speech provider (Groq or Deepgram).

## How to Trigger Dictation

- **Hold to talk (default):** Hold your dictation modifier key (such as <kbd>Fn</kbd>) and speak. Release to stop and paste.
- **Hands-free lock:** Double-tap the modifier key to keep recording without holding it down. The floating pill expands cleanly (`84 -> 116 pt` compact, `192 -> 248 pt` standard) with mute, finish, and cancel controls. Tap the key once or press <kbd>Return</kbd> to finish.
- **Cancel:** Press <kbd>Esc</kbd> or click `×`. Cancelling stays silent. If you cancel a longer recording (2.5 seconds or more) or cancel while capture is finishing, szcast rescues the audio into **Dictation History** instead of silently dropping it.
- **In-app composer mic:** Click the microphone button inside AI Chat to toggle dictation directly into that draft.

## Continuous Capture Without Mid-Sentence Splits

- Local dictation keeps your utterance inside **one contiguous audio buffer up to 120 seconds**, and `ParakeetRecognizer` carries decoder state across its internal 15-second windows. Pausing 2, 4, or 8 seconds mid-sentence to think will not split sentences or duplicate words.
- When optional Silero VAD weights are installed, szcast trims only outer leading and trailing silence (rescuing soft onset and trailing words). Mid-sentence pauses never cut speech or reset the decoder.
- All microphone processing (80 Hz high-pass filter, de-clicking, stationary noise attenuation, active-speech RMS leveling, and soft peak limiting) runs locally before recognition.

## Local Speech Models

Download models on demand in **Settings > Dictation** or **Model Library**:

| Model | Best for | Notes |
| --- | --- | --- |
| **Parakeet Redux** | 8 GB Macs (default below 16 GB) | Fast local transcription on Apple silicon CPU/GPU |
| **Parakeet Ultra** | 16 GB+ Macs | Higher accuracy using CPU and Neural Engine |
| **Parakeet CTC 110M** | Low-memory fallback | Lightweight English model |
| **Qwen 0.6B** | Multilingual hint support | Exposes explicit language hints (`Auto` detects automatically) |

Models run inside an isolated helper process (`szcast Dictation`). Idle release defaults to **5 minutes** on Macs with 9 GB RAM or less and **15 minutes** on higher-memory Macs. Choosing **Never** persists across launches.

## Fast Paste Delivery & Fallback

When your target app is already active, szcast skips the redundant activation wait and posts directly using a temporary clipboard lease that restores your previous clipboard if nothing else wrote to it. If Accessibility is turned off or the target app blocks synthetic paste, szcast opens a fallback HUD card so your transcript is never lost.

## Next

Read [Cleanup Modes & Dictionary](/dictation/cleanup-and-dictionary/) to configure rules-first self-repairs, local S1-mini polish, and the built-in Everyday English dictionary.
