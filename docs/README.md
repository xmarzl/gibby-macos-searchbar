# gibby – Doku-Index

Eigener macOS-Launcher. Suchleiste per Hotkey steuert den Mac.

## Anforderungen (02.12.2026)

- Wichtigstes: Suche.
- Hotkey `⌥Space` zeigt die Suchleiste mittig.
- Integrierter Rechner.
- Dateisuche per `find` und `open`.
- Verzeichnisse per `open` öffnen.
- App-Suche.
- Appearance: modern und farblich anpassbar.
- Skripte ausführen.
- API-Anbindung mit Live-Treffern vor Enter.
  - Beispiel: `leo <wort>` zeigt Übersetzung von leo.org.
- Workflows aus einfachen, verkettbaren Bausteinen.
- Universal Actions auf Auswahl oder Ergebnisse.
- Clipboard History automatisch.
- Snippets für schnelle Antworten.
- Contacts durchsucht das Apple-Adressbuch.
- Music steuert die Musik am Mac.
- Mails durchsuchen, wenn die Berechtigung erteilt ist.
- Passwort-Suche:
  - 1Password
  - Bitwarden
  - Vaultwarden

## Umgesetzt: Zwischenablage und Snippets (Stufe 6)

- Verlauf der Zwischenablage, per Schalter einzuschalten.
  - Text, Bilder, Dateien; je Typ abschaltbar.
  - `clip` zeigt den Verlauf, `clip <text>` filtert.
  - Eigener Hotkey `⌥⌘V`, änderbar und abschaltbar.
  - Enter fügt in die vorige App ein, `⌘↩` kopiert nur, `⌘⌫` löscht.
  - Aufbewahrung 30 Tage, höchstens 500 Einträge, beides einstellbar.
  - Nie gespeichert: als verborgen oder flüchtig markierte Inhalte, Apps der Ausschlussliste.
  - Ablage unter `~/Library/Application Support/gibby/clipboard/`, Ordner 0700, Dateien 0600.
  - `history.json`, Bilder in `images/`, Texte über 4 KB in `texts/`; verwaiste Dateien werden beim Start entfernt.
- Snippets in `config.json`.
  - `snip` listet und filtert, das Keyword eines Snippets fügt es direkt ein.
  - Platzhalter `{date}` `{time}` `{datetime}` `{clipboard}` `{cursor}`.
  - Auto-Expansion beim Tippen in anderen Apps folgt später.

## Umgesetzt: Workflows und Universal Actions (Stufe 8)

- Workflow = Keyword -> Skript -> Ausgabe.
  - Sprachen: zsh, AppleScript, Python 3, JavaScript (`osascript -l JavaScript`).
  - Argument: keins, optional, Pflicht. Nur als argv und in `GIBBY_QUERY`, nie im Skripttext.
  - Arbeitsordner = Workflow-Ordner, Zeitlimit beendet die ganze Prozessgruppe, stdout höchstens 1 MB.
  - Ausgabe: Mitteilung, Zwischenablage, in vorige App einfügen, Ergebnisliste, nichts.
  - Ergebnisliste: JSON-Zeilen oder JSON-Array mit `title`, `subtitle`, `arg`; Enter auf einen Eintrag schickt `arg` an das gewählte Ziel.
  - „Skript filtert live“: Lauf bei jeder Eingabe, gedrosselt 150 ms, neuere Eingabe bricht ab.
  - Fehler (stderr, Zeitlimit) in der Statuszeile. Mitteilung ohne Erlaubnis: Text in der Statuszeile.
  - Ablage `~/Library/Application Support/gibby/workflows/<id>/` mit `workflow.json` und `script`, Ordner 0700, Dateien 0600.
  - Beispiele `uuid`, `ip`, `lower`, standardmäßig aus.
  - Import/Export `.gibbyworkflow` (ZIP, max. 1 MB), Import erst nach Ansicht und Klick „Importieren“.
