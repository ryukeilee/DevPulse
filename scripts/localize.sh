#!/usr/bin/env bash
set -euo pipefail

# ──────────────────────────────────────────────────────────────────────
# DevPulse localization tooling
#
# The single supported entry point for string-catalog integrity checks, for
# the project-file region patch XcodeGen cannot generate, and for the
# "no new bare Chinese literal" ratchet gate.
#
# Usage:
#   ./scripts/localize.sh verify      # catalog + config + ratchet gate (default)
#   ./scripts/localize.sh catalog     # catalog structure only
#   ./scripts/localize.sh config      # project.yml/project.pbxproj wiring only
#   ./scripts/localize.sh ratchet     # Chinese literal ratchet only
#   ./scripts/localize.sh baseline    # print a refreshed ratchet baseline
#   ./scripts/localize.sh regions     # rewrite knownRegions from the catalog
#                                     #   (internal: run by project.yml postGenCommand)
#   ./scripts/localize.sh help
#
# Environment:
#   DEVPULSE_LOCALIZE_CATALOG   Catalog path
#   DEVPULSE_LOCALIZE_PROJECT   DevPulseNative/project.yml path
#   DEVPULSE_LOCALIZE_PBXPROJ   Generated project.pbxproj path
#   DEVPULSE_LOCALIZE_PYTHON    python3 command (default: python3)
#
# Exit codes: 0 clean, 1 invariant violated or usage error.
#
# ── Why `regions` exists ─────────────────────────────────────────────
# XcodeGen 2.49 infers `knownRegions` from `.lproj` variant groups only; the
# additional languages declared inside a `.xcstrings` catalog are not
# propagated (yonaskolb/XcodeGen#1421), so a generated project claims to have
# no Chinese localization at all. `regions` re-derives `knownRegions` from the
# catalog after every `xcodegen generate`, exactly like the existing App Group
# capability patch, and `verify` fails when the generated project drifts.
#
# Note: `knownRegions` does not make `xcodebuild -exportLocalizations` export
# Chinese on Xcode 27 — that command still defaults to the development
# language and needs `-exportLanguage zh-Hans`. See docs/localization.md.
#
# ── Scope ───────────────────────────────────────────────────────────
# Infrastructure plus the per-screen migrations. S13 (`l10n-settings`) moved
# the settings page into the catalog; S14–S16 cover the remaining views and the
# widget, so most of `App/` and `Widget/` is still Chinese literals. The three
# `infrastructure.example.*` keys remain pipeline scaffolding only. See
# docs/localization.md.
# ──────────────────────────────────────────────────────────────────────

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CATALOG="${DEVPULSE_LOCALIZE_CATALOG:-$ROOT_DIR/DevPulseNative/Resources/Localizable.xcstrings}"
PROJECT_YML="${DEVPULSE_LOCALIZE_PROJECT:-$ROOT_DIR/DevPulseNative/project.yml}"
PBXPROJ="${DEVPULSE_LOCALIZE_PBXPROJ:-$ROOT_DIR/DevPulseNative/DevPulseNative.xcodeproj/project.pbxproj}"
PYTHON="${DEVPULSE_LOCALIZE_PYTHON:-python3}"
APP_SOURCE_ROOT="$ROOT_DIR/DevPulseNative/App"
WIDGET_SOURCE_ROOT="$ROOT_DIR/DevPulseNative/Widget"
UTILITIES_SOURCE_ROOT="$ROOT_DIR/DevPulseNative/Utilities"

info() { printf '\033[36m[localize]\033[0m %s\n' "$*" >&2; }
ok()   { printf '\033[32m[localize]\033[0m %s\n' "$*" >&2; }
fail() { printf '\033[31m[localize] ERROR:\033[0m %s\n' "$*" >&2; exit 1; }

command -v "$PYTHON" >/dev/null 2>&1 \
    || fail "$PYTHON not found — install the Xcode command line tools (python3 is required by this script)."

