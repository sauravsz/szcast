# Browser Link for szcast

Browser Link connects Chromium browsers and Firefox/Zen (`142+`) to `szcast` over local native messaging — no Safari, no Apple Developer membership, no clipboard usage, and no automatic form submission.

## Inline autofill (1Password-style)

1. Open the **szcast Browser Link** popup once per browser and enable **Automatic site checks**. Grant HTTPS access and reload already open login pages.
2. On any HTTPS page with a visible sign-in form, a subtle lock icon appears inside the right edge of the login fields.
3. Click or focus the username/password field (or click the lock icon / press **⌘\\**):
   - **When KeeSZ or Bitwarden is locked:** the inline menu shows **Unlock KeeSZ with Touch ID** and/or **Unlock Bitwarden with Touch ID** (never a master password input inside the webpage). Clicking one triggers macOS Touch ID in `szcast` and updates the menu in-place with matching logins.
   - **When unlocked:** the inline menu immediately lists every matching KeeSZ and Bitwarden login for that exact domain (`Title`, `username`, and source tag) — no extra Touch ID prompt on every click, and no silent drive-by filling. If the other configured vault is still locked, an inline unlock row appears below the list.
   - **Bitwarden master password re-prompt items:** tagged with a lock icon (`Requires Touch ID`) and always trigger a fresh macOS Touch ID prompt right before filling.
   - Use **click** or **↑/↓ + Enter** to pick a login or unlock a vault (`Esc` dismisses). Browser Link verifies the active tab/origin/form, fills username and password via the native setter in an isolated world, and **never auto-submits**.
   - If unlocked with zero matches, passive focus stays quiet; clicking the lock icon or pressing **⌘\\** shows a brief *No saved logins* message.

- **Manual toolbar popup (`Check sign-in form`)**: also available as a fallback without enabling HTTPS host permissions.
- **Search in KeeSZ**: opens the existing site search independently. Choose **Run Once** if prompted.

## Setup after a build

1. Use a build containing `BrowserLinkHost` in `Contents/Helpers` and `BrowserLinkBridge` in `szcast.app`. Keep `szcast` running for autofill.
2. For Chromium browsers, load [extension/](extension/) unpacked in Developer mode and copy its 32-letter ID. For Zen / Firefox 142+, run `node package-extension.mjs` to build `../build/BrowserLink-extension/szcast-browser-link-<version>.zip` (it omits `background.service_worker` from the AMO archive while keeping it in the checked-in manifest for Chromium), upload it as **On your own** (unlisted) on `https://addons.mozilla.org/developers/`, download the signed `.xpi`, and install it via `about:addons` → gear icon → **Install Add-on From File**.
3. Register the native messaging host (preview first, then add `--apply`):

       node register.mjs --browser chrome --id YOUR_EXTENSION_ID
       node register.mjs --browser firefox

   Use `--directory` for forks that store `NativeMessagingHosts` elsewhere. The fixed Firefox add-on ID is `browser-link@szcast.app`.

To update the Zen extension later, bump `version` in `extension/manifest.json`, rerun `node package-extension.mjs`, upload the new `.zip` to the same unlisted AMO entry, and install the new `.xpi` over the old one.

## Security invariants

- Domain matching is exact hostname (with `www.` normalization only) — sibling subdomains (for example `evil.github.io` vs `good.github.io`) never match. Bitwarden items check all saved URIs and skip entries marked `Never` (`match == 5`) or in Trash.
- The inline badge and account picker render inside a **closed Shadow DOM** and accept only trusted user events (`event.isTrusted === true`). No master password prompt is ever rendered inside a webpage.
- Credentials never pass through content scripts, clipboard, disk, logs, or page globals; `automatic.js` redeems the selected entry directly from `BrowserLinkHost` and runs `fillLoginForm` in `world: 'ISOLATED'`.
- Local IPC uses a `0o600` `AF_UNIX` socket inside a `0o700` per-channel directory (`com.sauravsz.szcast` vs `com.sauravsz.szcast.dev`) verified with `getpeereid` (same macOS user only).
- Single-use expiring lookup sessions store vault/entry IDs and `reprompt` flags only (never passwords). Locking KeeSZ or Bitwarden immediately clears any session referencing that vault.
- Bitwarden items with **Master password re-prompt** enabled consume the session first, require a fresh Touch ID prompt (`touchIDAuthenticationAllowableReuseDuration = 0`), and re-verify live vault state and hostname match before returning credentials.
- Current scope supports top-level, same-origin login forms including SPA forms without `method="post"`, formless login cards, password-only step-2 screens, `type="tel"` usernames, extra non-login inputs (search/OTP/captcha), and open Shadow DOM inputs. Cross-origin `action`/`formaction`, `new-password` fields, username-only step-1 screens, and cross-origin iframe forms are not auto-filled.
- Test with `node --test browser-link.test.mjs` and `Tests/browser-link-test.swift`.
