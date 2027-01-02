# Agent Control CLI (`szcast-cli`)

`szcast-cli` is a fast, pure-Foundation command-line client embedded at `szcast.app/Contents/Helpers/szcast-cli` for local AI coding agents (Claude Code, Codex, Pi) and scripts. It talks to the running app over an owner-only `AF_UNIX` socket (`ctl.sock`) with structured JSON envelopes and deterministic exit codes.

## Installation

```bash
./Scripts/install-cli.sh                # links /Applications/szcast.app/Contents/Helpers/szcast-cli -> ~/.local/bin/szcast-cli
./Scripts/install-cli.sh "/path/to/szcast Dev.app"
```

Then enable **Settings → General → Agent CLI (szcast-cli)** in `szcast`. All capability toggles (`agentControl*`) live in `UserDefaults` and are deliberately excluded from `settings.json` and portable backups so no config file can grant remote control.

## Socket Paths & Channels

- Release (`com.sauravsz.szcast`): `~/Library/Application Support/com.sauravsz.szcast/AgentControl/ctl.sock`
- Debug (`com.sauravsz.szcast.dev`): `~/Library/Application Support/com.sauravsz.szcast.dev/AgentControl/ctl.sock`
- Directory permissions `0700`, socket `0600`, peer checked via `getpeereid`, max path `103` UTF-8 bytes.
- Select channel with `--channel auto|release|dev`, `SZCAST_CHANNEL`, or `SZCAST_CONFIG_DIR`.

## Stream & Formatting Contract

- **Dual output:** Human-readable text on TTY, automatic pure JSON when piped (`--json` / `--plain` override).
- **Strict streams:** On success, `stdout` emits only the result (`stderr` empty). On failure, `stderr` emits the error JSON envelope (or readable `error:`/`fix:` in `--plain` mode) and `stdout` stays empty.
- **Global flags:** `--fields a,b,c`, `--limit <1-100>`, `--dry-run`, `--yes`, `--stdin` (UTF-8, max 256 KiB), `--timeout <100-300000>`, `--channel auto|release|dev`.
- Set `SZCAST_CLIENT` (e.g. `claude-code`, `codex`, `pi`) to tag entries in the metadata-only audit log (200-entry ring buffer + optional `0600` JSONL file capped at 512 KiB; never logs args, clipboard text, or response bodies).

## Semantic Exit Codes

| Exit | Name | Meaning |
| ---: | --- | --- |
| `0` | `ok` | Success (including `--dry-run`) |
| `1` | `internalError` | Unexpected failure |
| `2` | `invalidInput` | Bad flag, missing arg, missing `--yes`, or socket path >103 bytes |
| `3` | `disabledOrDenied` | Master switch off, tier off, feature off, or hard-denied surface |
| `4` | `notFound` | Unknown ID, note, snippet, quicklink, room, layout, or missing `szcast-transcribe` |
| `5` | `conflictOrBusy` | Duplicate keyword, dictation busy, or concurrent note revision conflict |
| `6` | `rateLimited` | Concurrency cap (`16`) or payload limit (`256 KiB` req / `2 MiB` resp) exceeded |
| `7` | `appUnreachable` | Socket missing/stale or command timeout |
| `8` | `protocolMismatch` | CLI and `szcast.app` wire versions disagree |

## Command Tiers

- **Tier 0 (Discovery, works offline):** `status`, `doctor`, `schema [domain.verb]`, `version`
- **Tier 1 (Read, default on when Agent CLI enabled):** `clipboard list|search|get`, `notes list|search|get`, `snippets list|search|get`, `quicklinks list|get`, `calc eval`, `dict define`, `files search`, `calendar list`, `windows list`, `rooms list`, `layouts list`, `focus status`, `commands list`, `dictation models|history|export`, `stats summary`
- **Tier 2 (Write, opt-in):** `notes create|append|update`, `snippets create|update|delete --yes`, `quicklinks create|delete --yes`, `clipboard copy [--concealed]|pin|unpin|clean-url`, `focus start|pause|resume|stop`, `rooms switch|previous|tidy`, `layouts apply`, `window move`, `dictation start|stop|cancel`, `system volume|mute`
- **Tier 3 (UI/External & AI, separate opt-ins):** `palette open`, `quicklink open`, `app open`, `shortcut run`, `command run`, `ai prompt`

Run `szcast-cli schema` for the live machine-readable manifest, flags, and examples.

## Immutable Security Deny-List

Never registered or executable even with every toggle enabled: KeeSZ, TOTP/HOTP/Steam, Bitwarden, Autofill, DuckDuckGo Email, Keychain/sealed secrets, `runShellCommand`, `js-eval`, `quit`, and sensitive `PaletteMode` values. `AgentControlDispatcher.isCommandAllowed(_:)` uses an exhaustive `switch` over `CommandID`.

## Offline Transcription (`szcast-transcribe`)

Heavy CoreML transcription lives in the separate unbundled `szcast-transcribe` build target so `szcast-cli` stays small and sub-20 ms. `szcast-cli transcribe|podcast|models|history|export` delegates to `szcast-transcribe` via `SZCAST_TRANSCRIBE_BIN`, sibling directory, or `PATH`.