- Universal Actions: `⌘→` (oder `→` am Ende der Eingabe) auf einem Treffer, `←`/Esc zurück, Tippen filtert.
  - Datei/Ordner/App: Öffnen, Öffnen mit …, Im Finder zeigen, Pfad kopieren, Quick Look, In den Papierkorb (mit Bestätigung).
  - Text: Kopieren, Einfügen, Standardsuchmaschine, Groß-/Kleinbuchstaben kopieren, Als Snippet speichern.
  - URL: Öffnen, Kopieren.
  - Dazu alle aktiven Workflows mit Argument.
- Einstellungen: eigene Seite „Workflows“ in der Seitenleiste (Reiter unter Funktionen hätten nicht mehr in voller Breite gepasst).

## Umgesetzt: Kontakte und Musik (Stufe 9a)

- Kontakte aus dem Adressbuch (`CNContactStore`), standardmäßig aus.
  - Index im Speicher: Name, Firma, Spitzname, E-Mails, Telefonnummern, Postadressen.
  - Laden im Hintergrund, neu bei `CNContactStoreDidChange`, beim Einschalten und nach der Freigabe.
  - Standardsuche: Name, Firma, Spitzname (Umlaute gefaltet), Treffer unter Apps.
  - `contact <text>` sucht auch in E-Mail und Telefon (führende Nullen egal: `0170` passt auf `+49 170 …`).
  - Enter öffnet den Kontakt (`addressbook://<id>`).
  - Universal Actions: In Kontakte öffnen, E-Mail (`mailto:`), Anrufen (`tel:`, Durchwahl als `;ext=`, „(0)“ entfällt), Nachricht (`sms:`, ohne Nummer `imessage:`), Adresse in Karten, E-Mail/Nummer kopieren.
  - Recht „Kontakte“ als Zeile im Einrichtungsassistenten, nur bei eingeschalteter Funktion.
- Musik über AppleScript an `com.apple.Music`, standardmäßig an.
  - `music`: aktueller Titel (mit Cover), Wiedergabe/Pause, Nächster, Vorheriger, Lauter, Leiser, Aktuellen Titel lieben, Musik öffnen.
  - `music <text>`: passende Befehle, dann Titel, Alben, Playlists aus der Mediathek (250 ms nach der letzten Eingabe); Enter spielt.
  - Album spielt ab dem ersten Titel des Albums.
  - Abfragen nur, wenn die Musik-App läuft und das Recht erteilt ist (Prüfung ohne Systemabfrage). Eingaben nur als argv (`osascript -e <Quelle> -- <Argumente>`).
  - Ohne Recht: Zeile „Musik freigeben“; Enter fragt macOS (Musik läuft, noch nicht gefragt), sonst öffnet der Einrichtungsassistent.
  - Fehler (Zeitlimit, osascript) als Zeile, nie gecacht; Enter versucht es erneut.
  - Eigene, optionale Zeile „Musik“ im Einrichtungsassistenten (nur bei eingeschalteter Funktion, zählt nicht für Start und „Fertig“).
  - Workflows mit dem Keyword `music` oder `contact` zeigen in der Liste „Belegt“.
- Einstellungen: eigene Seiten „Kontakte“ und „Musik“ in der Seitenleiste.

## Umgesetzt: Passwort-Manager (Stufe 9b)

- Anbindung nur über die offiziellen CLIs, Freigabe macht der jeweilige Passwort-Manager.
  - 1Password: `op` mit Desktop-App-Integration (Touch ID fragt 1Password).
    - `op item list --format json --categories Login,Password`
    - `op item get <id> --fields label=password --reveal`, `--fields label=username`, `--otp`
    - Status über `op account list` (leer = Integration aus, Hinweis wo einschalten).
  - Bitwarden und Vaultwarden: `bw`, Server und Login richtet der Nutzer in `bw` ein.
    - `bw status`, `bw list items` (nur Logins, Passwörter aus dem JSON werden verworfen), `bw get password|username|totp <id>`.
    - Entsperren: Zeile „Bitwarden entsperren“, Enter öffnet ein sicheres Feld in der Leiste.
    - Übergabe per `bw unlock --raw --passwordfile /dev/stdin` über eine Pipe: nie als Datei, nie in argv oder Umgebung.
    - Restrisiko: `BW_SESSION` steht in der Umgebung jedes `bw`-Aufrufs und ist für Prozesse desselben Benutzers lesbar, solange der Aufruf läuft. Kurze Auto-Sperre wählen.
    - Sitzung (`BW_SESSION`) nur im Speicher; Sperre nach 5 min Leerlauf (einstellbar, alter Standard 15 min wird einmalig auf 5 umgestellt), bei Bildschirmsperre, beim Beenden, „Jetzt sperren“.
  - Pfad: `/opt/homebrew/bin`, `/usr/local/bin` oder eigener Pfad.
  - Aufrufe ohne Shell, IDs nur aus der eigenen Liste als argv, Zeitlimit 30 s (Prozessgruppe wird beendet).
