#!/bin/bash
# Prüft README.md: alle relativen Links und Bilder (Markdown, <img src>, <source srcset>, <a href>) existieren.
# Meldet die Größe von docs/media (Grenze 40 MB) und prüft die Mediendateien auf Klartext-Spuren
# (/Users/, Benutzername, Rechnername, optional Sperrwörter aus ~/.config/gibby-signing/sperrliste.txt).
# Exit 0 = alles gut.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
fail=0
links=$( { grep -oE '\]\([^)#][^)]*\)' README.md | sed -E 's/^\]\(([^) ]*).*/\1/'
           grep -oE '(src|srcset|href)="[^"]+"' README.md | sed -E 's/^[a-z]+="([^"]*)"/\1/'; } \
         | grep -vE '^(https?:|mailto:|#)' | sed 's/#.*//' | sort -u)
n=0
for l in $links; do
  n=$((n + 1))
  [ -e "$l" ] || { echo "fehlt: $l"; fail=1; }
done
echo "check-readme: $n relative Links/Bilder geprüft"
bytes=$(find docs/media -type f \( -name '*.gif' -o -name '*.mp4' \) -exec stat -f %z {} + | awk '{s+=$1} END {print s+0}')
echo "check-readme: docs/media $(awk -v b="$bytes" 'BEGIN {printf "%.1f", b/1048576}') MB (Grenze 40 MB)"
[ "$bytes" -le $((40 * 1024 * 1024)) ] || { echo "docs/media über 40 MB"; fail=1; }
for f in docs/media/*.gif docs/media/*.mp4; do
  [ -e "$f" ] || continue
  s=$(( $(stat -f %z "$f") ))
  case "$f" in *.gif) [ "$s" -le $((2 * 1024 * 1024)) ] || { echo "GIF über 2 MB: $f"; fail=1; } ;; esac
done
# Klartext-Spuren in den Mediendateien
pat="/Users/|$(id -un)|$(scutil --get LocalHostName 2>/dev/null || hostname -s)|$(hostname -s)"
if strings -a docs/media/*.gif docs/media/*.mp4 | grep -i -E -q "$pat"; then echo "Mediendateien enthalten Pfad, Benutzer- oder Rechnername"; fail=1; fi
L="$HOME/.config/gibby-signing/sperrliste.txt"
if [ -f "$L" ] && strings -a docs/media/*.gif docs/media/*.mp4 | grep -i -q -f "$L"; then echo "Mediendateien enthalten ein Sperrwort"; fail=1; fi
[ $fail -eq 0 ] && echo "check-readme: ok"
exit $fail
