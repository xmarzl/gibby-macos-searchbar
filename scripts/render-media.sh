#!/bin/bash
# Rendert alle README-Animationen neu nach docs/media/ (MP4, GIF hell/dunkel, gibby-tour.mp4). Dauer: etwa 4–6 Minuten.
# Baut einen Offscreen-Renderer aus den Quellen (Sources/GibbyCore, Sources/Gibby ohne main.swift) und
# docs/media/harness/. Startet keine App, öffnet kein Fenster, keine Bildschirmaufnahme. Nur erfundene Demo-Daten:
# HOME zeigt auf einen leeren Temp-Ordner (Config, Verlauf, synthetische Mails), keine echten Dateien, Kontakte,
# Mails oder Passwort-Manager. Schreibt nur nach docs/media/ und in $TMPDIR.
# Optional: MEDIA_ONLY=hero,calculator rendert nur diese Szenen (ohne gibby-tour.mp4).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/docs/media"
W="$(mktemp -d "${TMPDIR:-/tmp}/gibby-media.XXXXXX")"
trap 'rm -rf "$W"' EXIT
mkdir -p "$W/src" "$W/mod" "$W/home" "$OUT"

# Quellen der App kopieren; einzige Änderung: Rechte kommen aus der Demo statt aus TCC
find "$ROOT/Sources/Gibby" -name '*.swift' ! -path "$ROOT/Sources/Gibby/main.swift" -exec cp {} "$W/src/" \;
P="$W/src/Permissions.swift"
grep -q '^    var isGranted: Bool {$' "$P" || { echo "render-media: Permissions.swift hat sich geändert" >&2; exit 1; }
sed -i '' 's/^    var isGranted: Bool {$/    var isGranted: Bool { MediaDemo.granted(self) }\
    var systemGranted: Bool {/' "$P"

VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
cat > "$W/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.gibby.media</string>
<key>CFBundleName</key><string>gibby</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>CFBundleVersion</key><string>$VERSION</string>
</dict></plist>
PLIST

echo "render-media: baue GibbyCore"
swiftc -O -wmo -swift-version 6 -parse-as-library -module-name GibbyCore -emit-module -emit-module-path "$W/mod/GibbyCore.swiftmodule" \
  -emit-library -static -o "$W/libGibbyCore.a" "$ROOT"/Sources/GibbyCore/*.swift
echo "render-media: baue Renderer"
swiftc -O -swift-version 6 -suppress-warnings -module-name GibbyMedia -I "$W/mod" -L "$W" -lGibbyCore \
  "$W"/src/*.swift "$ROOT"/docs/media/harness/*.swift \
  -framework AppKit -framework Carbon -framework Contacts -framework AVFoundation \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$W/Info.plist" -o "$W/media"

if [ -z "${MEDIA_ONLY:-}" ]; then rm -f "$OUT"/*.gif "$OUT"/*.mp4; fi
echo "render-media: rendere nach docs/media"
cd "$W"
HOME="$W/home" CFFIXED_USER_HOME="$W/home" TZ=Europe/Berlin \
  perl -e 'alarm 1800; exec @ARGV' "$W/media" "$OUT" "$ROOT/Resources/Logo.png" -AppleLanguages '(en)' -AppleLocale en_US
ls -l "$OUT" | grep -E '\.(gif|mp4)$' | awk '{s+=$5} END {printf "render-media: %d Dateien, %.1f MB\n", NR, s/1048576}'
