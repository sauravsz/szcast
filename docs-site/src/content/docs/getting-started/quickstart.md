---
title: Quickstart
description: Set up szcast in two minutes with the launcher, clipboard history, window snapping, and offline dictation.
---

import { Steps } from '@astrojs/starlight/components';

Once you have [installed szcast and cleared Gatekeeper](/getting-started/install/), follow these steps to get the core workflow running.

<Steps>
1. **Set and open the launcher**

   The launcher shortcut (`togglePalette`) starts unbound until you record one during onboarding or in **Settings > Commands > Launch szcast** (common choices are <kbd>⌘</kbd><kbd>Space</kbd> or <kbd>⌥</kbd><kbd>Space</kbd>). Once assigned, press it anywhere and start typing to search apps, files, calculations, conversions, and commands.

2. **Grant Accessibility when prompted**

   Global shortcuts, pasting dictation, and window snapping rely on macOS Accessibility. See [Permissions Explained](/getting-started/permissions/) for what each permission unlocks.

3. **Set up offline dictation (optional)**

   Open **Settings > Dictation**, pick a local speech model (**Parakeet Redux** on 8 GB Macs, **Parakeet Ultra** on 16 GB+ Macs), and download it once. On Macs with 9 GB RAM or less, **Cleanup mode** starts on **Fast (Rules Only)** so dictation stays instant without downloading a separate language model.

4. **Try hold-to-talk and hands-free dictation**

   Hold your dictation modifier key (for example <kbd>Fn</kbd>) to speak and release to paste. Double-tap the key to lock hands-free mode, then tap once or click the check mark on the floating pill to finish.

5. **Review Privacy & daily usage count**

   Everything you type, clip, note, and dictate stays on your Mac. Anonymous daily usage counting is on by default and can be turned off anytime in **Settings > General > Share daily usage count**. Read the exact payload on [Privacy & Usage Count](/privacy/).
</Steps>

## What to Explore Next

- [Keyboard Shortcuts](/getting-started/shortcuts/) for default navigation and Settings <kbd>⌘1</kbd> / <kbd>⌘2</kbd> section stepping.
- [Dictation Overview](/dictation/) for speech models, pause handling, and cancel rescue.
- [Cleanup Modes & Dictionary](/dictation/cleanup-and-dictionary/) to tune rules-first cleanup and Everyday English word fixes.
- [Settings Map](/reference/settings-map/) to jump straight to any of the 34 tabs via `szcast://settings/` deep links.