# ── Chinese bare-literal ratchet baseline ────────────────────────────
#
# Per-file count of Swift string literals that contain CJK characters, as
# measured by `localize.sh baseline` on the S12 baseline commit. Scope: App/,
# Widget/ and Utilities/ — Core is a documented exemption (see
# docs/localization.md §6). The gate is a ratchet, not a zero-tolerance rule:
# this slice must not migrate the 951 App/Widget strings (that is S13–S16).
# Rules enforced by `ratchet`:
#   * a listed file may not exceed its recorded count;
#   * a file that is not listed may not contain any such literal.
# Known limitation: CJK produced by string concatenation or an `\u{…}` escape
# that this scanner cannot decode is out of scope; `\u{…}` is decoded.
# Regenerate deliberately with `./scripts/localize.sh baseline` after a
# migration slice lands, and review the diff: every line is a migration claim.
LITERAL_BASELINE="$(cat <<'BASELINE'
# Measured on baseline 11ff1e39a3a3ee7cb65790b910896b7493916073
# Settings group tightened to 0 by the l10n-settings slice (S13), the
# Workspace/Impact/Backup group by the l10n-workspace-impact-backup slice (S14);
# the other entries are unchanged since the S12 baseline.
DevPulseNative/App/ActivityTimelineView.swift	16
DevPulseNative/App/BackupManagementView.swift	0
DevPulseNative/App/ContentView.swift	3
DevPulseNative/App/ImpactOverviewView.swift	0
DevPulseNative/App/PendingCenterView.swift	17
DevPulseNative/App/PendingItemDetailView.swift	22
DevPulseNative/App/RepositoryDetailView.swift	46
DevPulseNative/App/RepositoryHealthOverviewView.swift	23
DevPulseNative/App/RepositoryHealthView.swift	24
DevPulseNative/App/RepositoryListView.swift	41
DevPulseNative/App/ScanStatusView.swift	7
DevPulseNative/App/Settings/SettingsDiagnosticsSection.swift	0
DevPulseNative/App/Settings/SettingsGeneralSections.swift	0
DevPulseNative/App/Settings/SettingsRepositoryScopeSection.swift	0
DevPulseNative/App/Settings/SettingsScanLocationSections.swift	0
DevPulseNative/App/Settings/SettingsSharedComponents.swift	0
DevPulseNative/App/Settings/SettingsView.swift	0
DevPulseNative/App/TodayDevelopmentSummaryView.swift	33
DevPulseNative/App/WorkspaceDetailView.swift	0
DevPulseNative/App/WorkspaceListView.swift	0
DevPulseNative/Utilities/DateFormatting.swift	4
DevPulseNative/Widget/DevPulseWidget.swift	1
DevPulseNative/Widget/DevPulseWidgetCards.swift	15
DevPulseNative/Widget/DevPulseWidgetFamilies.swift	34
DevPulseNative/Widget/DevPulseWidgetProvider.swift	16
DevPulseNative/Widget/DevPulseWidgetSnapshot.swift	13
BASELINE
)"

# ── shared python helpers ────────────────────────────────────────────
#
# Every python body below is a *quoted* heredoc (`<<'PY'`), so bash never
# expands, command-substitutes or re-parses its text. `run_python` is the only
# unquoted heredoc in this file and its body is nothing but two variable
# expansions, whose results bash does not rescan. Keep it that way: a literal
# backtick in an unquoted heredoc runs a command.
read -r -d '' PY_HELPERS <<'PY' || true
import json
import re
import sys

class CatalogError(Exception):
    pass

def load_catalog(path):
    """Parse a .xcstrings file, rejecting duplicate object keys.

    `json` silently keeps the last duplicate, which would hide a corrupted
    catalog; object_pairs_hook sees every pair before that happens.
    """
    try:
        raw = open(path, "r", encoding="utf-8").read()
    except OSError as exc:
        raise CatalogError(f"cannot read catalog: {exc}") from exc
    duplicates = []

    def hook(pairs):
        seen = set()
        for key, _ in pairs:
            if key in seen:
                duplicates.append(key)
            seen.add(key)
        return dict(pairs)

    try:
        catalog = json.loads(raw, object_pairs_hook=hook)
    except json.JSONDecodeError as exc:
        raise CatalogError(f"catalog is not valid JSON: {exc}") from exc
    if duplicates:
        raise CatalogError("duplicate object keys: " + ", ".join(sorted(set(duplicates))))
    if not isinstance(catalog, dict):
        raise CatalogError("catalog root must be a JSON object")
    strings = catalog.get("strings")
    if not isinstance(strings, dict):
        raise CatalogError("catalog 'strings' must be an object")
    return catalog

