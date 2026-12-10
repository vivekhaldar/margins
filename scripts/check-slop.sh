#!/usr/bin/env bash
# Mechanical desloppify gate for Margins (Swift + embedded JS).
# Exits 0 when clean, 1 with agent-actionable remediation output when issues exist.
# Usage: scripts/check-slop.sh [--fast]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROFILE="objective"
if [[ "${1:-}" == "--fast" ]]; then
  PROFILE="ci"
fi

if command -v desloppify >/dev/null 2>&1; then
  DESLOP=(desloppify)
elif command -v uvx >/dev/null 2>&1; then
  DESLOP=(uvx --offline desloppify)
else
  echo "error: neither desloppify nor uvx is installed; install desloppify or uv to run the quality gate." >&2
  exit 2
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cd "$ROOT"
"${DESLOP[@]}" --lang swift --exclude .build --exclude build scan --path . --profile "$PROFILE" --state "$TMP/swift.json" >/dev/null 2>&1
"${DESLOP[@]}" --lang javascript --exclude .build --exclude build scan --path . --profile "$PROFILE" --state "$TMP/js.json" >/dev/null 2>&1

python3 - "$TMP/swift.json" "$TMP/js.json" << 'PY'
import json, sys

# Known non-secret identifiers/test fixtures flagged by desloppify's secret-name heuristic.
ALLOWED_SECURITY = {
    ("Sources/MarginsShared/SyncController.swift", "Hardcoded secret in variable 'clientSecretAccount'"),
    ("Tests/MarginsSelfTest/OAuthAndWatcherTests.swift", "Hardcoded secret in variable 'clientSecret'"),
    ("Tests/MarginsSelfTest/OAuthAndWatcherTests.swift", "Hardcoded secret in variable 'newStartPageToken'"),
    ("Tests/MarginsSelfTest/AmpTests.swift", "Hardcoded secret in variable 'ampSecret'"),
}
# Expected noise for <script>-loaded browser files without ES module imports.
IGNORED_JS_DETECTORS = {"orphaned", "test_coverage", "stale_exclude"}

failures = []
scores = []
for lang, path in (("Swift", sys.argv[1]), ("JavaScript", sys.argv[2])):
    data = json.load(open(path))
    scores.append(f"{lang} {data.get('objective_score', 0):.1f}/100")
    for item in (data.get("work_items") or {}).values():
        if item.get("status") != "open":
            continue
        det = item.get("detector", "")
        file_ = item.get("file", "")
        summary = item.get("summary", "").strip()
        if det == "security" and (file_, summary) in ALLOWED_SECURITY:
            continue
        if lang == "JavaScript" and det in IGNORED_JS_DETECTORS:
            continue
        failures.append((lang, det, file_, summary))

if failures:
    print(f"SLOP GATE FAILED ({', '.join(scores)}) — {len(failures)} actionable issue(s):", file=sys.stderr)
    for lang, det, file_, summary in sorted(failures):
        print(f"  - [{lang}/{det}] {file_}: {summary}", file=sys.stderr)
    print("\nFix the issues above and re-run scripts/check-slop.sh before committing or pushing.", file=sys.stderr)
    sys.exit(1)

print(f"SLOP GATE PASSED ({', '.join(scores)})")
PY
