---
llm-generated: true
status: ready-to-record
target: post-release-rebuild
---

# Launch Demo Clips — Shot Lists & Scripts

Three short fictional proof clips (`25–30s` each) ready to record after the next Release rebuild of `szcast`. All three clips are silent-first with crisp burned-in captions so they work muted in social feeds, README links, and landing-page embeds.

## Shared Recording Rules & Isolated Demo Setup

Never record against a real macOS user profile, live `~/.config/szcast`, personal vault, clipboard history, or signed-in browser session.

1. Create a temporary clean demo environment before recording:
   - Run under a dedicated macOS guest/demo account (or an isolated app data root with a clean demo Notes folder, synthetic snippets, and zero imported backups or personal files).
   - Prepare a fresh demo project folder (for example `~/Demo/acme-api`) with 3–4 fictional source files (`README.md`, `server.swift`, `deploy.sh`) and a clean git branch (`feat/status-endpoint`).
   - Disable notifications (Focus: Do Not Disturb), hide desktop icons, and use a dark matte wallpaper so `fun us` chrome reads cleanly.
   - Reset `clipboard` history before each take and turn off **Share daily usage count** or keep network disconnected during Clip 2 to visually prove offline execution.
2. Strictly synthetic identities and credentials only:
   - Email: `demo@example.test`
   - Password: `example-demo-pass-01`
   - Domain: `http://127.0.0.1:4173/demo-login.html` (static local HTML form with username/email + password inputs and no real backend submission)
   - Never open real KeePass/Bitwarden vaults, real TOTP stores, or real SaaS login tabs during capture.
3. Capture specs:
   - Resolution: `1920x1080` (16:9) at `60 fps` (or `2560x1440` scaled down cleanly to `1920x1080` for sharper Retina text).
   - Cursor: show mouse only where helpful; use keyboard-driven interactions for launcher, completion, dictation, and autofill.
   - Captions: bottom-center safe area (`>= 64px` from bottom edge), high-contrast pill backing, max 1 short line (`<= 9 words`).

## Export Targets (Per Clip)

- Primary video: MP4 (`H.264`, `yuv420p`, `1920x1080`, `30 fps` or `60 fps`, `+faststart`, muted audio track stripped unless optional subtle voiceover is added later, target `<= 6 MB` per clip).
- Poster frame: WebP (`1920x1080`, quality `82`, target `<= 150 KB`) capturing the clearest mid-action frame.
- Suggested output filenames (store outside git until selected for `site/assets/`):
  - `demo-01-launcher-workflows.mp4` + `demo-01-launcher-workflows.webp`
  - `demo-02-offline-dictation.mp4` + `demo-02-offline-dictation.webp`
  - `demo-03-notes-autofill.mp4` + `demo-03-notes-autofill.webp`

Example `ffmpeg` normalization command after recording a raw `.mov`:

```sh
ffmpeg -i raw-clip-01.mov -an -vf "scale=1920:1080:flags=lanczos" \
  -c:v libx264 -preset slow -crf 22 -pix_fmt yuv420p -movflags +faststart \
  demo-01-launcher-workflows.mp4

ffmpeg -ss 00:00:11 -i demo-01-launcher-workflows.mp4 -frames:v 1 -q:v 82 \
  demo-01-launcher-workflows.webp
```

---

## Clip 1 — Launcher, Home Widgets & Contextual Completion (`;;`) / Branching Workflow

- **Duration:** `25s`
- **Format:** `1920x1080` (16:9), `60 fps` capture -> `30/60 fps` MP4 + WebP poster
- **Core proof:** Instant native palette (`⌘ Space`), Focus-aware Home Widgets, opt-in Contextual Completion (`;;`), and an `If`/`Otherwise`/`End If` branching workflow running locally with zero account.
- **Pre-clip state:** `contextualCompletionEnabled` enabled explicitly in the demo profile with default trigger `;;`; one fictional workflow named **Prep Demo Workspace** (`If` active branch equals `feat/status-endpoint` -> copy release checklist snippet and open `server.swift`; `Otherwise` -> show brief HUD notice).

| Time | On-screen action | On-screen caption |
| --- | --- | --- |
| `00:00–00:04` | Clean desktop; press `⌘ Space` to reveal the szcast launcher with Home Widgets visible (clock/calendar/quick actions, fictional entries only). | `Native Mac launcher. Zero account.` |
| `00:04–00:08` | Type a short query (e.g. `240 usd to eur` or app jump) and clear back to widgets to show instant local filtering. | `Instant apps, math, files, and Focus-aware widgets.` |
| `00:08–00:15` | Switch to a demo editor (`~/Demo/acme-api/README.md`), type `;;`, filter the popup to `server.swift` (or a fictional snippet), and press Return to insert inline. | `Opt-in Contextual Completion (;;) inside any editor.` |
| `00:15–00:22` | Open `⌘ Space`, run **Prep Demo Workspace** workflow. Briefly show the `If` branch indicator/outcome (checklist copied + `server.swift` opened/focused). | `Branching workflows (If / Otherwise / End If).` |
| `00:22–00:25` | Hold final clean frame with brief end card overlay: `szcast 2.0.5 · Apple Silicon · macOS 26+ · self-signed beta`. | `Self-signed beta · Apple Silicon · macOS 26+` |

