---
title: AI Chat, Quick Actions & MCP
description: Configure AI providers, Quick AI, AI Chat, Quick Actions, reasoning defaults, and Model Context Protocol (MCP) tool servers in szcast.
---

szcast shares one app-wide AI provider layer across **Quick AI**, the **AI Chat** window, and **Quick Actions**. Chat and MCP both ship enabled by default (`aiEnabled` and `mcpEnabled`), and you can disable either anytime in **Settings > AI** (`szcast://settings/ai`) without deleting saved history or Keychain items.

AI flags, provider connections, presets, custom Quick Actions, and MCP server lists are excluded from settings backups so an import cannot silently enable networked providers or executable tools.

## Chat Surfaces

- **Quick AI (`szcast://command/ai-chat`):** Palette-native chat. Press `Tab` from root search to ask your typed query directly, or assign a global shortcut in **Settings > AI**. Press `⌘P` to switch models, `⌘.` to stop streaming, `⌘Y` for Chat History, and `⌘J` to move the live conversation into the window.
- **AI Chat (`szcast://command/ai-chat-window`):** Standalone window with a conversation sidebar, Find in Chat (`⌘F`), selectable Markdown transcript, code blocks, tables, math rendering, inline source citations, and suggested reply chips. Open a saved thread via `szcast://chat/<uuid>` or draft a new one via `szcast://chat?input=...&prompt=...&assistant=...&model=...&files=...&workdir=...`.

Conversations live in one surface at a time, and switching threads never cancels an active reply. Saved chats are stored locally in `ai-chats.sqlite3`.

### Chat Defaults

| Setting | Default | Notes |
| --- | --- | --- |
| Opens to | Recent Conversation | Starts fresh if idle past 5 minutes |
| Response length | Concise | Adjustable between concise, balanced, and detailed |
| Suggested replies | On | Renders follow-up chips on supported routes (not Apple Intelligence) |
| Expand thinking | Off | Folds reasoning blocks under "Thought for Ns" until toggled |
| Keep conversations | Forever | Pruning skips pinned chats and only runs while AI is enabled |
| Tool call rounds | 25 | Options: 10, 25, 50, 100, or Unlimited |
| Agent memory | Off | Optional per-working-directory Markdown memory |

## Providers & Credentials

You can mix three route types inside one picker (`Settings > AI > Providers`):

1. **Apple Intelligence (on-device):** Requires no key and sends no network traffic. Text-only, no web search, no tools, no standing system prompt, and no chat presets. If Apple Intelligence is unavailable on a Mac, szcast reports the reason instead of silently switching you to a billed API.
2. **Installed CLI tools:** Codex (`codex app-server`), Claude (`claude -p`), Grok (`grok --prompt-file`), OpenCode 2 (`opencode run --standalone`), and Cursor (`agent -p --mode ask`). Each provider stays off individually until enabled and reuses the tool's own login.
3. **API connections:** OpenAI API (Responses endpoint on `api.openai.com`), Anthropic Claude (Messages API), Google Gemini (OpenAI-compatible endpoint), OpenRouter, and custom OpenAI-compatible gateways.

All API keys and custom request headers live solely in the macOS login Keychain. Remote endpoints require HTTPS; plain HTTP is permitted only on `localhost`, `127.0.0.1`, and `::1`. Retargeting a connection's provider or base URL clears its trust binding and asks for a fresh key. Every HTTP request uses an ephemeral `URLSession` with no disk cache.

## Reasoning Defaults

In chat, reasoning effort is selectable per route and model where the provider catalog or connection editor declares supported levels. Picking `Default` omits the field and leaves the decision to the provider; picking `None` on a gateway disables thinking where supported.

For single-turn dictation cleanup and polish (`AIConnection.cleanupReasoningEffort`), szcast automatically chooses the lowest-latency safe setting:

