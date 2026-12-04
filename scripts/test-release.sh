#!/bin/bash
# Prüft die Logik von scripts/release.sh in einem temporären Klon unter $TMPDIR, ohne echten Build und ohne echtes
# Release: swift, Selftests, Bench, build-app.sh, check-signing.sh und check-window.sh sind dort Attrappen, HOME zeigt
# auf einen Testordner (eigene Sperrliste). Das echte Repo bleibt unverändert. Exit 0 = alles gut.
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="${TMPDIR:-/tmp}/gibby-test-release"
rm -rf "$WORK"
mkdir -p "$WORK/bin" "$WORK/fakebin" "$WORK/home/.config/gibby-signing"
trap 'rm -rf "$WORK"' EXIT
FAILS=0
ok()   { echo "ok   $*"; }
bad()  { echo "FAIL $*" >&2; FAILS=$((FAILS + 1)); }

# Attrappen
cat > "$WORK/bin/swift" <<'SH'
#!/bin/bash
for a in "$@"; do [ "$a" = --show-bin-path ] && { echo "$FAKEBIN"; exit 0; }; done
exit "${FAKE_SWIFT_RC:-0}"
SH
printf '#!/bin/bash\nexit "${FAKE_SELFTEST_RC:-0}"\n' > "$WORK/fakebin/gibby-selftest"
printf '#!/bin/bash\nexit 0\n' > "$WORK/fakebin/gibby-bench"
chmod +x "$WORK/bin/swift" "$WORK/fakebin/"*
export FAKEBIN="$WORK/fakebin" PATH="$WORK/bin:$PATH" HOME="$WORK/home"
LIST="$HOME/.config/gibby-signing/sperrliste.txt"
echo 'zz-gesperrt-zz' > "$LIST"

# Klon mit aktuellem release.sh und Attrappen-Skripten (skip-worktree, damit git status sauber bleibt)
R="$WORK/repo"
git clone -q "$ROOT" "$R" || { echo "Klon fehlgeschlagen" >&2; exit 1; }
cp "$ROOT/scripts/release.sh" "$R/scripts/release.sh"
printf '#!/bin/bash\ncd "$(dirname "$0")/.."\nmkdir -p build/gibby.app/Contents\ncp VERSION build/gibby.app/Contents/V\n' > "$R/scripts/build-app.sh"
printf '#!/bin/bash\nexit "${FAKE_SIGN_RC:-0}"\n' > "$R/scripts/check-signing.sh"
printf '#!/bin/bash\nexit 0\n' > "$R/scripts/check-window.sh"
(cd "$R" && git update-index --skip-worktree scripts/release.sh scripts/build-app.sh scripts/check-signing.sh scripts/check-window.sh)
OLD="$(tr -d '[:space:]' < "$R/VERSION")"

snap() { (cd "$R" && git status --porcelain && cat VERSION && shasum README.md && ls releases); }
run()  { "$R/scripts/release.sh" "$@" >"$WORK/out" 2>"$WORK/err"; }
CLEAN="$(snap)"
same() { [ "$(snap)" = "$CLEAN" ]; }
[ -z "$(cd "$R" && git status --porcelain)" ] || bad "Klon nicht sauber"

# a) Versionsvergleich (numerisch)
IFS=. read -r MA MI PA <<<"$OLD"
LOWER="$MA.$MI.$((${PA:-0} - 1))"; [ "${PA:-0}" -gt 0 ] || LOWER="$MA.$((MI - 1)).99"
HIGHER_NUM="$MA.$MI.$((${PA:-0} + 10))"   # z. B. 0.13.15 > 0.13.5 (als Text wäre es kleiner)
if run "$OLD" --dry-run; then bad "gleiche Version akzeptiert"; else grep -q "nicht größer" "$WORK/err" && ok "gleiche Version abgelehnt" || bad "Meldung fehlt"; fi
if run "$LOWER" --dry-run; then bad "kleinere Version akzeptiert"; else ok "kleinere Version $LOWER abgelehnt"; fi
run "$HIGHER_NUM" --dry-run && ok "größere Version $HIGHER_NUM akzeptiert" || bad "$HIGHER_NUM abgelehnt: $(cat "$WORK/err")"
run "$LOWER" --dry-run --force && ok "--force erlaubt kleinere Version" || bad "--force wirkt nicht"
grep -q "würde" "$WORK/out" && ok "Trockenlauf meldet Plan" || bad "Trockenlauf ohne Plan"
run "x.y" ; [ $? = 2 ] && ok "ungültiges Argument -> exit 2" || bad "ungültiges Argument"
same && ok "Trockenläufe ändern nichts (git status sauber)" || bad "Trockenlauf hat etwas geändert"

