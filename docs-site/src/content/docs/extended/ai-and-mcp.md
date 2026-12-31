---
title: Quick AI & Quick Actions
description: Configure AI providers, Quick AI, Quick Actions, and Notetaker model routing in szcast.
---

szcast shares one app-wide AI provider layer across **Quick AI**, **Quick Actions**, and **Notetaker** under **Settings > Dictation & AI** (`szcast://settings/dictation-ai`; legacy slugs `ai`, `dictation`, `model-library`, `quick-actions`, and `notetaker` redirect here).

AI flags, provider connections, and custom Quick Actions are excluded from settings backups so an import cannot silently enable networked providers.

## Surfaces

- **Quick AI (`szcast://command/ai-chat`):** Ephemeral in-memory palette chat with streaming Markdown, code blocks, math rendering, inline source citations, attachments, and automatic selected-text capture.
- **Ask AI About Screen Area (`szcast://command/ask-ai-about-screen-area`):** Captures text via OCR from a screen selection and drafts it into Quick AI.
- **Quick Actions:** Selected-text transformations (`Fix Grammar`, `Rewrite`, `Summarize`, `Translate`, and custom actions). Each action inherits Quick AI's selected model (`Same as Quick AI`) unless given its own model override from the configured Quick AI models.
- **Notetaker:** Uses the dedicated **Notetaker model** selected in **Dictation & AI > Quick AI** (defaults to `Same as Quick AI`) across structured notes, Catch Me Up, Ask AI, Ask All, and follow-up drafts.

## Supported Providers

- **BYOK & Local APIs:** Ollama, OpenAI, Gemini, Groq, and OpenAI-compatible Custom URLs.
- **CLI Runners:** Codex, Claude, Grok, OpenCode, Cursor, and Pi (`pi --print --mode json --no-session --no-tools --no-mcp`), configurable from **Manage All…** inside **Dictation & AI > Quick AI**.
- **On-Device:** Apple Intelligence and downloaded local GGUF text models (for Dictation cleanup in **Model Library > Text Models**).

Quick AI defaults reasoning effort to `none` internally without showing a reasoning picker; models that reject `"none"` omit the field automatically.
