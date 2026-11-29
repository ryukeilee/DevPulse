#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────────────────────────────
# DevPulse Swift formatting entry point
#
# The repository is formatted with `swift-format` (shipped with Xcode) using
# the checked-in `.swift-format` configuration. This script is the single
# supported way to format or to validate formatting.
#
# Usage:
#   ./scripts/format.sh                 # format in place (default)
#   ./scripts/format.sh format          # format in place
#   ./scripts/format.sh --check         # validate only; exit 1 on drift
#   ./scripts/format.sh --version       # print tool/config version info
#   ./scripts/format.sh --pin           # print only the pinned version string
#
# Environment:
#   DEVPULSE_SWIFT_FORMAT              Command used to invoke the tool
#                                      (default: "xcrun swift-format")
#   DEVPULSE_SWIFT_FORMAT_VERSION      Expected tool version string
#                                      (default: the pinned value below)
#   DEVPULSE_SWIFT_FORMAT_ROOT         Source root to format
#                                      (default: DevPulseNative)
#   DEVPULSE_SWIFT_FORMAT_VERSION_STRICT
#                                      "1" turns a version mismatch into a hard
#                                      failure for `--check` as well
#
# ── Version coupling (read before changing the pinned value) ──────────
# swift-format's output is only guaranteed to be stable for a given toolchain.
# `swift-format --version` alone is not falsifiable: Apple's toolchain prints
# the literal string "main" for every Xcode release, so a runner upgrade would
# go unnoticed. The pin is therefore the toolchain *build* string
# (`xcodebuild -version` -> "Build version …"), which does change per Xcode.
# `DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1 ./scripts/format.sh --check` is what
# CI runs, so a runner change fails loudly instead of silently passing. See
# docs/formatting.md.
PINNED_SWIFT_FORMAT_VERSION="main"
PINNED_XCODE_BUILD_VERSION="27A9275"
# ──────────────────────────────────────────────────────────────────────

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CONFIG_FILE="$ROOT_DIR/.swift-format"
SOURCE_ROOT="${DEVPULSE_SWIFT_FORMAT_ROOT:-$ROOT_DIR/DevPulseNative}"
SWIFT_FORMAT_CMD="${DEVPULSE_SWIFT_FORMAT:-xcrun swift-format}"
EXPECTED_VERSION="${DEVPULSE_SWIFT_FORMAT_VERSION:-$PINNED_SWIFT_FORMAT_VERSION}"
STRICT_VERSION="${DEVPULSE_SWIFT_FORMAT_VERSION_STRICT:-0}"

info() { printf '\033[36m[format]\033[0m %s\n' "$*" >&2; }
warn() { printf '\033[33m[format] WARNING:\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[31m[format] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

[ -f "$CONFIG_FILE" ] || fail "Missing configuration file: $CONFIG_FILE"
[ -d "$SOURCE_ROOT" ] || fail "Missing source root: $SOURCE_ROOT"
command -v "${SWIFT_FORMAT_CMD%% *}" >/dev/null 2>&1 \
    || fail "swift-format not found ('$SWIFT_FORMAT_CMD'). Install Xcode 16+ (xcrun swift-format ships with it) or set DEVPULSE_SWIFT_FORMAT."

# shellcheck disable=SC2086 # SWIFT_FORMAT_CMD is intentionally word-split.
swift_format() { $SWIFT_FORMAT_CMD "$@"; }

tool_version() {
    swift_format --version 2>/dev/null | head -n 1
}

# Xcode toolchain build string; empty when xcodebuild is unavailable (e.g. a
# standalone swift-format binary supplied through DEVPULSE_SWIFT_FORMAT).
toolchain_version() {
    xcodebuild -version 2>/dev/null | awk '/^Build version/ { print $3; exit }'
}

swift_files() {
    find "$SOURCE_ROOT" -name '*.swift' -type f | LC_ALL=C sort
}

check_version() {
    local version="$1" action="$2" toolchain
    toolchain="$(toolchain_version)"
    if [ "$version" = "$EXPECTED_VERSION" ] \
        && { [ -z "$toolchain" ] || [ "$toolchain" = "$PINNED_XCODE_BUILD_VERSION" ]; }; then
        return 0
    fi
    local message="swift-format version '$version' / toolchain build '${toolchain:-unknown}' do not match the pinned '$EXPECTED_VERSION' / '$PINNED_XCODE_BUILD_VERSION'"
    if [ "$action" = "format" ] && [ "${DEVPULSE_SWIFT_FORMAT_ALLOW_VERSION_MISMATCH:-0}" != "1" ]; then
        fail "$message — refusing to rewrite sources with an unpinned tool.
  Install the pinned toolchain, or set DEVPULSE_SWIFT_FORMAT_VERSION to '$version'
  deliberately (and re-run this script), or set
  DEVPULSE_SWIFT_FORMAT_ALLOW_VERSION_MISMATCH=1 to override for a local experiment."
    fi
    if [ "$STRICT_VERSION" = "1" ]; then
        fail "$message (DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1).
  Pin the CI runner to the same Xcode, or update the pinned values in this
  script together with a full reformat commit."
    fi
    warn "$message — validating with the local tool anyway.
  Set DEVPULSE_SWIFT_FORMAT_VERSION_STRICT=1 (CI) to make this a hard failure."
}

cmd_version() {
    local version
    version="$(tool_version)"
    printf 'swift-format:      %s\n' "$version"
    printf 'pinned version:    %s\n' "$EXPECTED_VERSION"
    printf 'toolchain build:   %s\n' "$(toolchain_version)"
    printf 'pinned toolchain:  %s\n' "$PINNED_XCODE_BUILD_VERSION"
    printf 'command:           %s\n' "$SWIFT_FORMAT_CMD"
    printf 'configuration:     %s\n' "$CONFIG_FILE"
    printf 'source root:       %s\n' "$SOURCE_ROOT"
    printf 'swift files:       %s\n' "$(swift_files | wc -l | tr -d ' ')"
}

cmd_format() {
    local version
    version="$(tool_version)"
    check_version "$version" format
    info "Formatting $(swift_files | wc -l | tr -d ' ') Swift files (swift-format $version)…"
    # shellcheck disable=SC2046
    swift_format format --in-place --configuration "$CONFIG_FILE" $(swift_files)
    info "Done."
}

cmd_check() {
    local version files file drift=() count=0
    version="$(tool_version)"
    check_version "$version" check
    files="$(swift_files)"
    info "Checking formatting of $(printf '%s\n' "$files" | wc -l | tr -d ' ') Swift files (swift-format $version)…"
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        if ! swift_format format --configuration "$CONFIG_FILE" "$file" | diff -q - "$file" >/dev/null; then
            drift+=("${file#"$ROOT_DIR"/}")
            count=$((count + 1))
        fi
    done <<<"$files"
    if [ "$count" -gt 0 ]; then
        printf '%s\n' "${drift[@]}" >&2
        fail "$count file(s) are not formatted — run ./scripts/format.sh"
    fi
    info "Formatting is clean."
}

case "${1:-format}" in
    format|--format|-f)
        cmd_format
        ;;
    check|--check|-c)
        cmd_check
        ;;
    version|--version|-v)
        cmd_version
        ;;
    pin|--pin)
        printf '%s\n' "$PINNED_SWIFT_FORMAT_VERSION"
        ;;
    help|-h|--help)
        sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//' >&2
        ;;
    *)
        fail "Unknown command: $1 (expected format, --check, --version, --pin, help)"
        ;;
esac
