# Architektur Suchkern

Stand: Entwurf 02.12.2026. Noch kein Code.

## Ziel

- Tastendruck bis Trefferliste unter 16 ms (1 Frame bei 60 Hz).
- Lokale Treffer sofort.
- API-Treffer (leo, Wetter) streamen nach.
  - Lokale Top-Zeile springt dabei nicht weg.

## Warum kein Levenshtein als Hauptmatcher

- Launcher-Eingaben sind Präfixe und Kürzel.
  - `mis` meint „Mission Control“.
  - Levenshtein bestraft die fehlenden 12 Zeichen.
- Akronyme (`gc` -> Google Chrome) sind für Edit-Distanz unsichtbar.
- Edit-Distanz kostet O(n·m) je Kandidat.
- Tippfehler-Toleranz bleibt nur als letzte Stufe.
  - Damerau-Distanz max 1
  - Nur auf Token ab 4 Zeichen
  - Nur über Kandidaten aus dem Index

## Schichten

### 1. Quellen (Ingestion)

| Quelle | Zugriff | Aktualisierung |
|---|---|---|
| Apps | Scope-Ordner + Bundle-Infos (Name, lokalisierter Name, Bundle-ID) | FSEvents |
| Dateien und Ordner | eigener Crawler über `getattrlistbulk` | FSEvents-Stream ab letzter Event-ID |
| Dateiinhalt (`in`) | Spotlight-Abfrage, später eigener Content-Index | Spotlight |
| System Settings | Liste der Settings-Panes + eigene Synonyme | bei macOS-Update |
| Kontakte | Contacts-Framework | Change-Notification |
| Bookmarks | Safari- und Chrome-Dateien | Datei-Watch |
| Clipboard | Pasteboard-`changeCount` pollen | laufend |
| Snippets, Web Searches, Workflows | eigene Konfig | beim Speichern |

- `getattrlistbulk` liest Verzeichniseinträge samt Attributen in einem Syscall-Batch.
  - Schnellster öffentliche Weg auf APFS.
  - Direkter Plattenzugriff am Dateisystem vorbei ist unter macOS gesperrt und unnötig.
- FSEvents liefert nur geänderte Ordner.
  - Kein Vollscan nach dem ersten Lauf.

### 2. Index (Speicherformat)

- Ein Binärfile je Quelle, per `mmap` geladen.
  - Start ohne Parsen.
  - Index liegt nach dem ersten Zugriff im Page-Cache.
- Bausteine:
  - Dokumenttabelle: ID, Typ, Pfad-Offset, Name-Offset, Zeitstempel
  - String-Pool: alle Namen normalisiert
    - Kleinbuchstaben
    - Umlaute gefaltet (`ü` -> `u` zusätzlich zu `ue`)
    - Diakritika entfernt
    - CamelCase und Bindestriche als Wortgrenze
  - Token-Präfix-Index: sortiertes Token-Array, Binärsuche auf Präfix
    - Später FST (finite state transducer), falls RAM zählt
  - Invertierter Index: Token -> Posting-Liste der Dokument-IDs
    - Sortiert
    - Delta- und Varint-kodiert
  - Akronym-Index: Anfangsbuchstaben je Wort -> Dokument-IDs
  - Trigramm-Index: nur für Tippfehler-Stufe und Substring

### 3. Matching-Kaskade

Billigste Stufe zuerst. Abbruch, sobald genug gute Treffer da sind.

| Stufe | Beispiel | Kosten |
|---|---|---|
| Keyword-Router | `open`, `find`, `in`, `=`, `leo`, `kill` | Hash-Lookup |
| Rechner-Erkennung | `15*3`, `2^10` | Parser, nur bei Ziffern/Operatoren |
| Exakter Name | `safari` | Hash-Lookup |
| Präfix ganzer Name | `saf` | Binärsuche |
| Präfix ab Wortgrenze | `control` -> Mission Control | Posting-Liste |
| Akronym | `gc`, `ps`, `vsc` | Akronym-Index |
| Subsequenz mit Bonus | `msnctl` -> Mission Control | Scoring nur über Kandidaten |
| Tippfehler | `saafri` | Trigramm-Kandidaten + Damerau ≤ 1 |

- Subsequenz-Scoring:
  - Bonus für Treffer am Wortanfang
  - Bonus für aufeinanderfolgende Zeichen
  - Malus je übersprungenem Zeichen
  - Malus für Länge des Namens

### 4. Ranking

- Score = Matchqualität × Quellengewicht + Frecency + Latching + Kontext
- Frecency: Nutzungen mit exponentiellem Zerfall
  - Halbwertszeit ca. 14 Tage
- Latching: Map „Eingabe-Präfix -> zuletzt gewähltes Ergebnis“
  - `c` + gewählt Chrome -> `c` zeigt Chrome oben
- Kontext später:
  - Tageszeit
  - Vordergrund-App
  - Wochentag
- Stabile Reihenfolge:
  - Ergebnis unter dem Cursor wechselt nicht während Async-Nachladen.

### 5. On-Device-ML (spätere Stufe)

- Jede Auswahl wird lokal geloggt.
  - Query
  - Angezeigte Liste
  - Gewählter Rang
- Learning-to-Rank über die Features aus Schicht 4.
  - Start: lineare Gewichte per Online-Update
  - Danach: kleines Modell per Core ML
- Semantische Suche optional:
  - Satz-Embeddings für Settings und Snippets
  - `wlan` findet „Wi-Fi“

### 6. Async-Provider (API)

- Script Filter und eingebaute APIs laufen in eigenem Task.
- Debounce 80–150 ms je Provider.
- Neuer Tastendruck bricht laufende Anfrage ab.
- Antwort-Cache je Query mit TTL.
- Platzhalter-Zeile „lädt…“ statt leerer Liste.

## Prozessmodell

- Eine native macOS-App ohne Dock-Icon.
- Start per Login-Item.
- Launcher-Panel wird beim Start angelegt und nur versteckt.
  - Hotkey zeigt es ohne Neuaufbau.
- Index-Updates im Hintergrund-Thread.
- Suche läuft auf einem Snapshot.
  - Kein Lock im Tipp-Pfad.

## Benchmarks (Pflicht ab Phase 1)

- Kaltstart bis Panel bereit
- Hotkey bis Panel sichtbar
- Tastendruck bis Liste gerendert
- Indexgröße bei 500.000 Dateien
- Vollscan-Dauer Home-Ordner