**Poster frame:** `00:11` (Contextual Completion popup cleanly hovering inside the demo editor).

---

## Clip 2 — Offline Dictation (10 Vocabulary Packs & Rules-First Cleanup)

- **Duration:** `25s`
- **Format:** `1920x1080` (16:9), `60 fps` capture -> `30/60 fps` MP4 + WebP poster
- **Core proof:** Offline Core ML speech recognition (Wi-Fi/network toggled off or airplane badge shown beforehand), 10 vocabulary packs (1,810 terms), rules-first cleanup repairing a spoken self-correction, and instant paste into a blank editor.
- **Pre-clip state:** Local Parakeet model already downloaded in the demo cache (`Redux` or `Ultra`); cleanup mode set to **Fast (Rules Only)** or **Smart**; default packs enabled (`Everyday English`, `Tech`, `Brands`); blank demo plain-text document focused. Confirm Wi-Fi indicator in the menu bar is off (or offline status shown cleanly before take).
- **Spoken script (read naturally at normal pace, with one deliberate pause and correction):**
  > "Ship the v2.0.5 notes on Twesday... sorry, I mean Wednesday at four thirty PM, and double-check the Core ML bundle on Apple Silicon."
  *(Verify exact vocabulary/backtrack output during rehearsal on the Release build before final recording; do not fabricate or splice fake text.)*

| Time | On-screen action | On-screen caption |
| --- | --- | --- |
| `00:00–00:04` | Blank editor open beside menu bar showing Wi-Fi off; quickly flash **Settings → Dictation** (or Vocabulary Packs count: `10 packs · 1,810 terms`), then return to the editor. | `Offline dictation. 10 vocabulary packs.` |
| `00:04–00:14` | Hold `Fn` (or configured demo shortcut) to raise the Liquid Glass dictation capsule; speak the rehearsal script above, including the mid-sentence pause and backtrack correction. | `Hold Fn. Speak naturally — pauses stay intact.` |
| `00:14–00:19` | Release key; capsule transitions to processing wave and pastes the cleaned transcript in one shot with the backtrack resolved and technical terms spelled cleanly. | `Rules-first cleanup repairs self-corrections.` |
| `00:19–00:22` | Pause on the pasted result so viewers can read the full corrected sentence clearly without rushing. | `Instant paste. Audio stays in memory.` |
| `00:22–00:25` | Hold end card overlay: `szcast 2.0.5 · Local Core ML · Zero cloud upload`. | `No cloud upload · Local Core ML` |

**Poster frame:** `00:10` (active dictation capsule waveform above the editor) or `00:20` (cleanly pasted corrected sentence).

---

## Clip 3 — Live Markdown Notes & Native Browser Link Autofill

- **Duration:** `30s`
- **Format:** `1920x1080` (16:9), `60 fps` capture -> `30/60 fps` MP4 + WebP poster
- **Core proof:** Always-on Live Preview over plain `.md` files (no database/sidecar) paired with local login autofill via Browser Link 1.5.2 or native `⌘⇧L` using strictly synthetic demo credentials.
- **Pre-clip state:** Clean demo Notes folder containing `Release Checklist.md` (heading, callout, checkboxes, small table); local static HTML file `demo-login.html` served on `127.0.0.1:4173` inside a clean browser profile with a single synthetic demo login (`demo@example.test` / `example-demo-pass-01`). **Do not use any real account, domain, or vault.**

| Time | On-screen action | On-screen caption |
| --- | --- | --- |
| `00:00–00:03` | Press `⌥ N` to open the floating Markdown Notes editor showing `Release Checklist.md` rendered live. | `Plain .md files. Always-on Live Preview.` |
| `00:03–00:10` | Type a heading (`## QA Pass`), toggle a checkbox, and reveal/edit inline formatting; show the file stays plain Markdown with window height fitting cleanly to content. | `Edit in place. No database or lock-in.` |
| `00:10–00:14` | Switch cleanly to the local browser window showing `127.0.0.1:4173/demo-login.html` (empty email and password fields). | `Local login autofill. Demo credentials only.` |
| `00:14–00:22` | Trigger **Browser Link 1.5.2** inline prompt (or press `⌘⇧L` for native autofill) and fill `demo@example.test` + masked password **without** submitting the form. | `Browser Link 1.5.2 inline or ⌘⇧L — never auto-submits.` |
| `00:22–00:27` | Pause briefly on the populated form fields (showing no auto-submit and clean Accessibility-scoped fill). | `Review before you submit.` |
| `00:27–00:30` | Hold end card overlay: `szcast 2.0.5 · Download self-signed beta · szcast.vercel.app`. | `szcast.vercel.app · Apple Silicon · macOS 26+` |

**Poster frame:** `00:18` (clean synthetic login form with the autofill picker visible, or split frame showing rendered Notes + demo form).
