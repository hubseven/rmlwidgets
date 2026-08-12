#!/usr/bin/env bash
# Real-engine perf comparison for the Strategic Construction Tracker widget.
# Launches a skirmish on Full Metal Plate, gives every AI team a large mixed
# population of tracked buildings (10k combined by default), speeds up
# simulation, then diffs dbg_benchmark's Sim/Draw/Update timing with the
# widget on vs off at 7 checkpoints (sim-minutes 0,10,20,30,40,50,60)
# spanning a simulated 1-hour match, with periodic churn (destroy+replace)
# between checkpoints. Opens the real graphical `spring` client twice; run
# interactively, not in CI.
# Usage: perf_test.sh [--scenario NAME] [--timeout SECONDS]
# --scenario (default 1v1): which pair of skirmish_script_NAME.txt /
# zz_perf_bench_driver_NAME.lua files to use (e.g. "2v2"). "1v1" maps to the
# original unsuffixed skirmish_script.txt / zz_perf_bench_driver.lua.
# --timeout (default 5400 -- a safety cap sized for the observed worst-case:
# setspeed's requested 20x is CPU-bound in practice, and validation runs only
# achieved ~0.9-2.3x actual, i.e. up to ~4000s of wall-clock for a simulated
# 3600s/1hr match. The driver ends the match itself via quitforce once its
# final checkpoint completes, well before this is normally hit.)
set -e
cd "$(dirname "$0")"

DATA="$HOME/.var/app/info.beyondallreason.bar/data"
TIMEOUT=5400
SCENARIO=1v1
SCENARIO_DIR="$(cd "$(dirname "$0")/perf_scenario" && pwd)"

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="$2"; shift 2;;
    --scenario) SCENARIO="$2"; shift 2;;
    *) echo "Unknown argument: $1" >&2; exit 1;;
  esac
done

if [ "$SCENARIO" = "1v1" ]; then
  SCRIPT_FILE="$SCENARIO_DIR/skirmish_script.txt"
  DRIVER_SRC="$SCENARIO_DIR/zz_perf_bench_driver.lua"
  LABEL_SUFFIX=""
else
  SCRIPT_FILE="$SCENARIO_DIR/skirmish_script_$SCENARIO.txt"
  DRIVER_SRC="$SCENARIO_DIR/zz_perf_bench_driver_$SCENARIO.lua"
  LABEL_SUFFIX="-$SCENARIO"
fi

if [ ! -f "$SCRIPT_FILE" ]; then
  echo "Missing $SCRIPT_FILE" >&2
  exit 1
fi
if [ ! -f "$DRIVER_SRC" ]; then
  echo "Missing $DRIVER_SRC" >&2
  exit 1
fi

# Fail if a stray widget copy exists elsewhere, since that would make the "disabled" run inert.
STRAY_COPIES="$(find "$DATA/LuaUI" -iname "strategic_construction_tracker.lua" \
  -not -path "$DATA/LuaUI/RmlWidgets/strategic_construction_tracker/strategic_construction_tracker.lua" 2>/dev/null)"
if [ -n "$STRAY_COPIES" ]; then
  echo "FAIL: found stray copy(ies) of strategic_construction_tracker.lua outside the canonical RmlWidgets path -- these will keep the widget active during the 'disabled' run and silently invalidate the comparison:" >&2
  echo "$STRAY_COPIES" >&2
  echo "Remove them (they are not part of this repo/deploy.sh's managed output) and rerun." >&2
  exit 1
fi

./deploy.sh strategic_construction_tracker

ENGINE_DIR="$(ls -dt "$DATA"/engine/recoil_*/ 2>/dev/null | head -1)"
ENGINE_DIR="${ENGINE_DIR%/}"
if [ -z "$ENGINE_DIR" ]; then
  echo "No BAR engine install found under $DATA/engine" >&2
  exit 1
fi

DRIVER_DEST="$DATA/LuaUI/Widgets/$(basename "$DRIVER_SRC")"
TRACKER_DIR="$DATA/LuaUI/RmlWidgets/strategic_construction_tracker"
TRACKER_LUA="$TRACKER_DIR/strategic_construction_tracker.lua"
TRACKER_LUA_STASH="$TRACKER_DIR/strategic_construction_tracker.lua.perftest-disabled"

mkdir -p "$DATA/LuaUI/Widgets"
cp "$DRIVER_SRC" "$DRIVER_DEST"

cleanup() {
  pkill -f "$ENGINE_DIR/spring " 2>/dev/null || true
  rm -f "$DRIVER_DEST"
  if [ -f "$TRACKER_LUA_STASH" ]; then
    mv "$TRACKER_LUA_STASH" "$TRACKER_LUA"
  fi
}
trap cleanup EXIT

run_scenario() {
  local label="$1" expect_loaded="$2"
  pkill -f "$ENGINE_DIR/spring " 2>/dev/null || true
  sleep 1
  rm -f "$ENGINE_DIR/infolog.txt"

  echo "Running scenario ($label) for ${TIMEOUT}s..."
  set +e
  DISPLAY="${DISPLAY:-:1}" SPRING_DATADIR="$DATA" timeout -k 5 "$TIMEOUT" \
    "$ENGINE_DIR/spring" "$SCRIPT_FILE" > /dev/null 2>&1
  set -e

  local infolog="$ENGINE_DIR/infolog.txt"
  if [ ! -f "$infolog" ]; then
    echo "FAIL ($label): no infolog.txt produced -- engine likely failed to launch" >&2
    exit 1
  fi
  cp "$infolog" "$SCENARIO_DIR/infolog-$label$LABEL_SUFFIX.txt"
  echo "Saved $SCENARIO_DIR/infolog-$label$LABEL_SUFFIX.txt"

  # Confirm the widget actually loaded (or didn't), so a broken A/B setup fails loudly.
  if grep -q "Strategic Construction Tracker: Initializing widget" "$infolog"; then
    actually_loaded=1
  else
    actually_loaded=0
  fi
  if [ "$actually_loaded" -ne "$expect_loaded" ]; then
    echo "FAIL ($label): expected widget loaded=$expect_loaded but infolog shows loaded=$actually_loaded -- the enabled/disabled A/B is not valid, do not trust the diff below. Check for stray widget copies (see the pre-flight check above) or other interference." >&2
    exit 1
  fi
  echo "Verified ($label): widget loaded=$actually_loaded as expected"
}

echo "=== Run 1/2: widget ENABLED ==="
run_scenario enabled 1

echo "=== Run 2/2: widget DISABLED ==="
mv "$TRACKER_LUA" "$TRACKER_LUA_STASH"
run_scenario disabled 0
mv "$TRACKER_LUA_STASH" "$TRACKER_LUA"

echo
echo "=== dbg_benchmark comparison (Strategic Construction Tracker overhead) ==="
"$SCENARIO_DIR/parse_and_diff.sh" "$SCENARIO_DIR/infolog-enabled$LABEL_SUFFIX.txt" "$SCENARIO_DIR/infolog-disabled$LABEL_SUFFIX.txt"
