#!/bin/bash
# Baut build/gibby.app aus dem SwiftPM-Release-Build und signiert mit Hardened Runtime und Resources/gibby.entitlements.
# Die Version kommt aus der Datei VERSION.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="$(tr -d '[:space:]' < VERSION)"
swift build -c release --product Gibby
BIN="$(swift build -c release --show-bin-path)/Gibby"
APP=build/gibby.app

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Gibby"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns Resources/Logo.png "$APP/Contents/Resources/"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$VERSION" "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist" >/dev/null
# Stabile Signatur, falls das lokale Zertifikat da ist: erteilte Rechte überleben Updates.
IDENTITY="${GIBBY_SIGN_IDENTITY:-gibby Signing}"
# Hardened Runtime auch ad-hoc: keine eingeschleusten Bibliotheken (DYLD_*), kein Debugger-Zugriff.
SIGN=(codesign --force --options runtime --entitlements Resources/gibby.entitlements)
if security find-identity -v -p codesigning 2>/dev/null | grep -q "\"$IDENTITY\""; then
  "${SIGN[@]}" --sign "$IDENTITY" "$APP"
else
  echo "Zertifikat '$IDENTITY' fehlt, signiere ad-hoc" >&2
  "${SIGN[@]}" --sign - "$APP"
fi
echo "$APP"
