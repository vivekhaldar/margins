#!/usr/bin/env bash
# Runs a fixed set of ⌘J thread messages through margins-cli and tallies edit vs reply-only answers.
#
#   scripts/eval-doc-first.sh [CLI] [OUTDIR] [providers...]
#
# Defaults: CLI=.build/debug/margins-cli, OUTDIR=build/verification/doc-first, providers: claude codex.
# Each run writes OUTDIR/<provider>-<n>.json (the plan) and .err (stderr). Point CLI at an older build
# to get the "before" numbers. Makes real model calls (tools off). Set CLAUDE_MODEL / CODEX_MODEL to pick a
# model when the CLI's default isn't available on your plan.
set -euo pipefail
cd "$(dirname "$0")/.."
CLI=${1:-.build/debug/margins-cli}
OUT=${2:-build/verification/doc-first}
shift $(( $# > 2 ? 2 : $# )) || true
PROVIDERS=("$@")
[ ${#PROVIDERS[@]} -eq 0 ] && PROVIDERS=(claude codex)
FIX=scripts/fixtures/doc-first
QUOTE="Larger batches raise throughput but also raise tail latency, so 64 is the largest batch that keeps p99 under our 120 ms budget at peak load."
mkdir -p "$OUT"

pids=()
for p in "${PROVIDERS[@]}"; do
  n=0
  while IFS= read -r msg; do
    n=$((n + 1))
    [ -z "$msg" ] && continue
    var=$(echo "$p" | tr '[:lower:]' '[:upper:]')_MODEL
    model_args=()
    [ -n "${!var:-}" ] && model_args=(--model "${!var}")
    "$CLI" edit "$p" ${model_args[@]+"${model_args[@]}"} --blocks "$FIX/blocks.json" --quote "$QUOTE" "$msg" >"$OUT/$p-$n.json" 2>"$OUT/$p-$n.err" &
    pids+=($!)
  done <"$FIX/messages.txt"
done
for pid in "${pids[@]}"; do wait "$pid" || true; done

python3 - "$OUT" "$FIX/messages.txt" "${PROVIDERS[@]}" <<'PY'
import json, sys, pathlib
out, messages, providers = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]).read_text().splitlines(), sys.argv[3:]
for p in providers:
    edits = replies = failed = 0
    print(f"\n{p}")
    for n, msg in enumerate(messages, 1):
        f = out / f"{p}-{n}.json"
        err = (out / f"{p}-{n}.err").read_text() if (out / f"{p}-{n}.err").exists() else ""
        guard = next((l.strip() for l in err.splitlines() if l.startswith("reply policy:")), "")
        try:
            plan = json.loads(f.read_text())
        except Exception:
            failed += 1
            print(f"  {msg[:44]:<46} FAILED {err.strip().splitlines()[-1:] }")
            continue
        kind = "edit" if plan["edits"] else "reply-only"
        edits += kind == "edit"; replies += kind == "reply-only"
        print(f"  {msg[:44]:<46} {kind:<10} edits={len(plan['edits'])} reply={len(plan['reply'])} chars {guard}")
    print(f"  total: {edits} edit, {replies} reply-only, {failed} failed")
PY