def unit_values(node, where):
    """Collect every non-empty translated value under a localization node."""
    values = []
    if not isinstance(node, dict):
        raise CatalogError(f"{where}: localization must be an object")
    unit = node.get("stringUnit")
    if unit is not None:
        if not isinstance(unit, dict):
            raise CatalogError(f"{where}: stringUnit must be an object")
        value = unit.get("value")
        state = unit.get("state")
        if state == "new":
            raise CatalogError(f"{where}: state is 'new' (untranslated)")
        if not isinstance(value, str) or not value.strip():
            raise CatalogError(f"{where}: empty or missing stringUnit value")
        values.append(value)
    variations = node.get("variations")
    if variations is not None:
        plural = variations.get("plural") if isinstance(variations, dict) else None
        if not isinstance(plural, dict) or not plural:
            raise CatalogError(f"{where}: variations without a supported 'plural' form")
        for category, category_node in plural.items():
            values.extend(unit_values(category_node, f"{where}.plural.{category}"))
    if not values:
        raise CatalogError(f"{where}: no stringUnit value")
    return values

def catalog_languages(catalog):
    """Languages the catalog declares, source language included."""
    source = catalog.get("sourceLanguage")
    if not isinstance(source, str) or not source:
        raise CatalogError("sourceLanguage is missing or empty")
    languages = {source}
    for key, entry in catalog["strings"].items():
        localizations = entry.get("localizations", {})
        if not isinstance(localizations, dict):
            raise CatalogError(f"{key}: localizations must be an object")
        languages.update(localizations)
    return source, languages

def check_catalog(catalog, declared_languages):
    """Return (key count, per-key en/zh-Hans pairs) or raise CatalogError."""
    source, languages = catalog_languages(catalog)
    if source != "en":
        raise CatalogError(f"sourceLanguage must be 'en', found {source!r}")
    if catalog.get("version") != "1.0":
        raise CatalogError(f"version must be '1.0', found {catalog.get('version')!r}")
    extra = languages - set(declared_languages)
    if extra:
        raise CatalogError(
            "catalog declares undeclared languages "
            + ", ".join(sorted(extra))
            + f" (expected only {', '.join(declared_languages)})"
        )
    strings = catalog.get("strings")
    if not isinstance(strings, dict):
        raise CatalogError("'strings' must be an object")
    if not strings:
        # An empty catalog makes the per-key invariants vacuously true, and
        # `regions` would then drop `zh-Hans` from knownRegions.
        raise CatalogError("catalog has no keys")
    if "zh-Hans" not in languages:
        raise CatalogError("catalog does not declare zh-Hans")
    pairs = []
    for key, entry in strings.items():
        if not isinstance(key, str) or not key.strip():
            raise CatalogError("empty string key")
        where = f"key {key!r}"
        if not isinstance(entry, dict):
            raise CatalogError(f"{where}: entry must be an object")
        localizations = entry.get("localizations", {})
        if not isinstance(localizations, dict):
            raise CatalogError(f"{where}: localizations must be an object")
        # In a sourceLanguage=de catalogs the key doubles as the English value
        # unless an explicit `en` localization overrides it.
        if "en" in localizations:
            en_values = unit_values(localizations["en"], f"{where}.en")
            en_value = en_values[0]
        else:
            en_value = key
        if "zh-Hans" not in localizations:
            raise CatalogError(f"{where}: missing zh-Hans localization")
        zh_values = unit_values(localizations["zh-Hans"], f"{where}.zh-Hans")
        for language in localizations:
            if language not in ("en", "zh-Hans"):
                raise CatalogError(f"{where}: unexpected language {language!r}")
        pairs.append((key, en_value, zh_values))
    return len(strings), pairs
PY

run_python() {
    local body="$1"
    shift
    "$PYTHON" - "$@" <<PY
$PY_HELPERS
$body
PY
}

# ── catalog: structure invariants ────────────────────────────────────

