import Foundation
import GibbyCore

// Selbsttests Phase 30 (P50): Platzhalter-Chips im Snippet-Editor, Einfügen an Cursor/Auswahl, `{workflow:<keyword>}`
// in Snippets (Fake-Runner und echter Lauf mit Grenzen), Eingabequelle je Workflow, Markierungs-Fallback, Texte de == en.

@MainActor func runCorePhase30() {
    print("== core (Phase 30)")
    runPlaceholders()
    runInsert()
    runExpandWorkflows()
    runResolve()
    runInputs()
    runWorkflowData()
    runNoRunOnSearch()
    runRealLimits()
    runTexts30()
}

/// Platzhalterliste und Chips mit Tooltip (Quellprüfung wie Phase 20).
@MainActor private func runPlaceholders() {
    check(Snippet.placeholders == ["{date}", "{time}", "{datetime}", "{clipboard}", "{cursor}"],
          "Platzhalterliste: date, time, datetime, clipboard, cursor (\(Snippet.placeholders))")
    let page = settingsSource("ClipboardPages.swift")
    check(page.contains("Snippet.placeholders.enumerated()") && page.contains("Tooltip.attach(hint, to: self)")
          && page.contains("FormRow(label: S(\"snip.placeholders\"), control: chipRow, hint: S(\"snip.ph.row.hint\"))"),
          "Snippet-Editor: Chip je Platzhalter mit Tooltip, Zeile „Platzhalter“ mit Hinweis")
    check(page.contains("NSApp.currentEvent?.type != .leftMouseDown"), "Chip-Klick nimmt dem Textfeld den Fokus nicht")
}

/// Einfügen an Cursor bzw. Markierung (UTF-16 wie im Textfeld).
@MainActor private func runInsert() {
    let a = Snippet.insert("{date}", into: "Hallo Welt", selection: NSRange(location: 5, length: 0))
    check(a.text == "Hallo{date} Welt" && a.selection == NSRange(location: 11, length: 0), "Einfügen am Cursor, Cursor dahinter")
    let b = Snippet.insert("{time}", into: "Hallo Welt", selection: NSRange(location: 6, length: 4))
    check(b.text == "Hallo {time}" && b.selection == NSRange(location: 12, length: 0), "Markierung wird ersetzt")
    let c = Snippet.insert("{cursor}", into: "ab", selection: NSRange(location: NSNotFound, length: 0))
    check(c.text == "ab{cursor}" && c.selection.location == 10, "Ungültige Auswahl -> Ende")
    let d = Snippet.insert("{clipboard}", into: "😀x", selection: NSRange(location: 2, length: 99))
    check(d.text == "😀{clipboard}" && d.selection.location == 13, "Emoji (UTF-16) und zu lange Auswahl gekappt")
    let e = Snippet.insert("x", into: "", selection: NSRange(location: 0, length: 0))
    check(e.text == "x" && e.selection.location == 1, "Leerer Text")
}

/// `expand` mit Workflow-Ausgaben: einmaliger Durchgang, eingesetzte Werte bleiben Text (Tiefe 1).
@MainActor private func runExpandWorkflows() {
    let de = Locale(identifier: "de_DE")
    let date = DateComponents(calendar: Calendar(identifier: .gregorian), timeZone: .current, year: 2026, month: 12, day: 3,
                              hour: 14, minute: 5).date!
    let x = Snippet.expand("ID: {workflow:UUID}!", workflows: ["uuid": "abc"], locale: de)
    check(x.text == "ID: abc!" && x.cursorLeft == 0, "{workflow:UUID} -> Ausgabe (Keyword ohne Groß/klein)")
    let y = Snippet.expand("{date} {workflow:w}{cursor}.", now: date, clipboard: "c", workflows: ["w": "{date}{cursor}{workflow:w}"],
                           locale: de)
    check(y.text == "03.12.2026 {date}{cursor}{workflow:w}." && y.cursorLeft == 1, "Ausgabe wird nicht weiter ausgewertet (\(y.text))")
    check(Snippet.expand("a{workflow:fehlt}b").text == "ab", "Fehlende Ausgabe: Platzhalter entfällt")
    check(Snippet.expand("{workflow:a b} {workflow:} {nix}").text == "{workflow:a b} {workflow:} {nix}", "Ungültige Platzhalter bleiben Text")
    check(SnippetWorkflows.keywords(in: "{workflow:A}{workflow:a} {workflow:b c} {workflow:} {workflow:Zwei}") == ["a", "zwei"],
          "Keywords: klein, ohne Doppelte, nur gültige")
    check(SnippetWorkflows.token("uuid") == "{workflow:uuid}", "Platzhalter für Keyword")
}