- `pass` (konfigurierbar), standardmäßig aus, nie im Standardmodus.
  - Liste lädt beim Öffnen des Keywords asynchron („Lade …“), nur im Speicher, höchstens 10 min, beim Sperren verworfen.
  - Suche über Titel, Benutzername, URL-Host; Anbieter-Icon je Treffer.
  - Enter kopiert das Passwort, `⌘↩` den Benutzernamen; Hinweis „Passwort kopiert, wird in 30 s gelöscht“, Leiste schließt.
  - Zwischenablage mit `org.nspasteboard.ConcealedType`, nach 30 s (einstellbar) geleert, nur wenn der Inhalt noch unserer ist.
  - Universal Actions: Benutzername, Passwort, Einmalcode (nur mit TOTP; bei 1Password erst beim Abruf bekannt), Website öffnen.
  - „Im Passwort-Manager öffnen“ fehlt: kein sicher bestimmbarer Link (1Password-Liste liefert keine Konto-ID, Bitwarden hat keinen).
  - Nie automatisch einfügen, nie lernen, nie im eigenen Verlauf, nie in Logs.
- Einstellungen: eigene Seite „Passwörter“ in der Seitenleiste, Kachel in der Übersicht.

## Umgesetzt: Mails (Stufe 9c)

- Apple Mail ohne Spotlight (P43): jede Suche liest die Mail-Dateien in `~/Library/Mail/V<n>` (`*.emlx`, `*.partial.emlx`) an Ort und Stelle, nur lesend. Nichts wird kopiert, extrahiert, gecacht oder auf Platte geschrieben; Dateiliste und Kopfdaten gelten nur für den laufenden Suchlauf. Kein AppleScript, kein `mdimport`.
  - Symlinks werden nie verfolgt, jede Datei muss nach dem echten Pfad im Mail-Ordner liegen.
  - Je Suchlauf: Dateien auflisten, Kopfzeilen (bis 32 KB je Datei) parallel lesen, nach `Date` absteigend sortieren, der Reihe nach prüfen; Textkörper (bis 512 KB, text/plain bevorzugt, sonst HTML grob als Text, QP/base64 und Zeichensätze dekodiert, Anhänge übersprungen) nur, wenn die Kopfzeilen nicht alle Wörter erfüllen.
- `mail` (konfigurierbar), standardmäßig aus, nie im Standardmodus.
  - Wörter UND-verknüpft, je Wort Teilstring in Betreff, Absender (Name, Adresse) oder Textkörper, ohne Groß/Klein und Akzente (`grusse` findet „Grüße“, `gruesse` nicht).
  - 200 ms nach der letzten Eingabe im Hintergrund, neuere Eingabe bricht den Suchlauf ab; Treffer erscheinen schrittweise, neueste zuerst, höchstens „Maximale Treffer“ (Standard 20, 5–200; die Leiste zeigt davon so viele, wie sie Zeilen hat).
  - Zeitbudget „Maximale Suchdauer“ (Standard 3 s, 1–60 s, ganze Sekunden; 0 = Standard): danach die Treffer bis dahin plus Zeile „Durchsucht bis <Datum> – Suche eingrenzen“.
  - Titel = Betreff, Untertitel = Absender und Datum, Icon der Mail-App. Große Schrift zeigt nie den Textkörper.
  - Enter öffnet `message://%3C<Message-ID>%3E` (ID prozentkodiert), ohne ID die Datei im Finder; `⌘↩` zeigt die Datei im Finder.
  - Universal Actions: Betreff kopieren, Absender kopieren.
