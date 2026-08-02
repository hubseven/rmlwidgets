#!/usr/bin/env bash
# Runs every Layer-1 Lua test (tests/unit/*_test.lua, tests/perf/*_test.lua)
# under the system `lua5.3` interpreter and prints a pass/fail summary.
#
# No BAR install or engine is required -- these drive the widget's real
# .lua files against a mocked Spring/RmlUi/VFS environment (see
# tests/mocks/spring_env.lua). Zero external dependencies: no busted or
# luarocks are installed on this machine, so this is a small hand-rolled
# runner instead (see tests/support/asserts.lua).
#
# Caveat: the real BAR/Recoil engine embeds a Lua 5.1 fork with no
# standalone binary available here, so these run under PUC-Lua 5.3 instead.
# That's fine for what these tests target -- algorithmic/structural issues
# (unbounded array growth, O(n log n) sort cost per tick) -- not Lua-version
# quirks.
#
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