/// Auflösung mit Fake-Runner.
@MainActor private func runResolve() {
    var calls: [(String, Int, String?)] = []
    func fake(_ out: String, _ status: WorkflowRun.Status = .ok) -> (Workflow, String?) -> WorkflowRun {
        { w, arg in calls.append((w.keyword, w.timeout, arg)); return WorkflowRun(status: status, output: out, error: "", exitCode: 0) }
    }
    let uuid = Workflow(id: "u", name: "UUID", keyword: "uuid", timeout: 30, script: "uuidgen\n")
    var off = Workflow(id: "o", name: "Aus", keyword: "aus", script: "echo x\n")
    off.enabled = false
    let all = [uuid, off]
    let ok = SnippetWorkflows.resolve("{workflow:uuid} und {workflow:UUID}", workflows: all, featureOn: true, clipboard: nil,
                                      run: fake("abc\n"))
    check((try? ok.get()) == ["uuid": "abc"] && calls.count == 1, "Aktiv: läuft einmal, Ausgabe ohne Zeilenumbruch")
    check(calls.first?.1 == SnippetWorkflows.maxSeconds && SnippetWorkflows.maxSeconds == 5, "Zeitlimit auf 5 s gekappt (\(calls.first?.1 ?? 0))")
    calls = []
    func failed(_ r: Result<[String: String], SnippetWorkflows.Failure>) -> String? {
        if case .failure(let f) = r { return f.message } else { return nil }
    }
    let offMsg = failed(SnippetWorkflows.resolve("x {workflow:aus}", workflows: all, featureOn: true, clipboard: nil, run: fake("x")))
    let unknown = failed(SnippetWorkflows.resolve("{workflow:uuid}{workflow:weg}", workflows: all, featureOn: true, clipboard: nil,
                                                  run: fake("x")))
    let feature = failed(SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: false, clipboard: nil, run: fake("x")))
    check(offMsg?.contains("aus") == true && unknown?.contains("weg") == true && feature != nil,
          "Deaktiviert, unbekannt, Funktion aus -> Fehler (\(offMsg ?? "-"))")
    check(calls.map(\.0) == ["uuid"], "Deaktiviert/aus: kein Lauf (Läufe: \(calls.map(\.0)))")
    let timeout = failed(SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: true, clipboard: nil,
                                                  run: fake("", .timedOut)))
    check(timeout?.contains("5 s") == true, "Zeitlimit -> Fehler mit 5 s (\(timeout ?? "-"))")
    let big = failed(SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: true, clipboard: nil,
                                              run: fake(String(repeating: "x", count: SnippetWorkflows.maxOutput + 1))))
    let tooLarge = failed(SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: true, clipboard: nil,
                                                   run: fake("", .tooLarge)))
    check(big?.contains("10 KB") == true && tooLarge != nil && SnippetWorkflows.maxOutput == 10 * 1024,
          "Ausgabegrenze 10 KB -> Fehler (\(big ?? "-"))")
    let exact = SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: true, clipboard: nil,
                                         run: fake(String(repeating: "x", count: SnippetWorkflows.maxOutput)))
    check((try? exact.get())?["uuid"]?.count == SnippetWorkflows.maxOutput, "Genau 10 KB geht")
    let failedRun = failed(SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: true, clipboard: nil,
                                                    run: { _, _ in WorkflowRun(status: .failed, output: "", error: "kaputt", exitCode: 2) }))
    check(failedRun == "UUID: kaputt", "Skriptfehler -> Fehlerzeile (\(failedRun ?? "-"))")

    // Rekursion: Ausgabe mit Platzhalter läuft nicht weiter
    calls = []
    let rec = SnippetWorkflows.resolve("{workflow:uuid}", workflows: all, featureOn: true, clipboard: nil, run: fake("{workflow:uuid}"))
    let text = Snippet.expand("{workflow:uuid}", workflows: (try? rec.get()) ?? [:]).text
    check(text == "{workflow:uuid}" && calls.count == 1, "Rekursionsschutz: Tiefe 1, ein Lauf")

    // Eingabe im Snippet: Zwischenablage beim Einfügen, Eingabe in gibby und Markierung leer, keine = nil
    calls = []
    let clip = Workflow(id: "c", name: "C", keyword: "c", script: "", input: .clipboard)
    let sel = Workflow(id: "s", name: "S", keyword: "s", script: "", input: .selection)
    let none = Workflow(id: "n", name: "N", keyword: "n", script: "", input: .none)
    let opt = Workflow(id: "q", name: "Q", keyword: "q", argument: .optional, script: "")
    _ = SnippetWorkflows.resolve("{workflow:c}{workflow:s}{workflow:n}{workflow:q}", workflows: [clip, sel, none, opt], featureOn: true,
                                 clipboard: "Ablage", run: fake("x"))
    check(calls.map(\.2) == ["Ablage", "", nil, ""], "Eingabe im Snippet: Zwischenablage, Markierung leer, keine, gibby leer (\(calls.map(\.2)))")
    check(none.snippetReady && clip.snippetReady && opt.snippetReady && uuid.snippetReady && !sel.snippetReady
          && !Workflow(name: "P", keyword: "p", argument: .required).snippetReady
          && !Workflow(name: "L", keyword: "l", output: .list).snippetReady,
          "Auswahlfeld: Markierung, Pflicht-Argument, Ergebnisliste ausgegraut/ausgelassen")
}

