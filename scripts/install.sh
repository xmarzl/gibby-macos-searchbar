#!/bin/bash
# Baut gibby, kopiert es nach ~/Applications/gibby.app und startet es.
set -euo pipefail
cd "$(dirname "$0")/.."

./scripts/build-app.sh >/dev/null
mkdir -p "$HOME/Applications"
pkill -x Gibby 2>/dev/null || true
for _ in 1 2 3 4 5 6 7 8 9 10; do pgrep -x Gibby >/dev/null || break; sleep 0.3; done
rm -rf "$HOME/Applications/gibby.app"
ditto build/gibby.app "$HOME/Applications/gibby.app"
open "$HOME/Applications/gibby.app"
echo "$HOME/Applications/gibby.app"
