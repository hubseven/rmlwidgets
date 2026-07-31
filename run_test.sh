#!/usr/bin/env bash
# Smoke-test the widget(s) in this repo by deploying, then playing back a
# real BAR replay through the installed engine and checking the resulting
# infolog for errors.
#
# Widgets only run inside the real, rendering `spring` client --
# spring-headless has no UI at all, so there is no way to exercise RmlUi
# widget code without a GUI process. Playing back an existing replay
# (rather than hosting a fresh skirmish) is deliberate: it's the fastest
# way to get *real* construction activity -- fusion/afus/t2-t3 labs/
# superweapons -- in front of the tracker's logic, without waiting on a
# live AI/bot game to build up an economy from scratch.
#
# Usage: run_test.sh [--timeout SECONDS] [DEMO_FILE]
# DEMO_FILE (default: most recent .sdfz under $DATA/demos): which replay to
# play back.
# --timeout (default 90s): how long to let playback run before killing it
# and inspecting the log -- long enough for widgets to load and early
# construction orders from the replay to execute, not long enough to sit
# through a whole match.
set -e
cd "$(dirname "$0")"

DATA="$HOME/.var/app/info.beyondallreason.bar/data"
TIMEOUT=90
DEMO_FILE=""

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="$2"; shift 2;;
    *) DEMO_FILE="$1"; shift 1;;
  esac
done

if [ -z "$DEMO_FILE" ]; then
  DEMO_FILE="$(ls -t "$DATA"/demos/*.sdfz 2>/dev/null | head -1)"
fi
if [ -z "$DEMO_FILE" ] || [ ! -f "$DEMO_FILE" ]; then
  echo "No demo file found (looked in $DATA/demos). Pass one explicitly: run_test.sh path/to/demo.sdfz" >&2
  exit 1
fi

./deploy.sh

# Engine version is auto-detected (newest engine/recoil_* dir), not
# hardcoded -- BAR auto-updates its engine, so this always plays back
# through whichever version is currently installed, same as a real player.
ENGINE_DIR="$(ls -dt "$DATA"/engine/recoil_*/ 2>/dev/null | head -1)"
ENGINE_DIR="${ENGINE_DIR%/}"
if [ -z "$ENGINE_DIR" ]; then
  echo "No BAR engine install found under $DATA/engine" >&2
  exit 1
fi

# Kill any stale spring process from a previous run before launching a new
# test (a leftover process holding the same infolog would give a false read).
pkill -f "$ENGINE_DIR/spring " 2>/dev/null || true
sleep 1

rm -f "$ENGINE_DIR/infolog.txt"

# spring doesn't reliably exit on `timeout`'s SIGTERM alone (observed it
# survive well past the deadline), so force a SIGKILL 5s later (-k) and
# also pkill on script exit for any belt-and-suspenders leftovers.
trap 'pkill -f "$ENGINE_DIR/spring " 2>/dev/null || true' EXIT

echo "Playing back $(basename "$DEMO_FILE") through $(basename "$ENGINE_DIR") for ${TIMEOUT}s..."
set +e
DISPLAY="${DISPLAY:-:1}" SPRING_DATADIR="$DATA" timeout -k 5 "$TIMEOUT" \
  "$ENGINE_DIR/spring" "$DEMO_FILE" > /dev/null 2>&1
set -e

INFOLOG="$ENGINE_DIR/infolog.txt"
if [ ! -f "$INFOLOG" ]; then
  echo "FAIL: no infolog.txt produced -- engine likely failed to launch" >&2
  exit 1
fi

# Errors attributable to the widget's own files (a broken require, a Lua
# runtime error inside the tracker, etc).
WIDGET_ERRORS=$(grep -iE "strategic_construction_tracker|manage_modal|tracked_units_store" "$INFOLOG" \
  | grep -iE "error|traceback|attempt to|nil value" || true)

# [RmlUi] "Could not get value from data variable" warnings are the exact
# class of log spam fixed in c6bd448/33e0a28 (unstable teams[] indices) --
# this is the one BAR-native RmlUi widget installed here, so any recurrence
# of this warning is almost certainly a regression of that bug.
RMLUI_WARNINGS=$(grep -i "\[RmlUi\] Could not get value" "$INFOLOG" || true)

if [ -n "$WIDGET_ERRORS" ] || [ -n "$RMLUI_WARNINGS" ]; then
  echo "FAIL: issues found in $INFOLOG"
  if [ -n "$WIDGET_ERRORS" ]; then
    echo "--- widget errors ---"
    echo "$WIDGET_ERRORS"
  fi
  if [ -n "$RMLUI_WARNINGS" ]; then
    echo "--- RmlUi data-binding warnings ($(echo "$RMLUI_WARNINGS" | wc -l) total, first 20) ---"
    echo "$RMLUI_WARNINGS" | head -20
  fi
  exit 1
fi

echo "PASS: no widget errors or RmlUi warnings in $(basename "$INFOLOG") after ${TIMEOUT}s playback"
