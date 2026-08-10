#!/usr/bin/env bash
# Runs all tests/unit and tests/perf .lua files with lua5.3, no BAR engine needed.
# Usage: tests/run_lua_tests.sh [--perf-only|--unit-only]
set -u
cd "$(dirname "$0")/.."

LUA="${LUA:-lua5.3}"
if ! command -v "$LUA" >/dev/null 2>&1; then
  echo "error: $LUA not found on PATH" >&2
  exit 1
fi

MODE="${1:-all}"

run_group() {
  local label="$1" dir="$2"
  local status=0
  for f in "$dir"/*_test.lua; do
    [ -e "$f" ] || continue
    echo "=== $label: $f ==="
    "$LUA" "$f"
    local rc=$?
    if [ "$rc" -ne 0 ]; then status=1; fi
    echo
  done
  return $status
}

overall=0

if [ "$MODE" != "--perf-only" ]; then
  run_group "unit" "tests/unit" || overall=1
fi

if [ "$MODE" != "--unit-only" ]; then
  run_group "perf" "tests/perf" || overall=1
fi

if [ "$overall" -ne 0 ]; then
  echo "One or more test files reported failures (see FAIL lines above)."
else
  echo "All test files passed."
fi

exit $overall