cmd_catalog() {
    [ -f "$CATALOG" ] || fail "catalog not found: $CATALOG"
    local body
    read -r -d '' body <<'PY' || true
catalog_path = sys.argv[1]

try:
    catalog = load_catalog(catalog_path)
    source, languages = catalog_languages(catalog)
    count, pairs = check_catalog(catalog, ["en", "zh-Hans"])
except CatalogError as exc:
    print(f"catalog: FAILED — {exc}", file=sys.stderr)
    sys.exit(1)

print(f"catalog:            {catalog_path}")
print(f"sourceLanguage:     {source}")
print(f"languages:          {', '.join(sorted(languages))}")
print(f"keys:               {count}")
print(f"en/zh-Hans pairs:   {len(pairs)}")
for key, _, zh_values in pairs:
    joined = " | ".join(zh_values)
    print(f"  {key} -> {joined}")
PY
    run_python "$body" "$CATALOG"
    ok "catalog structure is valid ($(basename "$CATALOG"))"
}

# ── config: project.yml + generated project wiring ───────────────────

cmd_config() {
    [ -f "$PROJECT_YML" ] || fail "project.yml not found: $PROJECT_YML"
    [ -f "$PBXPROJ" ] || fail "generated project not found: $PBXPROJ (run: cd DevPulseNative && xcodegen generate)"
    local body
    read -r -d '' body <<'PY' || true
import os

project_yml, pbxproj, catalog_path = sys.argv[1:4]
REQUIRED_TARGETS = ["DevPulse", "DevPulseWidgetExtension"]
REQUIRED_SETTINGS = ["SWIFT_EMIT_LOC_STRINGS", "LOCALIZATION_PREFERS_STRING_CATALOGS"]
problems = []

def yml_target_block(lines, target):
    """Slice the indented block that belongs to a top-level target."""
    start = None
    for index, line in enumerate(lines):
        if line.rstrip("\n") == f"  {target}:":
            start = index
            break
    if start is None:
        return None
    block = []
    for line in lines[start + 1 :]:
        if line and not line.startswith(" ") and line.strip():
            break
        if re.match(r"^  [A-Za-z0-9_.-]+:\s*$", line):
            break
        block.append(line)
    return block

yml_lines = open(project_yml, "r", encoding="utf-8").read().splitlines(keepends=True)
for target in REQUIRED_TARGETS:
    block = yml_target_block(yml_lines, target)
    if block is None:
        problems.append(f"project.yml: target {target!r} not found")
        continue
    text = "".join(block)
    for setting in REQUIRED_SETTINGS:
        if not re.search(rf"^\s+{setting}:\s*\"?YES\"?\s*$", text, re.MULTILINE):
            problems.append(f"project.yml: {target} is missing {setting}: \"YES\"")
    if "Resources/Localizable.xcstrings" not in text:
        problems.append(f"project.yml: {target} does not list Resources/Localizable.xcstrings as a source")

pbx = open(pbxproj, "r", encoding="utf-8").read()
for setting in REQUIRED_SETTINGS:
    occurrences = len(re.findall(rf"^\s*{setting} = YES;$", pbx, re.MULTILINE))
    expected = 2 * len(REQUIRED_TARGETS)  # Debug + Release per target
    if occurrences != expected:
        problems.append(
            f"project.pbxproj: {setting} = YES appears {occurrences} time(s), expected {expected} "
            f"(Debug+Release of {', '.join(REQUIRED_TARGETS)})"
        )
# Count catalog entries inside the "files" list of every PBXResourcesBuildPhase.
# Requires the full "<24-hex-uuid> /* Localizable.xcstrings in Resources */," form,
# so neither a stray comment nor an orphaned PBXBuildFile definition can satisfy it.
resource_phases = re.findall(
    r"isa = PBXResourcesBuildPhase;.*?files = \((.*?)\);", pbx, re.DOTALL
)
ENTRY = re.compile(r"\b[0-9A-F]{24} /\* Localizable\.xcstrings in Resources \*/,", re.MULTILINE)
resources = sum(len(ENTRY.findall(phase)) for phase in resource_phases)
if resources != len(REQUIRED_TARGETS):
    problems.append(
        f"project.pbxproj: Localizable.xcstrings is referenced by {resources} resource build "
        f"phase(s), expected {len(REQUIRED_TARGETS)} "
        f"(found {len(resource_phases)} resource phase(s) in total)"
    )

try:
    catalog = load_catalog(catalog_path)
    _, languages = catalog_languages(catalog)
except CatalogError as exc:
    problems.append(f"catalog: {exc}")
    languages = {"en"}

regions_match = re.search(r"knownRegions = \((.*?)\);", pbx, re.DOTALL)
if regions_match is None:
    problems.append("project.pbxproj: knownRegions not found")
    regions = set()
else:
    regions = {line.strip().strip(",").strip('"') for line in regions_match.group(1).splitlines() if line.strip()}
    missing = languages - regions
    if missing:
        problems.append(
            "project.pbxproj: knownRegions is missing "
            + ", ".join(sorted(missing))
            + " (run: ./scripts/localize.sh regions)"
        )

print(f"project.yml:        {project_yml}")
print(f"project.pbxproj:    {pbxproj}")
print(f"targets checked:    {', '.join(REQUIRED_TARGETS)}")
print(f"settings checked:   {', '.join(REQUIRED_SETTINGS)}")
print(f"knownRegions:       {', '.join(sorted(regions))}")
if problems:
    for problem in problems:
        print(f"config: FAILED — {problem}", file=sys.stderr)
    sys.exit(1)
PY
    run_python "$body" "$PROJECT_YML" "$PBXPROJ" "$CATALOG"
    ok "localization build settings and resource wiring are in place"
}

