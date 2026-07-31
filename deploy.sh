#!/usr/bin/env bash
# Deploy a widget from this repo into the BAR (flatpak) game data dir.
# Usage: deploy.sh [WIDGET_NAME]
#
# LuaUI/rmlwidgets (top-level, NOT any engine/<version>/luaui/rmlwidgets) is
# the real widget source location Recoil's VFS resolves raw LuaUI content
# from -- it's shared across engine versions, so this never needs to know
# which engine version BAR currently has selected/installed. The
# per-engine-version engine/<version>/luaui/rmlwidgets dirs that also exist
# only hold runtime state written by the game itself (e.g.
# enabled_presets.txt), never widget source, and are never deploy targets.
#
# WIDGET_NAME (default: every top-level dir in this repo that looks like a
# widget, i.e. contains a <dir>/<dir>.rml): which single widget to deploy,
# e.g. strategic_construction_tracker.
set -e
cd "$(dirname "$0")"

DATA="$HOME/.var/app/info.beyondallreason.bar/data"
DEST_ROOT="$DATA/LuaUI/rmlwidgets"

deploy_one() {
  local name="$1"
  if [ ! -f "$name/$name.rml" ]; then
    echo "Not a widget dir (no $name/$name.rml): $name" >&2
    exit 1
  fi
  mkdir -p "$DEST_ROOT/$name"
  rsync -a --delete "$name/" "$DEST_ROOT/$name/"
  echo "$name deployed to $DEST_ROOT/$name"
}

if [ -n "$1" ]; then
  deploy_one "$1"
else
  for dir in */; do
    name="${dir%/}"
    [ -f "$name/$name.rml" ] || continue
    deploy_one "$name"
  done
fi
