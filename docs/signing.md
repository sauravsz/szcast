# Signing

szcast has two signing identities:

- **Local builds** sign with a **stable self-signed identity** called `szcast Self-Signed`.
  Keeping the _same_ identity on every build is what makes macOS remember the Accessibility
  permission across rebuilds — ad-hoc signing changes every build and macOS forgets the grant. Each
  contributor creates their own, once (§1).
- **Releases** sign with the team's **Developer ID** and are notarized. That identity exists only in
  the release workflow's secrets (§2), so a contributor never needs it.

## 1. Create the `szcast Self-Signed` identity (once)

Run these in a terminal. They generate a self-signed code-signing certificate and import it into your
login keychain:

```sh
# Generate a self-signed code-signing cert (10-year, codeSigning use).
openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout /tmp/tc-key.pem -out /tmp/tc-cert.pem \
  -subj "/CN=szcast Self-Signed" \
  -addext "basicConstraints=critical,CA:false" \
  -addext "keyUsage=critical,digitalSignature" \
  -addext "extendedKeyUsage=critical,codeSigning"

# Bundle it as a .p12 (the non-empty password keeps `security import` happy).
openssl pkcs12 -export -inkey /tmp/tc-key.pem -in /tmp/tc-cert.pem \
  -name "szcast Self-Signed" -out /tmp/tc.p12 -passout pass:szcast

# Import into the login keychain and trust for Code Signing so macOS honors Keychain
# "Always Allow" ACLs and TCC grants across rebuilds (`CSSMERR_TP_NOT_TRUSTED` otherwise).
security import /tmp/tc.p12 -k ~/Library/Keychains/login.keychain-db \
  -P szcast -A -T /usr/bin/codesign
security add-trusted-cert -p codeSign -k ~/Library/Keychains/login.keychain-db /tmp/tc-cert.pem

rm -f /tmp/tc-key.pem /tmp/tc-cert.pem /tmp/tc.p12
```

Verify it is listed **without** `CSSMERR_TP_NOT_TRUSTED`:

```sh
security find-identity -v -p codesigning | grep "Szcast Self-Signed"
```

Now local builds (Xcode, VS Code F5, `xcodebuild`) sign with it, and you grant Accessibility once.

## 2. The release secrets

Releases read six secrets from the repo's `release` environment (**Settings → Environments**). The
environment deploys from `main` only, so a workflow pushed to any other branch can never read them.

| Secret                              | Holds                                                                                           |
| ----------------------------------- | ----------------------------------------------------------------------------------------------- |
| `DEVELOPER_ID_P12_BASE64`           | the Developer ID Application certificate and its private key, base64 `.p12`                     |
| `DEVELOPER_ID_P12_PASSWORD`         | the password the `.p12` was exported with                                                       |
| `NOTARY_KEY_P8_BASE64`              | an App Store Connect API team key (`.p8`) with Developer access, base64                         |
| `NOTARY_KEY_ID`, `NOTARY_ISSUER_ID` | that key's ID and its issuer ID                                                                 |
| `UPDATE_SIGNING_KEY`                | the release key: an Ed25519 private key, base64, whose public half is `SzcastUpdatePublicKey` |

> **Current state.** The release key exists and its public half is committed — `szcast/Info.plist`
> carries `IwtZDpObVvUn0+fexjf+7U8fV/w50jcdQqRhp1iBvac=`, and `v1.0.0` ships with it. The private
> half is **not** in this repo; set it as the `UPDATE_SIGNING_KEY` secret before running the Release
> workflow, or `Scripts/package-release.sh` refuses to package. A build only trusts the key it
> carries, so losing the private half means shipping one more release under the old key.
>
> No other secret in this table is configured yet, so the GitHub Release workflow cannot run;
> `v1.0.0` was built, self-signed and uploaded from a local machine instead.

Export the Developer ID identity alone — `security export -t identities` bundles every identity in
the keychain. In Keychain Access, open **My Certificates**, select
`Developer ID Application: … (YOUR_TEAM_ID)`, choose **File → Export Items…** and save a `.p12` with a
password. Then:

```sh
base64 -i DeveloperID.p12 | gh secret set DEVELOPER_ID_P12_BASE64 --env release --repo sauravsz/szcast
gh secret set DEVELOPER_ID_P12_PASSWORD --env release --repo sauravsz/szcast
base64 -i AuthKey_<key-id>.p8 | gh secret set NOTARY_KEY_P8_BASE64 --env release --repo sauravsz/szcast
gh secret set NOTARY_KEY_ID --env release --repo sauravsz/szcast --body "<key-id>"
gh secret set NOTARY_ISSUER_ID --env release --repo sauravsz/szcast --body "<issuer-id>"
gh secret set UPDATE_SIGNING_KEY --env release --repo sauravsz/szcast
```

The password and the private key go in at `gh`'s prompt, never through `--body`, which would leave
them in your shell history.