# b) Sperrliste
mv "$LIST" "$LIST.weg"
if run 99.0.0 --dry-run; then bad "fehlende Sperrliste nicht erkannt"; else grep -q "Sperrliste" "$WORK/err" && ok "fehlende Sperrliste -> Abbruch" || bad "Meldung fehlt"; fi
run 99.0.0 --dry-run --ohne-sperrliste && grep -q WARNUNG "$WORK/err" && ok "--ohne-sperrliste überspringt mit Warnung" || bad "--ohne-sperrliste"
mv "$LIST.weg" "$LIST"
echo zz-gesperrt-zz > "$R/treffer.txt"
if run 99.0.0 --dry-run; then bad "Sperrwort-Treffer nicht erkannt"; else ok "Sperrwort-Treffer -> Abbruch"; fi
rm "$R/treffer.txt"
same && ok "nach Abbrüchen unverändert" || bad "Abbruch hat etwas geändert"

# Rücksetzen bei Fehler in b) und c)
FAKE_SELFTEST_RC=1 run 99.0.0 && bad "Selftest-Fehler ignoriert" || ok "Selftest-Fehler -> Abbruch"
FAKE_SIGN_RC=1 run 99.0.0 && bad "Signatur-Fehler ignoriert" || ok "check-signing-Fehler -> Abbruch"
same && [ ! -e "$R/releases/99.0.0" ] && ok "VERSION zurückgesetzt, kein Zip" || bad "nach Fehler nicht zurückgesetzt"

# d) Weniger als 3 README-Stellen
cp "$R/README.md" "$WORK/readme"
grep -v "releases/$OLD" "$WORK/readme" > "$R/README.md"
echo "[x](releases/$OLD)" >> "$R/README.md"
BEFORE="$(snap)"
if run 99.0.0; then bad "zu wenige Ersetzungen akzeptiert"; else grep -q "mindestens 3" "$WORK/err" && ok "Ersetzungen < 3 -> Abbruch" || bad "Meldung fehlt: $(cat "$WORK/err")"; fi
[ "$(snap)" = "$BEFORE" ] && [ ! -e "$R/releases/99.0.0" ] && ok "README und VERSION zurückgesetzt" || bad "nach Ersetzungsfehler verändert"
cp "$WORK/readme" "$R/README.md"
same || bad "README nicht wiederhergestellt"

# Voller Lauf im Klon (Attrappen-App, kein echtes Release)
if run 99.0.0; then
  [ "$(cat "$R/VERSION")" = 99.0.0 ] && ok "VERSION geschrieben" || bad "VERSION falsch"
  [ "$(cat "$R/build/gibby.app/Contents/V")" = 99.0.0 ] && ok "App mit neuer Version gebaut" || bad "App mit alter Version"
  grep -q "releases/$OLD\|gibby-$OLD\|version-$OLD" "$R/README.md" && bad "alte Version noch im README" || ok "README umgestellt"
  [ -f "$R/releases/99.0.0/gibby-99.0.0.zip" ] && (cd "$R/releases/99.0.0" && shasum -a 256 -c -s gibby-99.0.0.zip.sha256) \
    && ok "Zip und sha256 angelegt" || bad "Zip/sha256 fehlt"
  [ ! -e "$R/releases/$OLD" ] && [ -f "$R/releases/README.md" ] && (cd "$R" && git status --porcelain | grep -q "^D  releases/$OLD/") \
    && ok "alter Ordner per git rm entfernt, releases/README.md bleibt" || bad "Aufräumen falsch"
  grep -q "git add -A, commit, push" "$WORK/out" && ok "Zusammenfassung" || bad "Zusammenfassung fehlt"
  [ "$(cd "$R" && git rev-parse HEAD)" = "$(git -C "$ROOT" rev-parse HEAD)" ] && ok "kein Commit" || bad "Commit erzeugt"
else
  bad "voller Lauf im Klon fehlgeschlagen: $(cat "$WORK/err")"
fi

[ "$FAILS" = 0 ] && { echo PASS; exit 0; }
echo "FAILURES: $FAILS" >&2; exit 1