# ── regions: re-derive knownRegions after xcodegen generate ──────────

cmd_regions() {
    [ -f "$CATALOG" ] || fail "catalog not found: $CATALOG"
    [ -f "$PBXPROJ" ] || fail "generated project not found: $PBXPROJ"
    local body
    read -r -d '' body <<'PY' || true
import os
import tempfile

catalog_path, pbxproj = sys.argv[1:3]

try:
    catalog = load_catalog(catalog_path)
    _, languages = catalog_languages(catalog)
except CatalogError as exc:
    print(f"regions: FAILED — {exc}", file=sys.stderr)
    sys.exit(1)

project_text = open(pbxproj, "r", encoding="utf-8").read()
match = re.search(r"(\t\t\tknownRegions = \(\n)(.*?)(\t\t\t\);\n)", project_text, re.DOTALL)
if match is None:
    print("regions: FAILED — knownRegions block not found in project.pbxproj", file=sys.stderr)
    sys.exit(1)

existing = [line.strip().strip(",").strip('"') for line in match.group(2).splitlines() if line.strip()]
# Keep every region the project already declares (xcodegen can infer regions from
# `.lproj` variant groups) and only append the catalog languages it is missing.
ordered = []
for region in existing:
    if region not in ordered:
        ordered.append(region)
for language in sorted(languages):
    if language not in ordered:
        ordered.append(language)
if not ordered:
    print("regions: FAILED — refusing to write an empty knownRegions list", file=sys.stderr)
    sys.exit(1)
if "Base" not in ordered:
    ordered.insert(0, "Base")

body = "".join(
    ("\t\t\t\t%s,\n" % region if re.fullmatch(r"[A-Za-z0-9_]+", region) else '\t\t\t\t"%s",\n' % region)
    for region in ordered
)
updated = (
    project_text[: match.start()] + match.group(1) + body + match.group(3) + project_text[match.end() :]
)
if updated == project_text:
    print(f"regions: knownRegions already up to date ({', '.join(ordered)})", file=sys.stderr)
    sys.exit(0)

# Write atomically: this runs inside xcodegen's postGenCommand, so an
# interrupted write must neither truncate project.pbxproj nor leave a stray
# temporary file behind for `git add -A` to pick up.
handle, tmp_path = tempfile.mkstemp(
    dir=os.path.dirname(os.path.abspath(pbxproj)), prefix=".regions-", suffix=".tmp"
)
try:
    with os.fdopen(handle, "w", encoding="utf-8") as stream:
        stream.write(updated)
    os.chmod(tmp_path, os.stat(pbxproj).st_mode & 0o777)
    os.replace(tmp_path, pbxproj)
except BaseException:
    if os.path.exists(tmp_path):
        os.unlink(tmp_path)
    raise
print(f"regions: knownRegions set to {', '.join(ordered)}", file=sys.stderr)
PY
    run_python "$body" "$CATALOG" "$PBXPROJ"
}

