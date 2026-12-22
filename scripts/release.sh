#!/bin/bash
# Nutzung: scripts/release.sh X.Y.Z [--dry-run] [--force] [--ohne-sperrliste]
# Ablauf, bricht bei jedem Fehler vor dem Zip ab (Exit != 0, Meldung auf stderr):
#  a) Version prüfen: muss größer als VERSION sein (--force erlaubt gleich/kleiner).
#  b) swift build -c release, Selftests core/calc/config/files, gibby-bench, Sperrwort-Grep
#     (Muster aus ~/.config/gibby-signing/sperrliste.txt, eine Regex je Zeile; --ohne-sperrliste überspringt).
#  c) build-app.sh, check-signing.sh, check-window.sh (VERSION steht dafür vorübergehend auf X.Y.Z).
#  d) VERSION und README-Versionsstellen setzen (mindestens 3 Ersetzungen), Zip und .sha256 unter releases/X.Y.Z
#     anlegen, ältere Release-Ordner per git rm -r entfernen (releases/README.md bleibt).
#  e) Zusammenfassung. Kein Commit, kein Push.
# --dry-run: nur a) bis c), danach unverändert; meldet, was d) tun würde.
# Bei Abbruch werden VERSION, README.md, der neue Release-Ordner und entfernte Ordner zurückgesetzt.
set -euo pipefail
cd "$(dirname "$0")/.."

die() { echo "release: $*" >&2; exit 1; }
VRE='^[0-9]+(\.[0-9]+)*$'

V="" DRY=0 FORCE=0 NOLIST=0
for arg in "$@"; do
  case "$arg" in
    --dry-run) DRY=1 ;;
    --force) FORCE=1 ;;
    --ohne-sperrliste) NOLIST=1 ;;
    *) [ -z "$V" ] || { echo "Nutzung: $0 X.Y.Z [--dry-run] [--force] [--ohne-sperrliste]" >&2; exit 2; }; V="$arg" ;;
  esac
done
[[ "$V" =~ $VRE ]] || { echo "Nutzung: $0 X.Y.Z [--dry-run] [--force] [--ohne-sperrliste]" >&2; exit 2; }

