#!/usr/bin/env bash
# Reads Sim/Draw/Update timing from two infologs at each of the driver's checkpoints
# (sim-minutes 0,10,20,30,40,50,60 by default) and prints an enabled-vs-disabled diff per
# checkpoint, so a cost trend across the simulated match is visible, not just one snapshot.
# Usage: parse_and_diff.sh infolog-enabled.txt infolog-disabled.txt
set -eu

ENABLED_LOG="${1:?usage: parse_and_diff.sh <enabled-infolog> <disabled-infolog>}"
DISABLED_LOG="${2:?usage: parse_and_diff.sh <enabled-infolog> <disabled-infolog>}"

# Prints "<sim-minute> <phase> <ms>" for the last Sim/Draw/Update line seen before each
# checkpoint's BENCH STOP marker -- dbg_benchmark dumps its stats immediately after each STOP
# toggle, so this pairs each dump with the checkpoint that triggered it.
extract_checkpoints() {
  local log="$1"
  local current_minute=""
  while IFS= read -r line; do
    if [[ "$line" =~ PERF_DRIVER:\ checkpoint\ [0-9]+/[0-9]+\ \(t=([0-9]+)\ sim-min\)\ BENCH\ STOP ]]; then
      current_minute="${BASH_REMATCH[1]}"
    elif [ -n "$current_minute" ] && [[ "$line" =~ (Sim|Draw|Update)\ [0-9]+\ frames,\ ([0-9.]+)ms\ per\ frame ]]; then
      echo "$current_minute ${BASH_REMATCH[1]} ${BASH_REMATCH[2]}"
    fi
  done < "$log"
}

declare -A ENABLED_VALS DISABLED_VALS
declare -a MINUTES_SEEN=()
while read -r minute phase ms; do
  ENABLED_VALS["$minute,$phase"]="$ms"
  if [[ ! " ${MINUTES_SEEN[*]:-} " =~ " $minute " ]]; then
    MINUTES_SEEN+=("$minute")
  fi
done < <(extract_checkpoints "$ENABLED_LOG")
while read -r minute phase ms; do
  DISABLED_VALS["$minute,$phase"]="$ms"
  if [[ ! " ${MINUTES_SEEN[*]:-} " =~ " $minute " ]]; then
    MINUTES_SEEN+=("$minute")
  fi
done < <(extract_checkpoints "$DISABLED_LOG")

if [ "${#MINUTES_SEEN[@]}" -eq 0 ]; then
  echo "No dbg_benchmark checkpoint stats found in either log. Check for 'PERF_DRIVER: checkpoint' and 'Benchmark complete' lines." >&2
  exit 1
fi

# Sort minute marks numerically (associative-array iteration order is unspecified).
IFS=$'\n' MINUTES_SORTED=($(sort -n <<<"${MINUTES_SEEN[*]}")); unset IFS

any_missing=0
for minute in "${MINUTES_SORTED[@]}"; do
  echo "=== t=${minute} sim-min ==="
  for phase in Sim Draw Update; do
    e="${ENABLED_VALS[$minute,$phase]:-}"
    d="${DISABLED_VALS[$minute,$phase]:-}"
    if [ -z "$e" ] || [ -z "$d" ]; then
      echo "  $phase: could not find dbg_benchmark stats (enabled='$e' disabled='$d')"
      any_missing=1
      continue
    fi
    awk -v phase="$phase" -v e="$e" -v d="$d" 'BEGIN {
      delta = e - d
      pct = (d > 0) ? (delta / d) * 100 : 0
      printf "  %-6s enabled=%.3fms/frame  disabled=%.3fms/frame  delta=%+.3fms  (%+.1f%%)\n", phase, e, d, delta, pct
    }'
  done
done

if [ "$any_missing" -eq 1 ]; then
  echo
  echo "Some checkpoints/phases had no dbg_benchmark output in one of the logs." >&2
fi
