# Vorgehen

Stand: Entwurf 02.12.2026.

## Leitplanken

- Eigene Namen, eigenes Design, eigenes Script-Protokoll.

## Stack

- Swift 6.4 mit AppKit.
  - Command Line Tools sind installiert.
  - Xcode fehlt.
  - Build per Swift Package Manager.
  - `.app`-Bundle per Skript.
- Suchkern als eigenes Swift-Paket.
  - Unsafe-Buffer und `mmap` für den Index.
  - Später austauschbar gegen C oder Rust.
- Konfiguration als JSON in `~/Library/Application Support/gibby/`.
  - Sync-Ordner später frei wählbar.

## Phasen

| Phase | Inhalt | Fertig, wenn |
|---|---|---|
| 1 | Hotkey `⌥Space`, Panel mittig, App-Suche, Rechner | `saf` + Enter startet Safari unter 16 ms |
| 2 | Datei- und Ordnersuche `open` `find`, Leertasten-Modus | `open gibby` öffnet den Ordner |
| 3 | Appearance: Themes, Farben, Live-Vorschau | Theme wechselt ohne Neustart |
| 4 | Web Searches mit eigenen Keywords, URL-Erkennung | `wiki gibby` öffnet die Wikipedia-Suche |
| 5 | Script-Filter-API, erstes Beispiel `leo` | `leo haus` zeigt Übersetzungen live |
| 6 | Clipboard History, Snippets, System-Befehle | Kopiertes erscheint in der History |
| 7 | Einstellungen-Fenster mit Suche | Jede Option ist per Suchfeld auffindbar |
| 8 | Workflows-Editor, Universal Actions | Keyword -> Script -> Mitteilung baubar |
| 9 | Contacts, Music, 1Password, Bitwarden/Vaultwarden | Kontakt per Name auffindbar |
| 10 | Ranking-Lernen, On-Device-ML, Usage-Statistik | Gewählte Treffer steigen messbar |

## Phase 1 im Detail

- Swift-Paket `gibby` anlegen.
- Hotkey global registrieren.
- Nicht-aktivierendes Panel mittig zeigen.
- Eingabefeld und Ergebnisliste zeichnen.
- Apps aus dem Scope indexieren.
- Matching-Kaskade Stufe 1–6 bauen.
- Rechner für Grundrechenarten einbauen.
- Tasten belegen:
  - `↑` `↓` wählen
  - `↩` startet
  - `⌘1`–`⌘9` starten direkt
  - `Esc` schließt
- Benchmark-Skript für Tipp-Latenz schreiben.
