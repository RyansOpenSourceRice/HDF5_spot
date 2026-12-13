#!/bin/sh
# Copyright 2026 Ryan
# SPDX-License-Identifier: Apache-2.0
#
# prove.sh - bounded, logged GNATprove run.
#
# Why this exists: an unbounded gnatprove invocation on the writer
# planner once grew a single proof process to ~15 GiB RSS and took the
# whole machine down (see DESIGN.md, "Why the writer proves without
# inlining"). This script keeps every run inside a hard address-space
# cap, samples the proof engines, and writes timestamped logs so an
# interrupted run can be resumed instead of restarted.
#
# Usage:
#   scripts/prove.sh            # flow + Silver, reusing sessions
#   scripts/prove.sh --clean    # discard sessions first
#   scripts/prove.sh --flow     # flow analysis only
#
# Environment:
#   PROVE_ADDRESS_SPACE_KB  hard cap per tool (default 8388608 = 8 GiB)
#   PROVE_SAMPLE_SECONDS    sampling interval (default 2)
#
# Logs land in proof/logs/ (gitignored).

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

CAP_KB="${PROVE_ADDRESS_SPACE_KB:-8388608}"
SAMPLE="${PROVE_SAMPLE_SECONDS:-2}"

mkdir -p proof/logs
STAMP="$(date +%Y%m%d-%H%M%S)"

CLEAN=0
FLOW=0
for arg in "$@"; do
  case "$arg" in
    --clean) CLEAN=1 ;;
    --flow)  FLOW=1 ;;
    *) echo "usage: $0 [--clean] [--flow]" >&2; exit 2 ;;
  esac
done

if [ "$CLEAN" -eq 1 ]; then
  rm -rf obj/gnatprove
fi

# ---- engine sampler: peak RSS across the proof toolchain ----------
sample() {
  peak=0
  while :; do
    # Project-scoped: an unrelated proof job on the same machine must
    # not inflate this repository's peak. Engine processes carry the
    # project root in their absolute paths.
    now=$(ps -eo rss=,args= 2>/dev/null \
      | grep -E "gnat2why|gnatwhy3|why3server|gnatprove" \
      | grep -F "$ROOT" \
      | grep -v grep | awk '{s += $1} END {print s + 0}')
    [ "$now" -gt "$peak" ] && peak="$now"
    printf '%s %s\n' "$(date +%s)" "$now" >> "$MEM"
    sleep "$SAMPLE"
  done
}
MEM="proof/logs/silver-$STAMP.mem"
sample &
SAMPLER=$!
trap 'kill "$SAMPLER" 2>/dev/null' EXIT INT TERM

# ---- proof ---------------------------------------------------------
LOG="proof/logs/silver-$STAMP.log"
status=0

run() {
  label="$1"; shift
  echo "== $label" | tee -a "$LOG"
  # Hard cap: if formula generation runs away, the tool dies with
  # ENOMEM inside this subshell instead of exhausting system RAM.
  out="$ROOT/proof/logs/.run-$label.out"
  (
    ulimit -v "$CAP_KB" 2>/dev/null || true
    alr exec -- gnatprove -P hdf5_spot.gpr "$@" 2>&1
  ) > "$out" 2>&1
  # Capture the status before teeing: in a pipeline the status would
  # be tee's, which is always 0 and would hide a failed proof.
  rc=$?
  tee -a "$LOG" < "$out"
  rm -f "$out"
  if [ "$rc" -ne 0 ]; then status="$rc"; fi
  return "$rc"
}

# Command-line switches REPLACE the project's Proof_Switches, so every
# bound and --no-loop-unrolling must be repeated here. Omitting them is
# what let an unbounded run reach ~15 GiB RSS.
BOUNDS='--steps=20000 --ce-steps=1000 --timeout=10 --memlimit=2000 --no-loop-unrolling'

run "flow" --mode=flow

if [ "$FLOW" -eq 0 ]; then
  # shellcheck disable=SC2086
  run "silver" \
    --mode=silver \
    --level=2 \
    --checks-as-errors=on \
    --warnings=continue \
    $BOUNDS
fi

kill "$SAMPLER" 2>/dev/null
wait "$SAMPLER" 2>/dev/null
trap - EXIT INT TERM

peak_kb=$(awk '{if ($2 > m) m = $2} END {print m + 0}' "$MEM" 2>/dev/null)
echo "peak engine RSS: $((peak_kb / 1024)) MiB" | tee -a "$LOG"
echo "log: $LOG" | tee -a "$LOG"
echo "memory samples: $MEM" | tee -a "$LOG"

exit "$status"
