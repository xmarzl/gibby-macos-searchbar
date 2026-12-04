#!/bin/bash
# Nutzung: scripts/release.sh X.Y.Z
# Schreibt VERSION, baut die App, legt releases/X.Y.Z/gibby-X.Y.Z.zip samt .sha256 an.
set -euo pipefail
cd "$(dirname "$0")/.."

V="${1:-}"
[[ "$V" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { echo "Nutzung: $0 X.Y.Z" >&2; exit 2; }

echo "$V" > VERSION
./scripts/build-app.sh >/dev/null
OUT="releases/$V"
mkdir -p "$OUT"
rm -f "$OUT/gibby-$V.zip" "$OUT/gibby-$V.zip.sha256"
ditto -c -k --norsrc --keepParent build/gibby.app "$OUT/gibby-$V.zip"
(cd "$OUT" && shasum -a 256 "gibby-$V.zip" > "gibby-$V.zip.sha256")
echo "$OUT/gibby-$V.zip"
