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

`swift-format` output is stable per toolchain, not across toolchains. Two values
are pinned in `scripts/format.sh`:

- `PINNED_SWIFT_FORMAT_VERSION` — what `swift-format --version` prints. Apple
  ships this as the literal string `main` for every Xcode release, so on its own
  it is **not falsifiable**; treat it as informational.
- `PINNED_XCODE_BUILD_VERSION` — the `Build version` from `xcodebuild -version`.
  This does change per Xcode release and is what makes the pin meaningful.

Behaviour:

| Situation | `format` | `--check` | `--check` with `DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1` |
|---|---|---|---|
| Version matches pin | rewrites | validates | validates |
| Version differs | refuses (override with `DEVPULSE_SWIFT_FORMAT_ALLOW_VERSION_MISMATCH=1`) | warns, still validates | fails loudly |

CI must run the strict check (`DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1
./scripts/format.sh --check`) once the runner image is pinned to a specific
Xcode. A runner upgrade then fails loudly instead of silently reporting drift.

Independently of the version pin, `--check` fails closed: it formats every file
to stdout, diffs it against the working copy, and exits 1 listing the drifting
files. That per-file diff is the actual guard; the version pin only explains
*why* a clean tree suddenly drifts.

### Re-pinning after a toolchain change

1. Install the new toolchain and note `xcrun swift-format --version` and
   `xcodebuild -version`.
2. Update `PINNED_SWIFT_FORMAT_VERSION` and `PINNED_XCODE_BUILD_VERSION` in
   `scripts/format.sh`.
3. Run `./scripts/format.sh` once and commit the result. The diff is
   formatting-only, but **not whitespace-only**: besides indentation and
   continuation lines, the formatter adds trailing commas to multi-line
   collections and reflows argument lists, so `git diff -w --stat` is *not*
   empty. Prove "formatting only" with `./scripts/format.sh --check` being
   idempotent and the full suite passing, not with `-w`.
4. Re-run the full gate: `./scripts/verify.sh final`, `./scripts/verify.sh
   widgetkit`.

Do not mix a re-pin with functional changes in the same commit.

## Verification expectations

- `./scripts/format.sh --check` exits 0 (also `./scripts/verify.sh format`, which
  defaults to the check; rewriting requires `./scripts/verify.sh format format`).
- A formatting commit changes no tokens: `--check` is idempotent and the full
  test suite is green. `git diff -w` is *not* expected to be empty (trailing
  commas and argument-list reflow are invisible to `-w`).
- No other formatter (`swiftformat`, `swift-format` from a Linux release tarball,
  editor plugins) is applied to this repository.