/// Eingabequellen und Markierungs-Fallback (Fakes, ohne Bedienungshilfen).
@MainActor private func runInputs() {
    func w(_ i: WorkflowInput, _ a: WorkflowArgument = .optional) -> Workflow { Workflow(name: "W", keyword: "w", argument: a, input: i) }
    check(w(.query).resolveInput(query: "abc", clipboard: "x", selection: .text("y")) == .success("abc"), "Eingabe in gibby: Text nach dem Keyword")
    check(w(.clipboard).resolveInput(query: "abc", clipboard: "Ablage", selection: nil) == .success("Ablage"), "Zwischenablage")
    check(w(.clipboard).resolveInput(query: "abc", clipboard: nil, selection: nil) == .failure(.emptyClipboard), "Zwischenablage leer -> Hinweis")
    check(w(.selection).resolveInput(query: "abc", clipboard: "x", selection: .text("Markiert")) == .success("Markiert"), "Markierter Text")
    check(w(.selection).resolveInput(query: nil, clipboard: nil, selection: .noAccess) == .failure(.noAccess), "Markierung ohne Recht -> Hinweis")
    check(w(.selection).resolveInput(query: nil, clipboard: nil, selection: .empty) == .failure(.noSelection)
          && w(.selection).resolveInput(query: nil, clipboard: nil, selection: .text("")) == .failure(.noSelection)
          && w(.selection).resolveInput(query: nil, clipboard: nil, selection: nil) == .failure(.noSelection), "Keine Markierung -> Hinweis")
    check(w(.none).resolveInput(query: "abc", clipboard: "x", selection: .text("y")) == .success(nil), "Keine Eingabe")
    check(!WorkflowInputProblem.noAccess.message.isEmpty && WorkflowInputProblem.noAccess.message != "item.workflow.input.noAccess",
          "Hinweistext ohne Recht: \(WorkflowInputProblem.noAccess.message)")
    check(w(.clipboard, .required).needsQuery == false && w(.query, .required).needsQuery, "Pflicht-Argument nur bei Eingabe in gibby")

    // Vorschau im Untertitel: erste 40 Zeichen, ohne Lauf; Hinweis bei fehlender Eingabe
    let long = String(repeating: "abcdefghij", count: 10)
    var read = 0
    let p = w(.clipboard).inputPreview(clipboard: { read += 1; return long }, selection: nil)
    check(p == "„" + String(long.prefix(40)) + "…“" && read == 1, "Vorschau Zwischenablage: 40 Zeichen mit Auslassung (\(p ?? "-"))")
    check(w(.selection).inputPreview(clipboard: { "x" }, selection: .noAccess) == WorkflowInputProblem.noAccess.message,
          "Vorschau Markierung ohne Recht: Hinweis")
    read = 0
    check(w(.query).inputPreview(clipboard: { read += 1; return "x" }, selection: nil) == nil && read == 0,
          "Eingabe in gibby: keine Vorschau, Zwischenablage nicht gelesen")
    let wf = Workflow(id: "pv", name: "Format", keyword: "format", argument: .none, output: .replace, input: .selection)
    let item = SearchItem(id: "workflow:pv", kind: .workflow, title: "Format", subtitle: "Enter", path: nil, argument: "",
                          action: .workflow(id: "pv", argument: nil), icon: .symbol("bolt"))
    let other = SearchItem(id: "x", kind: .application, title: "X", subtitle: "s", path: nil, argument: "")
    let out = Workflow.previewInputs([SearchResult(item: item, score: 2), SearchResult(item: other, score: 1)], workflows: [wf],
                                     clipboard: { nil }, selection: .text("Hallo   Welt\nzwei"))
    check(out[0].item.subtitle == "„Hallo Welt“ · Enter" && out[1].item.subtitle == "s" && out[0].item.action == item.action,
          "Treffer zeigt Vorschau der Markierung (\(out[0].item.subtitle))")
}