- Recht: Festplattenvollzugriff (Prüfung ohne Systemdialog). Ohne Recht kein Suchlauf, eine Zeile mit Weg zum Einrichtungsassistenten. Zeilen für „Mail-Ordner nicht gefunden“ und „Keine Mail gefunden“ (mit „N Mails durchsucht“).
- Treffer nur im Speicher, nie auf Platte oder in Logs, nie gelernt, nie in Leer-Vorschlägen.
- Einstellungen: eigene Seite „Mail“ (An/Aus, Keyword, Maximale Suchdauer, Maximale Treffer, Zugriff, Anzahl der Mail-Dateien; Werte gelten ab der nächsten Suche), Kachel in der Übersicht.

## Umgesetzt: Große Schrift, Wörterbuch, Suchverlauf (Stufe 13)

- Große Schrift: `⌘L` auf einem Treffer, dazu Universal Action „Groß anzeigen“; Schalter auf der Seite Workflows.
  - Text: Rechenergebnis wie angezeigt, Snippet, Verlaufstext, Definition, Kontakt mit Telefonnummern, sonst der Titel.
  - Bildschirmfüllend auf abgedunkeltem Grund, Schrift passt sich an, Zeilenumbruch, höchstens 1500 Zeichen.
  - Esc, Klick oder jede Taste schließt, danach ist die vorige App vorn. VoiceOver liest den Text vor.
  - Nie für Passwort-Treffer.
- Wörterbuch: `define <wort>` (Keyword konfigurierbar, standardmäßig an), eigene Seite „Wörterbuch“.
  - `DCSCopyTextDefinition` (CoreServices) mit den lokalen macOS-Wörterbüchern, kein Netz.
  - 150 ms nach der letzten Eingabe auf eigener Queue, neuere Eingabe verwirft; gleiche Eingabe aus dem Speicher.
  - Titel = Wort, Untertitel = gekürzte Definition. Enter öffnet `dict://<wort>` (prozentkodiert).
  - `⌘C` (ohne markierten Text im Feld) und Universal Actions kopieren die Definition, `⌘L` zeigt sie groß.
- Suchverlauf: `↑` auf der ersten Zeile bzw. im leeren Feld blättert durch die zuletzt ausgeführten Eingaben, `↓` zurück.
  - `history.json` im Datenordner (0600), höchstens 100, gleiche Eingabe direkt hintereinander nur einmal.
  - Nie: Eingaben mit Passwort- oder Zwischenablage-Keyword, Passwort-Treffer, Bitwarden-Entsperrfeld,
    Verlaufseinträge, Eingabe gleich dem Text der Zwischenablage.
  - Erweitert > Lernen: Schalter „Suchverlauf“ (an) und „Verlauf löschen“. Lernen aus = kein Verlauf.
  - Ohne Verlauf wirkt `↑` wie bisher.

## Umgesetzt: Beim Anmelden starten (P52)

- Einrichtungsassistent: Karte „Beim Anmelden starten“ über den Rechten (Schalter links, Untertitel), wirkt sofort.
  - Einmalig beim allerersten Start nach der Installation (Schalter an) bzw. beim ersten Start nach dem Update (Schalter auf dem gespeicherten Wert), unabhängig von „Dieses Fenster nicht mehr anzeigen“. Merker `setupFirstRunDone` in UserDefaults; danach nur bei fehlendem Recht.
- Info: Abschnitt „Start“ mit demselben Schalter wie unter Allgemein (alle über `launchAtLogin`) und Statuszeile aus `SMAppService.mainApp.status`: Aktiv, Aus, Freigabe nötig (Knopf „Anmeldeobjekte öffnen“), Nicht gefunden, Fehlgeschlagen.
- Fehler beim Registrieren: Statuszeile der Suchleiste, Info-Zeile und Systemprotokoll (Subsystem `local.gibby`, Kategorie `login`).
- Nach einem Selbst-Update bleibt der Pfad gleich; fehlt die Registrierung, holt der Start sie nach.