# Vergleicht zwei Versionen numerisch, gibt -1, 0 oder 1 aus.
vercmp() {
  local IFS=. i a b
  local -a x=($1) y=($2)
  for ((i = 0; i < ${#x[@]} || i < ${#y[@]}; i++)); do
    a=$((10#${x[i]:-0})) b=$((10#${y[i]:-0}))
    ((a > b)) && { echo 1; return; }
    ((a < b)) && { echo -1; return; }
  done
  echo 0
}

# a) Version
OLD="$(tr -d '[:space:]' < VERSION)"
[[ "$OLD" =~ $VRE ]] || die "VERSION enthält keine gültige Version: '$OLD'"
if [ "$(vercmp "$V" "$OLD")" != 1 ] && [ "$FORCE" = 0 ]; then
  die "Version $V ist nicht größer als die aktuelle $OLD (absichtlich? dann --force)"
fi

# Zurücksetzen bei Abbruch (und im Trockenlauf immer)
BACKUP="$(mktemp -d)"
cp VERSION README.md "$BACKUP/"
OUT="releases/$V"
NEWDIR=0; [ -e "$OUT" ] || NEWDIR=1
REMOVED=()
DONE=0
restore() {
  local rc=$?
  if [ "$DONE" = 0 ]; then
    cp "$BACKUP/VERSION" "$BACKUP/README.md" .
    [ "$NEWDIR" = 1 ] && rm -rf "$OUT"
    for d in ${REMOVED[@]+"${REMOVED[@]}"}; do git checkout -q HEAD -- "$d" 2>/dev/null || true; done
    [ "$rc" = 0 ] || echo "release: abgebrochen, VERSION und README.md zurückgesetzt" >&2
  fi
  rm -rf "$BACKUP"
}
trap restore EXIT

# b) Build, Selftests, Bench, Sperrwörter
echo "== swift build -c release"
swift build -c release >/dev/null || die "swift build fehlgeschlagen"
BIN="$(swift build -c release --show-bin-path)"
for m in core calc config files; do
  echo "== selftest $m"
  "$BIN/gibby-selftest" "$m" >"$BACKUP/selftest.log" || { grep '^FAIL' "$BACKUP/selftest.log" >&2 || true; die "Selftest $m fehlgeschlagen"; }
done
echo "== gibby-bench"
"$BIN/gibby-bench" >/dev/null || die "gibby-bench fehlgeschlagen (p99 zu hoch)"

LIST="$HOME/.config/gibby-signing/sperrliste.txt"
if [ "$NOLIST" = 1 ]; then
  echo "WARNUNG: Sperrwort-Prüfung übersprungen (--ohne-sperrliste)" >&2
else
  [ -s "$LIST" ] || die "Sperrliste $LIST fehlt oder ist leer (überspringen nur mit --ohne-sperrliste)"
  echo "== Sperrwort-Grep"
  set +e
  git grep -n -i -I --untracked -f "$LIST" -- . ':!LICENSE.md' >&2
  rc=$?
  set -e
  [ "$rc" = 1 ] || die "Sperrwort-Grep: Treffer oder Fehler (exit $rc)"
fi

# c) App bauen und prüfen (mit neuer Version im Bundle)
echo "$V" > VERSION
echo "== build-app.sh"
./scripts/build-app.sh >/dev/null || die "build-app.sh fehlgeschlagen"
echo "== check-signing.sh"
./scripts/check-signing.sh build/gibby.app >/dev/null || die "check-signing.sh fehlgeschlagen"
echo "== check-window.sh"
./scripts/check-window.sh >/dev/null || die "check-window.sh fehlgeschlagen"

# d) README-Versionsstellen: Badge, releases-Links, Zip-Dateinamen
O="${OLD//./\\.}"
PAT="(version-|Version |releases/|gibby-)$O([^0-9.]|\.zip|$)"
COUNT="$(grep -oE "$PAT" README.md | wc -l | tr -d ' ')" || true
[ "$COUNT" -ge 3 ] || die "README.md: nur $COUNT Versionsstellen für $OLD gefunden (mindestens 3 nötig)"
OLDDIRS=()
for d in releases/*/; do
  n="$(basename "$d")"
  [[ "$n" =~ $VRE ]] && [ "$n" != "$V" ] && OLDDIRS+=("releases/$n")
done

if [ "$DRY" = 1 ]; then
  echo "== Trockenlauf bestanden. Echter Lauf würde:"
  echo "   VERSION $OLD -> $V, README.md: $COUNT Stellen ersetzen"
  echo "   $OUT/gibby-$V.zip und .sha256 anlegen"
  echo "   entfernen: ${OLDDIRS[*]:-nichts}"
  exit 0
fi

sed -E "s#$PAT#\1$V\2#g" README.md > "$BACKUP/README.new"
NEWCOUNT="$(grep -oE "(version-|Version |releases/|gibby-)${V//./\\.}([^0-9.]|\.zip|$)" "$BACKUP/README.new" | wc -l | tr -d ' ')" || true
[ "$NEWCOUNT" -ge "$COUNT" ] || die "README.md: Ersetzung unvollständig ($NEWCOUNT von $COUNT)"
cat "$BACKUP/README.new" > README.md

mkdir -p "$OUT"
rm -f "$OUT/gibby-$V.zip" "$OUT/gibby-$V.zip.sha256"
ditto -c -k --norsrc --keepParent build/gibby.app "$OUT/gibby-$V.zip"
(cd "$OUT" && shasum -a 256 "gibby-$V.zip" > "gibby-$V.zip.sha256")
for d in ${OLDDIRS[@]+"${OLDDIRS[@]}"}; do
  REMOVED+=("$d")
  git rm -r -q --ignore-unmatch -- "$d"
  rm -rf "$d"
done
DONE=1

# e) Zusammenfassung
HASH="$(cut -c1-16 "$OUT/gibby-$V.zip.sha256")"
echo "== Release $V fertig"
echo "   Zip:  $OUT/gibby-$V.zip"
echo "   Hash: $HASH..."
echo "   README: $COUNT Stellen, entfernt: ${OLDDIRS[*]:-nichts}"
echo "   Weiter von Hand: git add -A, commit, push"
