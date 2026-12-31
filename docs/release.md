# Release

How a build reaches a user. The local development loop is in [development.md](development.md);
the signing identity itself is in [signing.md](signing.md).

> **This fork releases by hand.** **Apple Developer ID signing and notarization are deferred to
> December 2027.** Until then, releases stay on the unsigned / self-signed (`szcast Self-Signed`)
> arm64-only technical-beta track — there is no Developer ID chain or Homebrew cask, and users
> right-click → Open once. The sections below describing the CI release workflow, notarization and
> the `universal` job document the upstream pipeline; `release.yml` is kept intact but **cannot run**
> without a Developer ID certificate and an App Store Connect key, and fails loudly at its first
> signing step. Everything up to and including "Packaging a DMG locally" and the
> [Release readiness checklist](#release-readiness-checklist) is what actually applies here.
> `v1.0.0` was produced that way.

## Packaging a DMG locally

```sh
./Scripts/build-dmg.sh            # -> build/szcast-<version>.dmg (version from project.yml)
./Scripts/build-dmg.sh 0.5.7      # -> build/szcast-0.5.7.dmg
```

It builds a Release `szcast.app` signed with `szcast Self-Signed` and packs it with an
`/Applications` symlink. Official per-channel releases are built by CI, below.

## Signing & Gatekeeper

Apple Developer ID enrollment and notarization are **deferred to December 2027**. Until that decision
is revisited, this fork ships on the unsigned / self-signed (`szcast Self-Signed`) technical-beta
track (arm64 only, manual DMG distribution, right-click → Open on first launch). Local builds,
`build-dmg.sh` included, sign with `szcast Self-Signed` and are never notarized. When Developer ID
secrets are later configured, CI releases will sign with Developer ID, notarize and staple so
downloaded DMGs open without a Gatekeeper warning. Full details in [signing.md](signing.md).

## How the in-app updater consumes a release

Every release publishes three assets from one build: `szcast-<version>.dmg`, which people download
by hand, `szcast-<version>.zip`, which the in-app updater installs, and `szcast-<version>.zip.sig`,
the zip's signature by the release key. The zip is produced with
`ditto -c -k --keepParent --sequesterRsrc` — the only zip that leaves the code signature verifiable,
which matters because the updater refuses any bundle it cannot prove is ours.

This build ships **arm64 only**. There is no `universal` job: macOS 26 is the last release that boots
on Intel, and the fork does not publish an Intel slice. `ReleaseFeed` still understands the
`-Universal-` marker, so publishing one later needs no client change.

Three things a release must keep true, or the updater skips it:

- **It carries a `.zip` asset this Mac can run.** A DMG-only release is not installable and is not
  offered, and an Intel build is offered nothing rather than a thin arm64 zip.
- **The tag parses as `vMAJOR.MINOR.PATCH` or `vMAJOR.MINOR.PATCH-beta.N`,** and agrees with the
  `prerelease` flag. A tag of any other shape is treated as mis-published and skipped.
- **It is not a draft.**

**There is no Homebrew cask.** Releases are self-signed and not notarized, so they are installed by
dragging the app out of the DMG. A cask would need a notarized build to be worth having; see
[signing.md](signing.md).

## Pull request review

`.github/workflows/ci.yml` runs automated PR checks on every push to `main` and pull request: Node
usage tests, settings-search catalog check, localization catalog check, migration immutability,
pure `Model/` import ratchet, `Scripts/lint.sh`, `Scripts/check-quality-budgets.sh`, the core
non-redacted Swift test harnesses, and an unsigned Debug compile check. Run the full relevant set
from [testing.md](testing.md#definition-of-done) locally before opening a PR; there is no automated
code-review bot or UI test runner, so visual sign-off stays manual.

## Release readiness checklist

Run this checklist before tagging or sharing any manual self-signed DMG (`vMAJOR.MINOR.PATCH` or
`vMAJOR.MINOR.PATCH-beta.N`):

### 1. Pre-build checks

- [ ] Confirm `MARKETING_VERSION` in `project.yml` matches the intended tag and run `xcodegen generate` only if `project.yml` changed.
- [ ] Run `./Scripts/check-migrations.sh` on full git history so shipped migrations are removed ([migrations.md](migrations.md)).
- [ ] Confirm `./Scripts/lint.sh` and `./Scripts/check-quality-budgets.sh` pass with zero errors and zero non-redacted SwiftLint warnings.
- [ ] Confirm `node Scripts/check-settings-search.js`, `node Scripts/check-localizations.js`, and `npm run test:usage` pass.
- [ ] Run the pure-layer import check from [testing.md](testing.md#purity-checks) and confirm no unapproved AppKit/SwiftUI/Cocoa imports entered `Model/`.
- [ ] Verify no credentials, `.kdbx`/`.kdb`, backup archives, or local secrets are staged or tracked in git.

### 2. Pre-release verification

- [ ] Confirm `.github/workflows/ci.yml` is green on the target commit (all `checks` and `macos` steps).
- [ ] Run the relevant local harnesses via `./Scripts/run-tests.sh` (full suite before a stable tag).
- [ ] Run `xcodebuild build -project szcast.xcodeproj -scheme Szcast -configuration Release CODE_SIGNING_ALLOWED=NO` with zero new warnings.
- [ ] Confirm `szcast Self-Signed` identity is trusted locally (`security find-identity -v -p codesigning`) for TCC continuity across installs.
- [ ] Produce DMG via `./Scripts/build-dmg.sh <version>` and confirm arm64 slices on the main app and bundled helpers (`ClipboardTextHelper`, `FileIndexHelper`, `szcast Dictation`).
- [ ] Run `./Scripts/verify-signature.sh` on the packaged `.app` and confirm `ditto -c -k --keepParent --sequesterRsrc` zip signature if publishing an updater asset alongside the DMG.

### 3. Baseline performance comparison

Compare against the recorded baselines in [testing.md](testing.md#recorded-baselines) on an idle machine using the same build configuration:

- [ ] **Build & binary size:** Release binary growth under **2%** for an ordinary change; note exact byte delta if a feature bundle changed.
- [ ] **Harness timing:** Record wall time for `./Scripts/run-tests.sh` (and note outliers such as `dictation-test` compile time, ~45s locally).
- [ ] **Dictation timing:** Run `./Scripts/benchmark-dictation.sh /path/to/sample.wav` (or `--synthetic` for CI-safe conditioning/mel/formatting checks) and compare load time, transcription time, and helper `phys_footprint`.
- [ ] **Memory & launch:** Spot-check Activity Monitor resident memory stays under the **100 MB** ceiling in idle/palette use (and returns to baseline after closing the palette).

### 4. Critical workflow smoke tests

Test against the built Release artifact (or `szcast Dev.app` first for channel-isolated checks):

- [ ] **Launcher & palette:** Summon/dismiss hotkey, compact-to-expanded transition, search/ranking, Escape / `⌘esc`, and Pop to Root Search.
- [ ] **Clipboard:** Text/image copy capture, search, pin, paste-back into prior app, and excluded-app filtering.
- [ ] **Dictation:** Mic capture, local transcription, formatting/insertion, cancel without pasting, and helper teardown.
- [ ] **Window management & hotkeys:** Window placement command, double-tap/Hyper binding check, and focus return.
- [ ] **Settings & backup:** Sidebar search jump + flash, toggle persistence across relaunch, and `.szcast` export/import round-trip.
- [ ] **Appearance & a11y:** Verify Dark and Light over a bright desktop wallpaper, plus Reduce Motion and Reduce Transparency.

### 5. Regression check

- [ ] Walk every scoped manual-sweep section in [testing.md](testing.md#manual-regression-sweep) matching the commits since the previous tag.
- [ ] Check all links and numbers in release notes (`./Scripts/release-notes.sh` dry run) and confirm self-signed install instructions (right-click → Open, Developer ID deferred to December 2027) are accurate.

### 6. Rollback readiness

- [ ] Keep the previous known-good DMG/zip and its git tag intact on GitHub Releases (never delete or overwrite a published tag).
- [ ] Confirm any settings or data-format changes remain safe on rollback or clearly warn users to export a `.szcast` backup before upgrading.
- [ ] Verify rollback procedure: quit szcast, replace `/Applications/szcast.app` with the previous DMG's app bundle, relaunch, and confirm TCC grants remain intact under the same `szcast Self-Signed` identity.

## Releasing

`.github/workflows/release.yml` builds and publishes a DMG from GitHub Actions, no local machine
needed. Run it from the **Actions** tab (`Release` → **Run workflow**) and pick:

- **channel** — `beta` or `stable`. Each builds a distinct app (`szcast Beta.app` / `szcast.app`)
  with its own bundle id, alongside the local `szcast Dev.app`. Beta gets an auto-incrementing
  `-beta.N` suffix (`N` = the Actions run number) so re-running never collides; stable ships the
  version as-is.
- **version** — base semver, e.g. `0.2.0`.

Its first step is `Scripts/check-migrations.sh`: a migration that a stable release already shipped
stops the run until it is deleted ([migrations.md](migrations.md)). The check reads tags and history,
so the checkout fetches every commit without blobs.

It builds on an `xcode-27` runner with the newest released Xcode 27 and publishes a GitHub Release
tagged `v<full-version>` with a versioned DMG and zip asset, marked prerelease for beta. On success
it also announces the release on Discord. A stable run also dispatches the Website workflow, because
the site reads the latest version and the [changelog](https://github.com/sauravsz/szcast/releases) from GitHub at
build time.

A stable run then fans out to a second job, `universal` (present in the workflow, not used here), which rebuilds the same commit with
`ARCHS="arm64 x86_64"` and attaches `szcast-Universal-<version>.dmg` / `.zip` to the release the
first job created. macOS 26 is the last release that boots on Intel,
and those Macs need both slices. Both jobs pin `ARCHS` explicitly and assert the slices on _every_
shipping binary — the app, `ClipboardTextHelper`, `FileIndexHelper` and `szcast Dictation`:
trusting `ARCHS_STANDARD` is what shipped a thin arm64 build to Intel users once already, and it
also keeps the Apple silicon download from silently gaining a slice it never needs. A thin helper
inside a universal app is the quiet form of the same bug: the app boots on Intel and only clipboard
OCR or dictation stops working.

Both jobs run in the `release` environment, which holds the signing and notary secrets and deploys
from `main` only ([signing.md](signing.md#2-the-release-secrets)). After `verify-signature.sh`,
`Scripts/package-release.sh` packs and signs the DMG, submits it once with `notarytool --wait`, and
staples the ticket to the DMG and to the app before zipping it, so the updater's zip is stapled too.
Any status but `Accepted` prints Apple's log and stops the run before anything is published.
`Scripts/sign-update.swift` then signs the zip, and fails the run if the built app trusts a different
update key. `Scripts/check-update-path.sh` runs just before notarizing, and fails the run unless the
last release on the channel would install this build ([signing.md](signing.md#update-trust)).

Channel builds override `SZCAST_BUNDLE_IDENTIFIER`, not the target-wide `PRODUCT_BUNDLE_IDENTIFIER`.
The Dictation helper derives its own identifier with a `.dictation` suffix; signature verification
checks that its bundle and signing identifiers agree and remain distinct from the main app.

### Release notes

`Scripts/release-notes.sh` composes the release body, and CI runs it just before `gh release create`.
It is safe to run by hand against any tag — it only reads:

```sh
CHANNEL=beta TAG=v0.9.13-beta.61 ./Scripts/release-notes.sh /tmp/body.md /tmp/discord.md
```

The changelog itself comes from GitHub's own release-notes API, which lists every merged PR with its
author and number — so contributors are credited without anyone maintaining a `CHANGELOG.md`, and
without Conventional Commits. **Nothing is ever committed to this repo**: the tag is created
server-side by `gh release create`, and no release, bot or version-bump commit exists.

Two details the script exists for:

- **The previous tag is picked per channel.** Beta and stable tags interleave on `main` — the same
  commit can carry both — so "the previous release" is only ever right within one channel. A stable
  release therefore spans every beta since the last stable.
- **The body is split by `<!-- szcast:install -->`.** Everything above it is the changelog;
  everything below is the install text, which only a download page needs. The website's changelog
  would cut at that marker. The site here is static (see `site/`), so nothing reads it yet. Full PR
  URLs are shortened to `#304`, which still autolinks on the web.

The Discord announcement carries the same changelog, truncated to fit Discord's component limit, and
pings `@everyone`.

### Homebrew

None. This fork publishes no cask and maintains no tap: releases are self-signed, so installing means
dragging `szcast.app` out of the DMG. The upstream `Update Homebrew cask` step has been removed from
`release.yml`.