## Umgesetzt: Updates ohne Nachfrage installieren (P53)

- Info > Berechtigungen: Schalter „Updates ohne Nachfrage installieren“ (`autoInstallUpdates`, Standard aus; alte config.json ohne Feld = aus). Info > Updates zeigt den Zustand nur lesend (Zeile „Installation“).
- Aus: Prüfen, Laden und alle Prüfungen wie bisher vor dem Anbieten; installiert wird erst nach Zustimmung: Return in der Suchleiste bei leerer Eingabe („Update X ist bereit – Return installiert, Esc später“), „Jetzt installieren“ unter Info > Updates, „Update X installieren“ im Menü des Menüleisten-Symbols. Danach wie bisher 3 s nach dem Schließen der Leiste, nur wenn nichts läuft, Neustart.
- „Später“ tut nichts; die Hinweise bleiben bis zur Installation oder bis eine neuere Version das wartende Update ersetzt. Unbestätigte Bundles werden nach 24 h gelöscht, die nächste Prüfung lädt neu.
- An: stilles Installieren nach dem Schließen der Leiste wie bisher. Die Zustimmung liegt nur im Speicher, nie in der Config.
- Bestandsinstallationen: das bisher stille Updaten endet mit dieser Version, bis der Schalter an ist.

## Umgesetzt: Übersetzung, DeepL, Abschnitte (P54)

- Einstellungsseite „Übersetzung“ (Seitenleiste, en „Translation“): je Dienst ein Abschnitt mit Schalter, Keyword und Beispielen.
  - „Wörterbuch“: Funktion, Keyword `define`, Texte und Suchbegriffe wie bisher (alte Seite „Wörterbuch“ entfällt, `gibby wörterbuch` und die Seiten-ID `dictionary` führen hierher).
  - „DeepL“: Schalter (Standard aus, Tooltip mit Datenschutzhinweis), Keyword `deepl`, API-Schlüssel (sicheres Feld, „Schlüssel entfernen“), Standard-Zielsprache (DeepL-Zielsprachen, Standard Deutsch).
  - Weitere Dienste kommen als weiterer Abschnitt dazu (`TranslationPage.services`).
- Trefferzeilen gegliederter Antworten (`TranslationSection { title, items }`): je Wortart eine Zeile, Titel = Einträge kommagetrennt, Untertitel = Gruppe („Verben“), Reihenfolge des Dienstes, höchstens 10 Zeilen je Dienst.
  - Enter kopiert den Titel; `⌘→`: „Alle kopieren“, jede Übersetzung einzeln, „Im Browser öffnen“ (falls der Dienst eine Seite hat).
  - Dienste über `TranslationProvider` (Fake im Selbsttest). Anfrage nur nach dem Keyword, ab 2 Zeichen, 400 ms nach der letzten Eingabe, eigene Queue, neuere Eingabe bricht ab; nichts gespeichert, nichts gelernt, nicht im Suchverlauf, nie in Vorschlägen.
- DeepL über die offizielle REST-API: `POST /v2/translate`, Header `Authorization: DeepL-Auth-Key <key>`, JSON-Body `text`, `target_lang` (Quellsprache automatisch). Schlüssel mit Endung `:fx` -> `api-free.deepl.com`, sonst `api.deepl.com`.
  - `deepl guten Tag` übersetzt in die Standard-Zielsprache, `deepl en: guten Tag` (bekannter DeepL-Sprachcode + Doppelpunkt) wählt die Zielsprache für diesen Aufruf.
  - Zeile: Titel = Übersetzung, Untertitel „DeepL, DE→EN-US“; Enter kopiert, `⌘→` einfügen in die vorige App, groß anzeigen (`⌘L`).
  - Fehler als Zeile (de/en): kein Schlüssel, Schlüssel ungültig (403), Kontingent erschöpft (456), zu viele Anfragen (429), keine Verbindung. Schlüsselfehler: Enter öffnet Einstellungen > Übersetzung.
  - Schlüssel nur im Schlüsselbund (generisches Passwort, Dienst `gibby.deepl`, Zugriffsliste der anlegenden App). Beim Lesen verworfen, wenn Kennung und Beschriftung nicht von gibby stammen; Lesen ohne Systemdialog. Nie in `config.json`, Logs, Argumenten oder Umgebung.
  - Flüchtige URL-Sitzung (kein Cache, keine Cookies), Zeitbudget 8 s.
  - Nie an DeepL: Eingaben nach dem Passwort- oder Zwischenablage-Keyword (gleiches Keyword gewinnt immer für diese), das Entsperrfeld, die Zwischenablage.
