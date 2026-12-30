---
title: Privacy & Usage Count
description: Plain-language breakdown of what stays on your Mac and what the optional daily usage count sends.
---

szcast stores your notes, clipboard history, snippets, voice recordings, word dictionary, search rankings, and meeting transcripts locally inside your macOS user folder (`~/Library/Application Support/com.sauravsz.szcast/`). There is no szcast cloud account.

## Daily Usage Count (Optional)

Daily usage counting is **on by default** and can be turned off anytime in **Settings > General > Share daily usage count**.

When enabled in the release app (`com.sauravsz.szcast`):

- **When it runs:** Only on active use (opening the launcher, palette, or Settings). Background login launches do not send anything. Dev and Beta builds never send pings.
- **Delay & frequency:** The first active day waits 5 minutes before sending. It sends at most once per UTC day. If a ping fails, it retries up to 3 times with backoff and stops if the UTC day changes.
- **What turning it off does:** Cancels any pending ping immediately and deletes the stored random installation ID and retry timer from your Mac. Restoring a backup or syncing `settings.json` will never re-enable it after you turn it off.

### Exact Payload

```json
{
  "installation": "<random UUIDv4>",
  "version": "2.0.5"
}
```

The request is sent with an ephemeral `URLSession` (no cookies, no cache, no redirects, 10-second timeout) to `https://szcast.vercel.app/api/usage`.

- `installation` is hashed with SHA-256 on the server solely to update a 4,096-byte HyperLogLog sketch, then discarded. Neither the raw ID nor its hash is saved.
- `version` is format-checked and not stored.
- szcast code does not read, log, or store IP addresses. Standard HTTPS routing means Vercel's edge network briefly sees the connecting IP to deliver the request.
- The public endpoint (`https://szcast.vercel.app/api/active-installations`) returns only aggregate counts: `{ date, today, last7, last30, allTime }`.

## External Connections You Choose

szcast makes other network requests only when you use a feature that needs them:

- **AI & cloud transcription:** Only if you configure an API key or endpoint (OpenAI, Gemini, Groq, Ollama, Deepgram, or a custom provider).
- **Currency & crypto conversion:** Fetches rates directly from the public CC0 `exchange-api` CDN (`latest.currency-api.pages.dev` with `cdn.jsdelivr.net` fallback).
- **Model & update downloads:** Downloads local speech or cleanup models and checks GitHub Releases when enabled.
- **Bitwarden / Vaultwarden:** Connects only to the server URL you enter.

## Autofill & Sensitive Fields

Autofill (`⌘⇧L`) needs Accessibility access and never submits forms automatically. If a login includes a one-time code, szcast copies it locally, skips clipboard history, and clears it after 30 seconds or when szcast quits. Password fields and sensitive apps are excluded from dictation context scanners and screen OCR.

## Source & License

szcast is licensed under **GNU AGPL-3.0**. You can inspect the exact usage code in [`UsageCounter.swift`](https://github.com/sauravsz/szcast/blob/main/szcast/Features/UsageCount/Service/UsageCounter.swift) and [`lib/usage.mjs`](https://github.com/sauravsz/szcast/blob/main/lib/usage.mjs).
