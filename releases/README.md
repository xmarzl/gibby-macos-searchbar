# Releases

Jeder Ordner enthält eine fertige Version als Zip.

- `releases/<version>/gibby-<version>.zip`
- `releases/<version>/gibby-<version>.zip.sha256` enthält die Prüfsumme des Zips.
- Die Datei `VERSION` im Hauptordner nennt die aktuelle Version.
- Neue Version bauen: `scripts/release.sh <version>`.
- gibby prüft `VERSION` beim Start und alle 6 Stunden, lädt das passende Zip, prüft die Prüfsumme und das Bundle, ersetzt sich selbst und startet neu, sobald die Suchleiste zu ist.
