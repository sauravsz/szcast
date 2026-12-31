# Contextual Completion

Contextual completion is an opt-in universal trigger popup (default `;;`) for searching snippets,
project files, Git refs, scripts, AI skills, docs, filesystem paths, custom shell providers, and
remote Mac projects over passwordless SSH or Rex.

## Invariants

- **Off by default & capability-grant isolated.** `contextualCompletionEnabled` defaults to `false`
  and both `contextualCompletionEnabled` and `contextualCompletionTrigger` are excluded from
  `SettingsBackup` and `settings.json` sync so imports never enable keystroke listening.
- **No keystroke recording outside the trigger.** `CompletionTriggerListener` watches only for
  the configured trigger while inactive, ignores synthetic tags (`Paster.szcastEventTag` and
  `HyperKeyTap.syntheticTag`), and pauses automatically during macOS Secure Input or inside
  sensitive apps and secure text fields.
- **KeeSZ & TOTP isolation.** Completion never reads password/2FA stores or triggers inside
  sensitive apps (`DictationVocabularyExtractor.isSensitiveApp`).
- **Active tap scoped to popup visibility.** `CompletionActiveTap` runs only while the popup is
  open and tears down on dismiss, app switch, Secure Input activation, or quit.
- **Pure `Model/` layer.** All files under `szcast/Features/Completion/Model/` import only
  `Foundation` / `CoreGraphics` so standalone harnesses compile cleanly on CI.
- **Path privacy.** Filesystem completion (`~/`, `/`, `./`, `../`) never reads file contents and
  never records entries in `BehaviorLearningStore`.
- **Remote locality split.** Over SSH/Rex, laptop project files are never shown as a fallback when
  the remote host is unreachable.

## Architecture

- `Model/`: `CompletionItem`, `CompletionQuery`, `CompletionTOMLParser`, `CompletionConfig`,
  `CompletionConfigEditor`, `CompletionTemplate`, `CompletionFuzzyRanker`,
  `CompletionPathMatcher`, `CompletionProviderSpec`, `CompletionRemoteProtocol`.
- `Service/`: `CompletionConfigLoader`, `CompletionTriggerTap`, `TerminalContextResolver`,
  `CompletionProjectScanner`, `CompletionPathService`, `CompletionCustomRunner`,
  `CompletionRemoteSession`, `CompletionCoordinator`.
- `UI/`: `CompletionPopupController`, `CompletionPopupView`, `CompletionSettingsView`,
  `CompletionOnboardingCard`.

## Configuration Layers

1. Global: `~/.config/szcast/completion.{toml,json}` (and `~/.config/tabtype/config.{toml,json}`)
2. Global local: `completion.local.{toml,json}` / `config.local.{toml,json}`
3. Project: `<root>/.szcast-completion.{toml,json}` (and `.tabtype.{toml,json}`)
4. Linked git worktree main-checkout `.local`
5. Project local: `<root>/.szcast-completion.local.{toml,json}` (and `.tabtype.local.{toml,json}`)

TOML wins over JSON in the same layer with a warning, and `CompletionSettingsView` switches to
read-only mode when the active global config is TOML. GUI edits write `~/.config/szcast/completion.json`
atomically with `0600` permissions (`0700` parent directory) while preserving unknown keys.

## Standalone Test Harnesses

```sh
./Scripts/run-tests.sh completion-query-test
./Scripts/run-tests.sh completion-ranker-test
./Scripts/run-tests.sh completion-template-test
./Scripts/run-tests.sh completion-config-test
./Scripts/run-tests.sh completion-path-test
./Scripts/run-tests.sh completion-project-test
./Scripts/run-tests.sh completion-provider-test
./Scripts/run-tests.sh completion-remote-test
./Scripts/run-tests.sh completion-settings-test
```
