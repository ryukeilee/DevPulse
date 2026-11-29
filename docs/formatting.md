# Swift formatting

DevPulse formats all Swift sources with `swift-format`, which ships inside Xcode.
There is no third-party formatter and no per-target style.

## Configuration

`.swift-format` (repository root) is the single source of truth:

```json
{
  "version": 1,
  "lineLength": 120,
  "indentation": { "spaces": 4 },
  "respectsExistingLineBreaks": true,
  "rules": {
    "NoAssignmentInExpressions": false,
    "ReplaceForEachWithForLoop": false
  }
}
```

Two rules are disabled on purpose because they rewrite code semantics rather than
whitespace:

- `ReplaceForEachWithForLoop` rewrites `forEach` calls into `for` loops.
- `NoAssignmentInExpressions` rewrites assignments inside expressions.

Everything else stays at the default. `lineLength` stays at 120: measured on the
baseline, dropping to 100 would add ~2100 extra diagnostics, and raising it to 140
removes only ~360 because indentation and continuation-line breaks dominate.

## Entry point

`scripts/format.sh` is the only supported entry point. `scripts/verify.sh format`
delegates to it.

```sh
./scripts/format.sh              # rewrite sources in place
./scripts/format.sh --check      # validate only; exit 1 and list drifting files
./scripts/format.sh --version    # tool version, pinned version, file count
./scripts/format.sh --pin        # print only the pinned version string
```

`--check` formats each file to stdout and diffs it against the working copy, so a
passing check means `format` would be a no-op — not merely that `lint` reports no
diagnostics.

## Version coupling

`swift-format` output is stable per tool version, not across versions. The
committed formatting was produced by the toolchain recorded in
`PINNED_SWIFT_FORMAT_VERSION` inside `scripts/format.sh`. Behaviour:

| Situation | `format` | `--check` | `--check` with `DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1` |
|---|---|---|---|
| Version matches pin | rewrites | validates | validates |
| Version differs | refuses (override with `DEVPULSE_SWIFT_FORMAT_ALLOW_VERSION_MISMATCH=1`) | warns, still validates | fails loudly |

CI must run the strict check (`DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1
./scripts/format.sh --check`) once the runner image is pinned to a specific
Xcode. A runner upgrade that changes formatting behaviour then fails loudly
instead of silently reporting drift.

### Re-pinning after a toolchain change

1. Install the new toolchain and note `xcrun swift-format --version`.
2. Update `PINNED_SWIFT_FORMAT_VERSION` in `scripts/format.sh`.
3. Run `./scripts/format.sh` once and commit the resulting whitespace-only diff
   (`git diff -w --stat` must be empty).
4. Re-run the full gate: `./scripts/verify.sh final`, `./scripts/verify.sh
   widgetkit`.

Do not mix a re-pin with functional changes in the same commit.

## Verification expectations

- `./scripts/format.sh --check` exits 0.
- A formatting commit is whitespace-only: `git diff -w --stat` against its parent
  is empty.
- No other formatter (`swiftformat`, `swift-format` from a Linux release tarball,
  editor plugins) is applied to this repository.