The release key is made once and never renewed. This prints its private half, then the public half
that goes into `Info.plist` as `SzcastUpdatePublicKey`:

```sh
echo 'import CryptoKit; let k = Curve25519.Signing.PrivateKey()
print(k.rawRepresentation.base64EncodedString(), k.publicKey.rawRepresentation.base64EncodedString())' |
    xcrun swift -
```

**Renew the certificate yearly.** Apple issues a Developer ID certificate for about 13 months.
Before it expires, the account holder creates a new one on developer.apple.com (**Developer ID
Application**, **G2 Sub-CA**) and replaces the two `DEVELOPER_ID_P12_*` secrets. Nothing else
changes: a shipped build stays valid because its signature carries Apple's timestamp, and macOS and
the updater both match the team rather than the certificate. The API key does not expire.

## Hardened runtime

**Release only**, on both targets: `ENABLE_HARDENED_RUNTIME: YES`, which notarization requires. Debug
must stay without it — hardened runtime turns on library validation, and Xcode's
`szcast Dev.debug.dylib` is refused at launch because a self-signed identity carries no Team ID for
the loader to match. The flag is not part of the designated requirement, so turning it on costs no
Accessibility grant. Each entitlement in `szcast/szcast.entitlements` earns its place:

| Entitlement | Without it |
| --- | --- |
| `com.apple.security.cs.allow-jit` | JavaScriptCore cannot JIT, and every extension command runs on the interpreter |
| `com.apple.security.automation.apple-events` | Every Apple event is refused with `-1743` and no prompt — Get Info, the Finder selection an extension reads, and the System Events–driven system actions all die silently |
| `com.apple.security.device.camera` | The camera prompt never appears and access resolves as denied |
| `com.apple.security.personal-information.calendars` | `requestFullAccessToEvents()` returns `false` in milliseconds with no dialog, and szcast never appears under System Settings › Calendars |

**A usage string is not enough under the hardened runtime.** `tccd` checks the matching entitlement
*before* it prompts, and without it logs "requires entitlement … but it is missing" and denies on the
spot — no dialog, no error, status still `.notDetermined`. A grant saved before the hardened runtime
arrived keeps working, since `tccd` does not re-check it, which is why this surfaces only on fresh
installs. Adding a protected resource therefore means adding its usage string *and* its entitlement.

`RESOURCE_ENTITLEMENTS` in `Scripts/verify-signature.sh` maps every protected resource's usage string
to its entitlement, including resources szcast does not use. That grants nothing — only
`szcast.entitlements` does, and a row whose usage string `Info.plist` doesn't declare is skipped. It
is there so a future feature that adds the usage string but forgets the entitlement fails the release
instead of shipping a prompt that can never appear.

Nothing else is needed: the only `dlopen` is Apple's own IOBluetooth, so library validation is left
on, and `node`, `ray` and shell commands are separate processes it never reaches. Bluetooth has no
hardened-runtime entitlement.

`./Scripts/verify-signature.sh <path-to-.app>` asserts all of this — the runtime flag and a
timestamped Developer ID signature on the app *and* every helper, an intact nested seal, no
`get-task-allow`, and an entitlement for every usage string `Info.plist` declares. Both release jobs
run it before submitting: a nested binary missing the runtime flag is the most common notarization
rejection, and a usage string missing its entitlement ships a permission that can never be granted.

## Update trust

The updater trusts a downloaded bundle through either of two roots
([features/updates.md](features/updates.md)):

- **The release key.** `Scripts/sign-update.swift` signs every updater zip with
  `UPDATE_SIGNING_KEY`, and refuses unless the built app's `SzcastUpdatePublicKey` is its public
  half, so a release can never ship trusting a key the next one is not signed with. The bundle must
  still carry a Developer ID signature, from any team, so a leaked key alone cannot ship an ad-hoc
  build.
- **The running copy's designated requirement**, read at runtime rather than pinned. For a Developer
  ID build that is the team, so a certificate renewal still matches.

**Never change both in one release.** A new Apple team ships signed by the old key, a new key under
the old team, and the release after that may change the other. `Scripts/check-update-path.sh`
enforces it: before notarizing, it downloads the last release on the channel and fails the run
unless that release trusts the new build's key or the new build satisfies its designated
requirement.

## Developer ID stays in CI

**The Developer ID identity stays a CI-only fact.** It is named in the release workflow's
`SIGNING_IDENTITY` and nowhere else: `project.yml` keeps signing with `szcast Self-Signed`, so a
contributor builds with the one they created in §1 — same name, their own key, never shared.

macOS keys a TCC grant to the app's designated requirement, so a certificate renewal keeps
Accessibility and every other grant, while a new team asks for each one again.

## Quarantine

A release is notarized and its DMG stapled, so Gatekeeper opens a downloaded copy without a warning.
A local `build-dmg.sh` DMG is self-signed and never notarized, so it is for testing on the Mac that
built it, not for sharing.
