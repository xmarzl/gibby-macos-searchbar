#!/bin/bash
# Prüft das gebaute Bundle: gültige Signatur, Hardened Runtime, genau die erlaubten Entitlements.
# Exit 0 = in Ordnung, 1 = Fehler. Aufruf: scripts/check-signing.sh [Pfad zur App]
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/gibby.app}"
fail() { echo "FAIL: $*" >&2; exit 1; }

[ -d "$APP" ] || fail "$APP fehlt"
codesign --verify --strict "$APP" 2>/dev/null || fail "Signatur ungültig"
INFO="$(codesign -d --verbose=4 "$APP" 2>&1)"
grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$INFO" || fail "Hardened Runtime fehlt"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
codesign -d --entitlements - --xml "$APP" > "$TMP/e.plist" 2>/dev/null || fail "Entitlements nicht lesbar"
plutil -convert xml1 "$TMP/e.plist" 2>/dev/null || fail "Entitlements kein Plist"
KEYS="$(grep -o '<key>[^<]*</key>' "$TMP/e.plist" | sed 's/<[^>]*>//g' | sort | tr '\n' ' ')"
WANT="com.apple.security.automation.apple-events com.apple.security.personal-information.addressbook "
[ "$KEYS" = "$WANT" ] || fail "Entitlements: '$KEYS' statt '$WANT'"
for k in com.apple.security.automation.apple-events com.apple.security.personal-information.addressbook; do
  grep -A1 "<key>$k</key>" "$TMP/e.plist" | grep -q '<true/>' || fail "$k nicht true"
done
echo "OK: $APP (runtime, Entitlements: $KEYS)"
