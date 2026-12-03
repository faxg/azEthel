# Validation workflow

- Start with `bash tests/run.sh tests/<area>.bats` for the area you changed, or
  `bash tests/run.sh` for lint and fast tests across the CLI. Both skip tests
  whose names start with `[heavy]`.
- Use `bash tests/run.sh --all tests/<area>.bats` when you touch behavior covered
  by heavier tests, such as pricing pagination, Azure preview and quota, or
  terminal cancellation. Use `--heavy` instead of `--all` to run only the
  heavier cases. Paths are relative to the repository root.
- Use `bash tests/run.sh --all` for full pre-merge or release validation. Do not
  rerun the full suite after every edit or report a fast run as full validation.
- Keep representative smoke coverage for each command in the fast suite.
  Prefix measured slow or repeated end-to-end cases with `[heavy] `; reserve
  leading `[` for suite markers. Prefer direct jq tests for pure data rules
  over repeating the whole CLI for each input.
