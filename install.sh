#!/bin/bash
# Builds ChromeScope, backs up an existing /Applications/ChromeScope.app to ~/Backups with a dated name and
# installs the new build to /Applications. It only launches the app when called with --launch.
set -euo pipefail
cd "$(dirname "$0")"
NAME=ChromeScope
DEST=/Applications/$NAME.app
BACKUPS="$HOME/Backups"
LAUNCH=0
[[ "${1:-}" == "--launch" ]] && LAUNCH=1

./build.sh

# quit a running copy politely (never by name)
if [[ -d "$DEST" ]]; then
  PIDS=$(lsof -t "$DEST/Contents/MacOS/$NAME" 2>/dev/null || true)
  if [[ -n "$PIDS" ]]; then
    osascript -e "tell application id \"local.dan.$NAME\" to quit" >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do
      STILL=""; for p in $PIDS; do kill -0 "$p" 2>/dev/null && STILL=1; done
      [[ -z "$STILL" ]] && break; sleep 0.25
    done
  fi
  mkdir -p "$BACKUPS"
  BAK="$BACKUPS/$NAME-$(date +%Y-%m-%d-%H%M%S).app"
  cp -R "$DEST" "$BAK"
  echo "Backed up existing app to $BAK"
  rm -rf "$DEST"
fi

cp -R build/$NAME.app "$DEST"
echo "Installed $DEST"
if [[ $LAUNCH == 1 ]]; then open "$DEST"; echo "Launched."; else echo "Not launched (pass --launch to start it)."; fi
