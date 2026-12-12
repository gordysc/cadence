#!/usr/bin/env bash
# Builds Cadence, installs it to /Applications (or ~/Applications), and opens it.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh

dest=/Applications
if [[ ! -w $dest ]]; then
    dest="$HOME/Applications"
    mkdir -p "$dest"
fi

# Quit a running copy first so the bundle can be replaced.
if pgrep -x Cadence >/dev/null; then
    osascript -e 'tell application id "local.cadence.Cadence" to quit' 2>/dev/null || pkill -x Cadence || true
    sleep 1
fi

rm -rf "$dest/Cadence.app"
cp -R build/Cadence.app "$dest/"
echo "Installed $dest/Cadence.app"
open "$dest/Cadence.app"