- Workflow-Ausgabe „Abschnitte (JSON)“ (`output: "sections"`): Skript gibt `{"sections":[{"title":"Verben","items":["jump","bounce"]}]}` aus, optional `"url"` (http/https). Zeilen wie oben, Live-Filter möglich.
  - Abgelehnt mit Meldung: kein gültiges JSON, über 64 KB, mehr als 20 Abschnitte, mehr als 50 Einträge in einem Abschnitt.
  - So lassen sich eigene Skripte (z. B. ein privater Wörterbuch-Befehl mit `--json`) anbinden, ohne Code im Repo.

## Umgesetzt: Aktiver Space, letzte Eingabe

- Hotkey zeigt die Leiste immer auf dem aktiven Space. Ist sie auf einem anderen noch offen, wird sie dort geschlossen und hier neu gezeigt (vorher schloss der erste Druck sie nur).
- Nicht ausgeführte Eingabe (Esc, Hotkey, Klick daneben) steht beim nächsten Öffnen wieder da, markiert: Tippen ersetzt sie, Enter führt sie aus.
  - Nach einer bestätigten Aktion (Enter, `⌘↩`, `⌘1`–`⌘9`, `⌘L`, Aktionsliste) öffnet die Leiste leer. Scheitert die Aktion bei offener Leiste, bleibt die Eingabe.
  - Nur im Speicher. Nie: Eingaben mit Passwort-Keyword, Entsperrfeld, Zwischenablage-Keyword allein (`SearchEngine.keepsDraft`).

## Sicherheit

- Signatur mit Hardened Runtime, Entitlements nur Apple Events und Kontakte (`Resources/gibby.entitlements`), Prüfung mit `scripts/check-signing.sh`.
- SSH: gibby speichert keine SSH-Passwörter und gibt keine ein. Das Terminal startet `ssh [-p port] [user@]host` ohne weitere Optionen; Anmeldung per SSH-Key oder Eingabe im Terminal.
  - Einmalig beim Start: Einträge des alten Schlüsselbund-Dienstes `gibby.ssh` werden gelöscht, ohne sie zu lesen.
- Update nur mit gleicher Signatur wie die laufende App (Identifier und Zertifikat); ad-hoc signiert gibt es kein automatisches Update. Installiert wird nur nach Zustimmung oder mit eingeschaltetem „Updates ohne Nachfrage installieren“.
- Restrisiko: Ein Prozess des eigenen Kontos kann in `config.json` den Schalter einschalten (wie jede Einstellung). Das Bundle wird trotzdem unmittelbar vor dem Ersetzen erneut gegen die Signatur der laufenden App geprüft.
- CLIs (`op`, `bw`): Datei und Ordner gehören root oder dem Benutzer und sind nicht für Gruppe oder alle beschreibbar; `op` zusätzlich mit Signatur der Team-ID von AgileBits.
- Update: Zip-Einträge vorab geprüft (kein Symlink, kein `..`, kein absoluter Pfad), Entpacken in frischen 0700-Ordner, Signatur unmittelbar vor dem Ersetzen erneut geprüft.
- Restrisiko Bitwarden: Solange der Tresor offen ist, ist die Sitzung für Prozesse des eigenen Kontos lesbar. Kurze Auto-Sperre wählen.
- Datenordner 0700; `config.json`, `knowledge.json`, Such- und Zwischenablage-Verlauf 0600 (auch Altbestand beim Start).

## Dateien

- [architektur-suche.md](architektur-suche.md) – Suchkern in Schichten
- [vorgehen.md](vorgehen.md) – Stack und Phasen