# ── ratchet: no new bare Chinese literals in App/ or Widget/ ─────────

run_ratchet() {
    local baseline="$1" mode="${2:-check}"
    "$PYTHON" - "$APP_SOURCE_ROOT" "$WIDGET_SOURCE_ROOT" "$UTILITIES_SOURCE_ROOT" "$baseline" "$ROOT_DIR" "$mode" <<'PY'
import os
import re
import sys

APP_ROOT, WIDGET_ROOT, UTILITIES_ROOT, BASELINE_TEXT, ROOT, MODE = sys.argv[1:7]
CJK = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff\U00020000-\U0003ffff]")

def read_literal(src, quote_index, hashes):
    """Return (literal text, index after the literal, nested-literal hits).

    Interpolations `\\( … )` are skipped in the literal text but scanned
    recursively, so a Chinese string nested inside them is still counted.
    """
    multiline = src.startswith('"""', quote_index)
    quote = '"""' if multiline else '"'
    i = quote_index + len(quote)
    text = []
    nested = 0
    while i < len(src):
        if src.startswith(quote + "#" * hashes, i):
            return "".join(text), i + len(quote) + hashes, nested
        if multiline and src.startswith("\\" + "#" * hashes + "\n", i):
            i += 1 + hashes + 1
            continue
        if src.startswith("\\" + "#" * hashes + "(", i):
            depth = 1
            j = i + 2 + hashes
            k = j
            while k < len(src) and depth:
                ch = src[k]
                if ch == "/" and k + 1 < len(src):
                    # Comments inside an interpolation may contain ')' and
                    # would otherwise close the interpolation early.
                    if src[k + 1] == "/":
                        end = src.find("\n", k)
                        k = len(src) if end == -1 else end
                        continue
                    if src[k + 1] == "*":
                        comment_depth = 1
                        k += 2
                        while k < len(src) and comment_depth:
                            if src.startswith("/*", k):
                                comment_depth += 1
                                k += 2
                            elif src.startswith("*/", k):
                                comment_depth -= 1
                                k += 2
                            else:
                                k += 1
                        continue
                if ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
                elif ch == "#" or ch == '"':
                    hash_count = 0
                    m = k
                    while m < len(src) and src[m] == "#":
                        hash_count += 1
                        m += 1
                    if m < len(src) and src[m] == '"':
                        # Skip the nested literal; the whole interpolation body
                        # is rescanned once below.
                        _, k, _ = read_literal(src, m, hash_count)
                        continue
                k += 1
            nested += count_literals(src[j : k - 1])
            i = k
            continue
        if not hashes and src.startswith("\\", i) and i + 1 < len(src):
            # Decode `\u{…}` escapes so they cannot smuggle CJK past the gate.
            escape = re.match(r"\\u\{([0-9A-Fa-f]{1,6})\}", src[i:])
            if escape is not None:
                try:
                    text.append(chr(int(escape.group(1), 16)))
                except (ValueError, OverflowError):
                    text.append(escape.group(0))
                i += escape.end()
                continue
            text.append(src[i + 1])
            i += 2
            continue
        text.append(src[i])
        i += 1
    return "".join(text), len(src), nested


def count_literals(src):
    """Count Swift string literals whose text contains CJK characters."""
    count = 0
    i = 0
    while i < len(src):
        ch = src[i]
        if ch == "/" and i + 1 < len(src):
            if src[i + 1] == "/":
                end = src.find("\n", i)
                i = len(src) if end == -1 else end
                continue
            if src[i + 1] == "*":
                depth = 1
                i += 2
                while i < len(src) and depth:
                    if src.startswith("/*", i):
                        depth += 1
                        i += 2
                    elif src.startswith("*/", i):
                        depth -= 1
                        i += 2
                    else:
                        i += 1
                continue
        hashes = 0
        j = i
        while j < len(src) and src[j] == "#":
            hashes += 1
            j += 1
        if j < len(src) and src[j] == '"':
            text, i, nested = read_literal(src, j, hashes)
            count += nested + (1 if CJK.search(text) else 0)
            continue
        i += 1
    return count

