# Validation workflow

## CLI and documentation consistency

- Keep the [README walkthrough](README.md#cli-walkthrough) aligned with CLI
  help and actual behavior. Separate read-only checks from billable provision
  and destructive teardown; keep confirmation prompts in interactive examples.
- Use the shared defaults in [config/settings.json](config/settings.json).
  `--location` defaults to Sweden Central and is distinct from the AI region.
  Saved targets belong to the selected azd environment; shell target variables
  are suggestions for missing values, not overrides.
- Keep default text output concise. The interactive banner shows the CLI
  version and Azure Dashboard link; optional detail belongs behind `--verbose`.
  Preserve warnings, errors, confirmation context and machine-readable output.

## Default stopping rule

Passing checks that cover the changed behavior are sufficient to finish an
ordinary coding task. Do not add a full-suite run as a final confidence check.
Completing a task, preparing a summary, or editing tests is not a request for
full pre-merge validation.

## Choose the smallest relevant run

- Documentation-only changes: no tests unless executable behavior changes.
- Start with `bash tests/run.sh tests/<area>.bats` for the changed area. Combine
  related files in one invocation. Paths are relative to the repository root.
- Use `bash tests/run.sh` for changes shared across CLI commands; it runs lint
  and fast tests, skipping names that start with `[heavy]`.
- If changed behavior is covered by heavy tests (for example pricing
  pagination, Azure preview/quota, or terminal cancellation), additionally run
  `bash tests/run.sh --heavy tests/<area>.bats` for that area only. Do not
  substitute an unscoped `--all` run.
- For Bubble Tea UI changes, use `bash tests/run.sh tests/terminal.bats`;
  it runs focused Go tests, rebuilds the UI, and runs fast terminal checks.
  Add `bash tests/run.sh --heavy tests/terminal.bats` when changing interactive
  setup error handling, Gum rendering, or terminal cancellation. Other
  shell-only test selections do not require Go.
- After a failure, fix it and rerun the relevant selection. Broaden scope only
  when the failure indicates an interaction outside that selection.
- Stop when the relevant checks pass. Rerun only if subsequent edits affect
  what those checks validated.

## Full-suite runs are exceptional

Use `bash tests/run.sh --all` only when the user explicitly requests full
validation or when executing a dedicated merge/release validation gate.
Before a full run, state which of these conditions applies. A routine coding
task is not such a gate. Never report a targeted/fast run as full validation.

## Maintaining tests

- Keep representative smoke coverage for each command in the fast suite.
  Prefix measured slow or repeated end-to-end cases with `[heavy] `; reserve
  leading `[` for suite markers. Prefer direct jq tests for pure data rules
  over repeating the whole CLI for each input.