| Provider / model family | Sent `reasoning_effort` | Reason |
| --- | --- | --- |
| Groq `qwen/qwen3*` | `"none"` | Disables thinking cleanly |
| Groq `openai/gpt-oss*` | `"low"` | Groq rejects `"none"` on `gpt-oss` with HTTP 400 |
| Ollama `qwen3`, `deepseek-r1`, `qwq` | `"none"` | Disables thinking for known thinking families |
| OpenRouter models advertising `none` | `"none"` | Checked against catalog metadata (or known OpenAI/Qwen3 models) |
| OpenAI Responses models supporting `none` | `"none"` | Leaves mandatory-reasoning models unset |
| Anthropic, Gemini, non-reasoning models | Omitted | Keeps provider requests valid without unsupported parameters |

See [Cleanup Modes & Dictionary](/dictation/cleanup-and-dictionary/) for dictation-specific cleanup controls.

## Quick Actions

Quick Actions run text transformations on whatever is selected in the frontmost app (or directly inside szcast's floating Notes editor without needing Accessibility). The feature defaults on (`quickActionsEnabled`) and is configured in **Settings > Quick Actions** (`szcast://settings/quick-actions`).

External apps require macOS Accessibility permission. szcast reads `kAXSelectedTextAttribute` first (setting `AXManualAccessibility` for Chromium/Electron apps) and falls back to a guarded clipboard borrow only if Accessibility returns nothing.

### Built-In & Custom Actions

19 built-in actions ship out of the box:

- **Editing & Tone:** Fix Grammar, Improve Writing, Make Shorter, Make Longer, Simplify, Change Tone, Tone: Professional, Tone: Casual, Tone: Direct & Concise, Tone: Academic, Tone: Diplomatic
- **Understanding & Replies:** Summarize, Explain, Find Action Points, Convert to TypeScript, Slack Reply, Email Reply, Summarize YouTube Video
- **On-device Translation:** Translate uses Apple's Translation framework across 47 supported languages on macOS 26 without calling an LLM

Only **Fix Grammar** replaces selected text directly by default. **Summarize** always opens the floating preview panel so you never overwrite a document with a summary by mistake. Other AI actions can be toggled between **Preview** and **Replace** per row, and each model-backed action can override the shared Quick Actions model and instructions.

Custom Quick Actions let you save a name, SF Symbol, prompt, preview/replace mode, alias, and global shortcut. Custom instructions are stored locally in Application Support and excluded from backups.

## MCP Server Integration

szcast connects [Model Context Protocol](https://modelcontextprotocol.io) servers under **Settings > AI > MCP Servers** so chat models can call external tools.

- **Transports:** Remote HTTP endpoints (Bearer header or OAuth 2.0 with PKCE S256 via loopback callback `127.0.0.1:4962`) and local stdio commands (`npx`, `uvx`, `node`, and binaries found via login shell `PATH`).
- **Scoping:** Every server gets a unique handle derived from its name. Prefix a prompt with `@<handle>` to restrict one turn to that server, or toggle servers per chat under the composer's `+ > Tools` menu.
- **Trust & consent:** New servers default to **Ask Each Chat**. On the first call you choose **Always Allow**, **Allow This Chat**, or **Don't Allow** (`Esc` declines only that single call). **Never Allow** is set only in Settings.
- **Lifecycle & bounds:** Local servers start on demand and shut down after 10 idle minutes or on quit. Turns respect your **Tool call rounds** cap (`25` by default, or `Unlimited`), plus internal per-result and per-turn history byte limits on API routes.
- **Route support:** API routes run szcast's built-in tool loop. Codex and Claude CLIs run the tool loop themselves using only szcast-supplied servers (your own CLI MCP configs are disabled or isolated during szcast turns). OpenCode 2 reaches selected tools through a per-turn authenticated loopback bridge. Apple Intelligence, Grok, and Cursor do not expose MCP tools.
- **Credentials:** HTTP header values, stdio environment variable values, and OAuth tokens are stored exclusively in the login Keychain. Remote HTTP endpoints must use HTTPS except on `localhost`, `127.0.0.1`, and `::1`.