def measure(root):
    counts = {}
    for dirpath, _, filenames in os.walk(root):
        for name in filenames:
            if not name.endswith(".swift"):
                continue
            path = os.path.join(dirpath, name)
            rel = os.path.relpath(path, ROOT)
            with open(path, "r", encoding="utf-8") as handle:
                counts[rel] = count_literals(handle.read())
    return counts

current = {}
for root in (APP_ROOT, WIDGET_ROOT, UTILITIES_ROOT):
    current.update(measure(root))

baseline = {}
for line in BASELINE_TEXT.splitlines():
    line = line.strip()
    if not line or line.startswith("#"):
        continue
    path, _, value = line.rpartition("\t")
    if not path:
        path, _, value = line.rpartition(" ")
    baseline[path.strip()] = int(value)

if MODE == "baseline":
    for path in sorted(current):
        print(f"{path}\t{current[path]}")
    print(
        f"# totals: {sum(current.values())} literal(s) across {sum(1 for v in current.values() if v)} file(s)",
        file=sys.stderr,
    )
    sys.exit(0)

failures = []
for path, count in sorted(current.items()):
    allowed = baseline.get(path)
    if allowed is None:
        if count:
            failures.append(f"{path}: {count} Chinese literal(s) in a file that is not in the baseline")
    elif count > allowed:
        failures.append(f"{path}: {count} Chinese literal(s) exceeds the baseline of {allowed}")
    elif count < allowed:
        print(
            f"ratchet: NOTE {path} dropped from {allowed} to {count} — run "
            "`./scripts/localize.sh baseline` to record the migration",
            file=sys.stderr,
        )
for path, allowed in sorted(baseline.items()):
    if path not in current and allowed:
        failures.append(f"{path}: baseline entry no longer exists (file renamed or deleted?)")

measured = sum(current.values())
budget = sum(baseline.values())
print("ratchet:            App/ + Widget/ + Utilities/ bare Chinese literals")
print(f"measured:           {measured} literal(s) in {sum(1 for v in current.values() if v)} file(s)")
print(f"baseline budget:    {budget} literal(s) in {sum(1 for v in baseline.values() if v)} file(s)")
if failures:
    for failure in failures:
        print(f"ratchet: FAILED — {failure}", file=sys.stderr)
    print(
        "ratchet: the gate is a ratchet, not zero-tolerance. Move the string into\n"
        "         Resources/Localizable.xcstrings (see docs/localization.md) instead of\n"
        "         raising the baseline.",
        file=sys.stderr,
    )
    sys.exit(1)
PY
}

cmd_ratchet() {
    run_ratchet "$LITERAL_BASELINE" check
    ok "no new bare Chinese literal was introduced in App/, Widget/ or Utilities/"
}

cmd_baseline() {
    info "Current bare Chinese literal counts (paste into LITERAL_BASELINE):"
    run_ratchet "" baseline
}

# ── verify: everything the gate must guarantee ───────────────────────

cmd_verify() {
    info "Verifying string catalog, project wiring and the literal ratchet…"
    cmd_catalog
    cmd_config
    cmd_ratchet
    ok "localization infrastructure is consistent"
}

case "${1:-verify}" in
    verify|--verify)
        cmd_verify
        ;;
    catalog|--catalog)
        cmd_catalog
        ;;
    config|--config)
        cmd_config
        ;;
    ratchet|--ratchet)
        cmd_ratchet
        ;;
    baseline|--baseline)
        cmd_baseline
        ;;
    regions|--regions)
        cmd_regions
        ;;
    help|-h|--help)
        # Print the comment header only (line 1 is the shebang, line 2 is `set`).
        awk 'NR > 2 { if ($0 ~ /^#/) { sub(/^# ?/, ""); print; next } if ($0 ~ /^[[:space:]]*$/) next; exit }' "$0" >&2
        ;;
    *)
        fail "Unknown command: $1 (expected verify, catalog, config, ratchet, baseline, regions, help)"
        ;;
esac