/// Datenstruktur: Eingabe, Vorlagenkennung, „Auswahl ersetzen“, Import bleibt aus.
@MainActor private func runWorkflowData() {
    let old = Data(#"{"name":"Alt","keyword":"alt","language":"zsh","liveFilter":true,"output":"list"}"#.utf8)
    let a = try? JSONDecoder().decode(Workflow.self, from: old)
    check(a?.input == .query && a?.source == nil && a?.liveFilter == true, "Alte workflow.json: Eingabe in gibby, keine Vorlage")
    var w = Workflow(name: "Format", keyword: "format", output: .replace, liveFilter: true, input: .clipboard, source: "vorlage.format")
    let data = (try? JSONEncoder().encode(w)) ?? Data()
    let b = try? JSONDecoder().decode(Workflow.self, from: data)
    check(b?.input == .clipboard && b?.source == "vorlage.format" && b?.output == .replace && b?.liveFilter == false,
          "Eingabe, Vorlagenkennung, Ausgabe „replace“ gespeichert; Live-Filter nur mit Eingabe in gibby")
    let plain = String(decoding: (try? JSONEncoder().encode(Workflow(name: "P", keyword: "p"))) ?? Data(), as: UTF8.self)
    check(!plain.contains("source"), "Ohne Vorlage kein Feld source")
    check(WorkflowOutput.allCases.contains(.replace) && !WorkflowOutput.itemTargets.contains(.replace), "Ausgabe „Auswahl ersetzen“")
    w.enabled = true
    let imported = try? WorkflowPackage.read(WorkflowPackage.export(w))
    check(imported?.enabled == false && imported?.input == .clipboard, "Importierter Workflow bleibt aus")
}

/// Suche und Anzeige führen nie ein Skript aus; Snippet-Vorschau zeigt den Platzhalter.
@MainActor private func runNoRunOnSearch() {
    let mark = tempDir().appendingPathComponent("gelaufen")
    let (e, dir) = engine { c in
        c.setEnabled(feature: "workflows", true)
        c.snippets.items = [Snippet(id: "s1", name: "", keyword: "idsnip", text: "Neu: {workflow:mark} Ende")]
    }
    e.workflows.save(Workflow(id: "mark", name: "Mark", keyword: "mark", script: "touch '\(mark.path)'\necho x\n"))
    let snip = e.search("idsnip", limit: 9).first { if case .snippet = $0.item.action { true } else { false } }
    _ = e.search("snip neu", limit: 9)
    check(snip?.item.title.contains("{workflow:mark}") == true && !FileManager.default.fileExists(atPath: mark.path),
          "Suche/Vorschau: Platzhalter unausgewertet, kein Skriptlauf (\(snip?.item.title ?? "-"))")
    let clipW = Workflow(id: "cw", name: "Clip", keyword: "clipw", argument: .required, script: "echo x\n", input: .clipboard)
    e.workflows.save(clipW)
    let hit = e.search("clipw", limit: 9).first?.item
    if case .workflow = hit?.action {} else { check(false, "Zwischenablage-Workflow mit Pflicht-Argument direkt ausführbar (\(String(describing: hit?.action)))"); return }
    check(true, "Zwischenablage-Workflow mit Pflicht-Argument direkt ausführbar")
    try? FileManager.default.removeItem(at: dir)
}

/// Echter Lauf: Ausgabegrenze und Zeitlimit greifen, Eingabequelle als argv.
@MainActor private func runRealLimits() {
    let store = WorkflowStore(directory: tempDir().appendingPathComponent("wf"))
    func real(_ w: Workflow, _ arg: String? = nil, clip: String? = nil) -> Result<[String: String], SnippetWorkflows.Failure> {
        store.save(w)
        return SnippetWorkflows.resolve(SnippetWorkflows.token(w.keyword), workflows: [w], featureOn: true, clipboard: clip) { w, a in
            WorkflowRunner.run(w, argument: a, in: store.folder(id: w.id), maxOutput: SnippetWorkflows.maxOutput)
        }
    }
    if case .failure(let f) = real(Workflow(id: "big", name: "Gross", keyword: "big", script: "head -c 20000 /dev/zero | tr '\\0' x\n")) {
        check(f.message.contains("10 KB"), "Echter Lauf: über 10 KB -> Fehler (\(f.message))")
    } else { check(false, "Echter Lauf: über 10 KB -> Fehler") }
    let t0 = Date()
    if case .failure(let f) = real(Workflow(id: "slow", name: "Langsam", keyword: "slow", timeout: 1, script: "sleep 4\n")) {
        check(f.message.contains("1 s") && Date().timeIntervalSince(t0) < 3, "Echter Lauf: Zeitlimit beendet (\(f.message))")
    } else { check(false, "Echter Lauf: Zeitlimit beendet") }
    let echo = "print -r -- \"[${1-NONE}]\"\n"
    let viaClip = real(Workflow(id: "ec", name: "E", keyword: "ec", script: echo, input: .clipboard), clip: "a; touch X $(id)")
    let viaNone = real(Workflow(id: "en", name: "E", keyword: "en", argument: .required, script: echo, input: .none), clip: "egal")
    check((try? viaClip.get())?["ec"] == "[a; touch X $(id)]" && (try? viaNone.get())?["en"] == "[NONE]",
          "Zwischenablage nur als argv, Keine = kein argv")
    try? FileManager.default.removeItem(at: store.directory)
}

/// Neue Texte in de und en vorhanden und verschieden vom Schlüssel.
@MainActor private func runTexts30() {
    let core = ["item.workflow.replace", "item.workflow.input.emptyClipboard", "item.workflow.input.noSelection",
                "item.workflow.input.noAccess", "item.snippet.workflowOff", "item.snippet.workflowTooLarge"]
    let de = core.map { L10n.t($0) }
    L10n.set(language: "en")
    let en = core.map { L10n.t($0) }
    L10n.set(language: "de")
    check(zip(core, zip(de, en)).allSatisfy { k, p in p.0 != k && p.1 != k && p.0 != p.1 }, "Kerntexte de und en vorhanden (\(core.count))")
    let src = settingsSource("SettingsStrings.swift")
    let keys = ["wf.input", "wf.input.hint", "wf.in.query", "wf.in.clipboard", "wf.in.selection", "wf.in.none", "wf.out.replace",
                "snip.ph.row.hint", "snip.wf", "snip.wf.hint", "snip.wf.needsInput", "snip.wf.empty"]
        + Snippet.placeholders.map { "snip.ph." + $0.dropFirst().dropLast() + ".hint" }
    let missing = keys.filter { src.components(separatedBy: "\"\($0)\": \"").count != 3 }
    check(missing.isEmpty, "Einstellungstexte je einmal in de und en (fehlt: \(missing))")
}

private func settingsSource(_ file: String) -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return (try? String(contentsOf: root.appendingPathComponent("Sources/Gibby/Settings/" + file), encoding: .utf8)) ?? ""
}
