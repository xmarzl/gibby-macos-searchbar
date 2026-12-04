import Foundation
import GibbyCore

// Selbsttests Phase 8: Workflows (Speicherung, Argument ohne Injection, Zeitlimit, Ausgabegrenze, Ergebnisliste,
// Import/Export) und Universal Actions je Typ. Nur Beispieltexte.

private func perms(_ path: String) -> Int {
    ((try? FileManager.default.attributesOfItem(atPath: path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
}

private func run(_ store: WorkflowStore, _ w: Workflow, _ arg: String? = nil) -> WorkflowRun {
    store.save(w)
    return WorkflowRunner.run(w, argument: arg, in: store.folder(id: w.id))
}

@MainActor func runCorePhase8() {
    print("== core (Phase 8)")
    let fm = FileManager.default
    let (wfe, dir) = engine { _ in }
    let store = wfe.workflows

    // Beispiele und Dateirechte
    let ex = store.items
    check(ex.count == 3 && Set(ex.map(\.keyword)) == ["uuid", "ip", "lower"] && ex.allSatisfy { !$0.enabled },
          "3 Beispiel-Workflows, alle aus (\(ex.map(\.keyword)))")
    let uuidDir = store.folder(id: "example-uuid")
    check(perms(store.directory.path) == 0o700 && perms(uuidDir.path) == 0o700, "Workflow-Ordner 0700")
    check(perms(uuidDir.appendingPathComponent("workflow.json").path) == 0o600
          && perms(uuidDir.appendingPathComponent("script").path) == 0o600, "workflow.json und script 0600")
    check(wfe.route("uuid") == .standard("uuid") && wfe.route("lower Abc") == .standard("lower Abc"),
          "Beispiele aus -> kein Routing")
    let uuid = run(store, store.item(id: "example-uuid")!)
    check(uuid.status == .ok && UUID(uuidString: uuid.output) != nil, "Beispiel uuid liefert eine UUID (\(uuid.output))")
    let lower = run(store, store.item(id: "example-lower")!, "Hallo WELT Äpfel")
    check(lower.status == .ok && lower.output == "hallo welt äpfel", "Beispiel lower (JavaScript) -> \(lower.output)")
    store.remove(id: "example-ip")
    let reopened = WorkflowStore(directory: store.directory)
    check(reopened.items.count == 2 && reopened.item(id: "example-uuid")?.script == "uuidgen\n"
          && !fm.fileExists(atPath: store.folder(id: "example-ip").path), "Neustart lädt die Liste, gelöschtes Beispiel bleibt weg")

    // Argument nur als argv: keine Injection
    let evil = #"a; touch INJ1 $(touch INJ2) `touch INJ3` " ' \"x\" $HOME & | > INJ4"#
    let echo = Workflow(id: "echo", name: "Echo", keyword: "echo", argument: .required, output: .clipboard,
                        script: "print -r -- \"$1\"\nprint -r -- \"$GIBBY_QUERY\"\npwd -P\n")
    let e1 = run(store, echo, evil)
    let lines = e1.output.components(separatedBy: "\n")
    let folder = realpath(store.folder(id: "echo").path, nil).map { p in defer { free(p) }; return String(cString: p) } ?? ""
    check(e1.status == .ok && lines.count == 3 && lines[0] == evil && lines[1] == evil, "zsh: Argument unverändert in $1 und GIBBY_QUERY")
    check(lines.count == 3 && lines[2] == folder, "Arbeitsordner = Workflow-Ordner")
    let injected = ((try? fm.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix("INJ") }
    check(injected.isEmpty, "zsh: ; $() ` \" ' führen nichts aus (\(injected))")
    let apple = Workflow(id: "apple", name: "A", keyword: "a", argument: .required, language: .osascript,
                         script: "on run argv\n  return item 1 of argv\nend run\n")
    check(run(store, apple, evil).output == evil, "AppleScript: Argument unverändert in argv")
    let js = Workflow(id: "js", name: "J", keyword: "j", argument: .required, language: .javascript,
                      script: "function run(argv) { return argv[0] }\n")
    check(run(store, js, evil).output == evil, "JavaScript: Argument unverändert in argv")
    let none = Workflow(id: "none", name: "N", keyword: "n", script: "print -r -- \"[$#][$GIBBY_QUERY]\"\n")
    check(run(store, none, "egal").output == "[0][]", "Argument keins -> kein argv, GIBBY_QUERY leer")

    // Zeitlimit, Abbruch, Ausgabegrenze, Fehler
    let slow = Workflow(id: "slow", name: "Langsam", keyword: "slow", timeout: 1, script: "sleep 8 &\nsleep 8\necho fertig\n")
    let clock = ContinuousClock()
    var start = clock.now
    let s1 = run(store, slow)
    check(s1.status == .timedOut && clock.now - start < .seconds(3), "Zeitlimit 1 s greift, auch mit Kindprozess (\(clock.now - start))")
    check(s1.failureText(slow)?.contains("1 s") == true, "Zeitlimit-Text: \(s1.failureText(slow) ?? "-")")
    start = clock.now
    let deadline = Date().addingTimeInterval(0.3)
    let c1 = WorkflowRunner.run(slow, argument: nil, in: store.folder(id: "slow"), isCancelled: { Date() > deadline })
    check(c1.status == .cancelled && clock.now - start < .seconds(1), "Abbruch beendet den Lauf")
    let bg = Workflow(id: "bg", name: "Hintergrund", keyword: "bg", script: "sleep 3 &\necho ok\n")
    start = clock.now
    let b1 = run(store, bg)
    check(b1.status == .ok && b1.output == "ok" && clock.now - start < .seconds(2),
          "Hintergrund-Kindprozess hält stdout: Lauf kehrt sauber zurück (\(clock.now - start))")
    let big = Workflow(id: "big", name: "Groß", keyword: "big", script: "yes 0123456789 | head -c 2000000\n")
    check(run(store, big).status == .tooLarge, "stdout über 1 MB -> abgelehnt")
    let fail = Workflow(id: "fail", name: "Fehler", keyword: "fail", script: "echo kaputt >&2\nexit 3\n")
    let f1 = run(store, fail)
    check(f1.status == .failed && f1.exitCode == 3 && f1.failureText(fail) == "Fehler: kaputt", "Exit 3 -> stderr in der Statuszeile")

    // Ergebnisliste parsen
    let items = WorkflowItem.parse("{\"title\":\"A\",\"subtitle\":\"s\",\"arg\":\"1\"}\nkein json\n{\"subtitle\":\"ohne\"}\n{\"title\":\"B\"}\n")
    check(items == [WorkflowItem(title: "A", subtitle: "s", arg: "1"), WorkflowItem(title: "B", arg: "B")],
          "JSON-Zeilen: ungültige und titellose entfallen, arg fehlt -> Titel")
    check(WorkflowItem.parse(" [{\"title\":\"X\",\"arg\":2},{\"title\":\"\"},5]") == [WorkflowItem(title: "X", arg: "2")],
          "JSON-Array, Zahl als arg")
    check(WorkflowItem.parse("").isEmpty && WorkflowItem.parse("[kaputt").isEmpty && WorkflowItem.parse("nur text").isEmpty,
          "leere und kaputte Ausgabe -> keine Einträge")
    let many = (0..<300).map { "{\"title\":\"t\($0)\"}" }.joined(separator: "\n")
    check(WorkflowItem.parse(many).count == 200, "höchstens 200 Einträge")

    // Router und Suche
    check(wfe.route("echo hallo welt") == .workflow(echo, "hallo welt"), "Route echo hallo welt")
    check(wfe.search("echo hallo", limit: 9).first?.item.action == .workflow(id: "echo", argument: "hallo"), "echo hallo -> ausführen")
    let needs = wfe.search("echo ", limit: 9).first?.item
    check(needs?.action == .autocomplete("echo ") && needs?.subtitle == "Argument eingeben", "Pflicht-Argument fehlt -> Hinweis")
    check(wfe.search("echo", limit: 9).first?.item.action == .autocomplete("echo "), "Keyword mit Pflicht-Argument vervollständigt")
    check(wfe.search("n", limit: 9).contains { $0.item.action == .workflow(id: "none", argument: nil) }, "Keyword ohne Argument führt aus")
    var opt = Workflow(id: "opt", name: "Optional", keyword: "optw", argument: .optional, script: "echo $1\n")
    store.save(opt)
    let optItem = wfe.search("optw", limit: 9).first?.item
    check(optItem?.action == .workflow(id: "opt", argument: nil) && optItem?.autocomplete == "optw ", "optional: Enter führt aus, Tab vervollständigt")
    check(wfe.search("?", limit: 50).contains { $0.item.title == "echo" }, "? listet Workflow-Keywords")
    opt.enabled = false
    store.save(opt)
    check(wfe.route("optw x") == .standard("optw x"), "deaktivierter Workflow -> kein Routing")

    // Ergebnisliste: auf Enter (gecacht) und live
    let list = Workflow(id: "list", name: "Liste", keyword: "liste", argument: .optional, output: .list, itemOutput: .paste,
                        script: "print -r -- '{\"title\":\"Eins\",\"arg\":\"1\"}'\nprint -r -- \"{\\\"title\\\":\\\"Zwei $1\\\",\\\"arg\\\":\\\"2\\\"}\"\n")
    store.save(list)
    check(wfe.route("liste") == .workflow(list, ""), "Listen-Keyword ohne Leerzeichen -> Liste")
    let before = wfe.search("liste ab", limit: 9).first?.item
    check(before?.action == .workflow(id: "list", argument: "ab"), "Liste vor dem Lauf: Enter führt aus")
    wfe.cacheWorkflowList(list, query: "ab", run: run(store, list, "ab"))
    let shown = wfe.search("liste ab", limit: 9).map(\.item)
    check(shown.map(\.title) == ["Eins", "Zwei ab"] && shown.last?.action == .workflowItem(id: "list", arg: "2"),
          "Liste nach dem Lauf: Einträge mit Folgeaktion (\(shown.map(\.title)))")
    var live = list
    live.liveFilter = true
    store.save(live)
    _ = wfe.searchAsync("x", limit: 9) { _ in }
    let u = Updates()
    let token = wfe.searchAsync("liste xy", limit: 9) { u.add($0) }
    check(u.list.first?.first?.item.subtitle == "lädt …", "live: erst „lädt …“")
    _ = u.done.wait(timeout: .now() + 5)
    check(u.list.count == 2 && u.list[1].map(\.item.title) == ["Eins", "Zwei xy"], "live: Skript läuft mit der Eingabe (\(u.list.last?.map(\.item.title) ?? []))")
    token.cancel()
    let u2 = Updates(), u3 = Updates()
    let t2 = wfe.searchAsync("liste a", limit: 9) { u2.add($0) }
    _ = wfe.searchAsync("liste ab", limit: 9) { u3.add($0) }
    t2.cancel()
    _ = u3.done.wait(timeout: .now() + 5)
    check(u2.list.count == 1 && u3.list.last?.last?.item.title == "Zwei ab", "live: neuere Eingabe bricht den alten Lauf ab")

    // Keyword-Kollisionen: eingebaut, System, Websuche, anderer aktiver Workflow
    check(wfe.keywordConflict("lock", ignoring: nil) == "Bildschirm sperren" && wfe.keywordConflict("wiki", ignoring: nil) == "Wikipedia"
          && wfe.keywordConflict("gibby", ignoring: nil) != nil && wfe.keywordConflict("ECHO", ignoring: nil) == "Echo",
          "Kollision mit System, Websuche, gibby, anderem Workflow")
    check(wfe.keywordConflict("echo", ignoring: "echo") == nil && wfe.keywordConflict("frei123", ignoring: nil) == nil
          && wfe.keywordConflict("uuid", ignoring: nil) == nil, "eigenes Keyword, freies und deaktiviertes -> keine Kollision")

    // Funktion aus
    ConfigStore(directory: dir).update { $0.setEnabled(feature: "workflows", false) }
    check(waitFor { wfe.route("echo x") == .standard("echo x") }, "Workflows aus -> kein Routing")

    runPackages(store)
    runActions()
    try? fm.removeItem(at: dir)
}

/// Import/Export .gibbyworkflow.
@MainActor private func runPackages(_ store: WorkflowStore) {
    let w = Workflow(name: "Paket", keyword: "paket", argument: .optional, language: .python3, output: .list, liveFilter: true,
                     timeout: 20, script: "import sys\nprint(sys.argv[1:])\n")
    let data = WorkflowPackage.export(w)
    let back = try? WorkflowPackage.read(data)
    check(back?.name == "Paket" && back?.keyword == "paket" && back?.language == .python3 && back?.output == .list
          && back?.liveFilter == true && back?.timeout == 20 && back?.script == w.script && back?.id != w.id,
          "Export -> Import: gleicher Inhalt, neue ID")
    func rejects(_ d: Data, _ label: String, _ want: WorkflowPackage.Failure = .invalid) {
        var got: WorkflowPackage.Failure?
        do { _ = try WorkflowPackage.read(d) } catch let f as WorkflowPackage.Failure { got = f } catch {}
        check(got == want, "Import lehnt ab: \(label) (\(got.map { "\($0)" } ?? "angenommen"))")
    }
    rejects(Data("kein zip".utf8), "kein ZIP")
    rejects(Data(), "leer")
    rejects(Data(repeating: 0, count: WorkflowPackage.maxSize + 1), "über 1 MB", .tooLarge)
    rejects(data.prefix(data.count - 30), "abgeschnitten")
    var flipped = data
    flipped[50] ^= 0xFF
    rejects(flipped, "CRC falsch")
    let json = (try? JSONEncoder().encode(w)) ?? Data()
    rejects(Zip(entries: [("workflow.json", json)]).data, "ohne Skript")
    rejects(Zip(entries: [("workflow.json", Data("{kaputt".utf8)), ("script", Data("x".utf8))]).data, "kaputte workflow.json")
    rejects(Zip(entries: [("workflow.json", json), ("script", Data("x".utf8)), ("../evil", Data("x".utf8))]).data, "fremder Eintrag")
    rejects(Zip(entries: [("workflow.json", json), ("script", Data(count: WorkflowStore.maxScript + 1))]).data, "Skript zu groß", .tooLarge)
    var badKw = w
    badKw.keyword = "zwei worte"
    rejects(Zip(entries: [("workflow.json", (try? JSONEncoder().encode(badKw)) ?? Data()), ("script", Data("x".utf8))]).data,
            "Keyword mit Leerzeichen")

    // Von macOS gepackt (Deflate, Ordner davor): wird angenommen
    let src = tempDir().appendingPathComponent("Paket")
    try? FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
    try? json.write(to: src.appendingPathComponent("workflow.json"))
    try? Data(String(repeating: "echo hallo\n", count: 200).utf8).write(to: src.appendingPathComponent("script"))
    let zip = src.deletingLastPathComponent().appendingPathComponent("paket.gibbyworkflow")
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-c", "-k", "--keepParent", src.path, zip.path]
    try? p.run()
    p.waitUntilExit()
    let deflated = (try? Data(contentsOf: zip)).flatMap { try? WorkflowPackage.read($0) }
    check(deflated?.script.count == 2200 && deflated?.name == "Paket", "ditto-ZIP (Deflate, Ordner) wird gelesen")
    try? FileManager.default.removeItem(at: src.deletingLastPathComponent())
    _ = store
}

/// Universal Actions je Typ.
@MainActor private func runActions() {
    let (e, dir) = engine {
        $0.snippets.items = [Snippet(id: "s1", name: "Gruß", keyword: "mfg", text: "Viele Grüße")]
        $0.clipboard.enabled = true
    }
    let wf = Workflow(id: "arg", name: "Mit Argument", keyword: "mitarg", argument: .required, script: "echo $1\n")
    e.workflows.save(wf)
    e.workflows.save(Workflow(id: "noarg", name: "Ohne Argument", keyword: "ohnearg", script: "echo\n"))
    func kinds(_ item: SearchItem?) -> [UniversalAction.Kind] { item.flatMap { e.actions(for: $0) }?.actions.map(\.kind) ?? [] }

    let app = e.search("safari", limit: 9).first?.item
    let fileKinds: [UniversalAction.Kind] = [.open, .openWith, .reveal, .copyPath, .quickLook, .trash, .workflow("arg")]
    check(kinds(app) == fileKinds && e.actions(for: app!)?.subject == .file("/Applications/Safari.app"),
          "App: Öffnen, Öffnen mit, Finder, Pfad, Quick Look, Papierkorb + Workflow mit Argument")
    let trash = e.actions(for: app!)?.actions.first { $0.kind == .trash }
    check(trash?.confirm == true && e.actions(for: app!)?.actions.filter(\.confirm).count == 1, "nur Papierkorb mit Bestätigung")
    let file = SearchItem(id: "/tmp/a.pdf", kind: .file, title: "a.pdf", subtitle: "", path: "/tmp/a.pdf", argument: "/tmp/a.pdf")
    check(kinds(file) == fileKinds, "Datei: gleiche Aktionen")
    let calc = e.search("15*3", limit: 9).first?.item
    check(kinds(calc) == [.copy, .paste, .webSearch("https://duckduckgo.com/?q=45"), .uppercase, .lowercase, .saveSnippet, .workflow("arg")]
          && e.actions(for: calc!)?.subject == .text("45"), "Rechner-Ergebnis: Text-Aktionen")
    e.clipboard.record(.text("Kopierter Text"), app: nil, config: ConfigStore(directory: dir).config.clipboard)
    let clip = e.search("clip ", limit: 9).first?.item
    check(e.actions(for: clip!)?.subject == .text("Kopierter Text") && kinds(clip).first == .copy, "Verlaufseintrag: Text-Aktionen")
    check(e.actions(for: e.search("mfg", limit: 9).first!.item)?.subject == .text("Viele Grüße"), "Snippet: Text")
    let url = e.search("example.org", limit: 9).first?.item
    check(kinds(url) == [.openURL, .copyURL, .workflow("arg")] && e.actions(for: url!)?.subject == .url("https://example.org"),
          "URL: Öffnen, Kopieren")
    let bookmark = SearchItem(id: "web:x", kind: .webSearch, title: "X", subtitle: "", path: nil, argument: "https://example.org/x")
    check(Array(kinds(bookmark).prefix(2)) == [.openURL, .copyURL], "Lesezeichen: Öffnen, Kopieren")
    check(e.actions(for: e.search("lock", limit: 9).first!.item) == nil, "Systembefehl: keine Aktionen")
    let all = e.actions(for: app!)!.actions
    check(UniversalActions.filter(all, "pfad").first?.kind == .copyPath && UniversalActions.filter(all, "ql").first?.kind == .quickLook
          && UniversalActions.filter(all, "").count == all.count && UniversalActions.filter(all, "zzzq").isEmpty,
          "Aktionen per Tippen filterbar (pfad, ql)")
    let rs = ConfigStore(directory: dir)
    rs.update { $0.setEnabled(feature: "actions", false) }
    check(waitFor { e.actions(for: app!) == nil }, "Universal Actions aus -> keine Aktionen")
    rs.update { $0.setEnabled(feature: "actions", true); $0.setEnabled(feature: "workflows", false); $0.setEnabled(feature: "snippets", false) }
    check(waitFor { kinds(calc).count == 5 && !kinds(calc).contains(.saveSnippet) }, "ohne Snippets und Workflows: keine Aktionen dafür")
    try? FileManager.default.removeItem(at: dir)
}

/// ZIP für Tests (gespeichert), Einträge in beliebiger Form.
private struct Zip {
    let entries: [(String, Data)]
    var data: Data {
        // Kein Zugriff auf den internen Schreiber: Export eines Workflows als Vorlage ist zu starr, daher hier nachgebaut.
        var out = Data(), central = Data()
        func le16(_ d: inout Data, _ v: Int) { d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF)) }
        func le32(_ d: inout Data, _ v: UInt32) { for s in [0, 8, 16, 24] { d.append(UInt8((v >> UInt32(s)) & 0xFF)) } }
        for (name, body) in entries {
            let n = Data(name.utf8), crc = crc32(body), off = UInt32(out.count)
            le32(&out, 0x0403_4b50); le16(&out, 20); le16(&out, 0); le16(&out, 0); le16(&out, 0); le16(&out, 0)
            le32(&out, crc); le32(&out, UInt32(body.count)); le32(&out, UInt32(body.count)); le16(&out, n.count); le16(&out, 0)
            out.append(n); out.append(body)
            le32(&central, 0x0201_4b50); le16(&central, 20); le16(&central, 20); le16(&central, 0); le16(&central, 0)
            le16(&central, 0); le16(&central, 0); le32(&central, crc); le32(&central, UInt32(body.count)); le32(&central, UInt32(body.count))
            le16(&central, n.count); le16(&central, 0); le16(&central, 0); le16(&central, 0); le16(&central, 0); le32(&central, 0)
            le32(&central, off)
            central.append(n)
        }
        let cd = UInt32(out.count)
        out.append(central)
        le32(&out, 0x0605_4b50); le16(&out, 0); le16(&out, 0); le16(&out, entries.count); le16(&out, entries.count)
        le32(&out, UInt32(central.count)); le32(&out, cd); le16(&out, 0)
        return out
    }

    private func crc32(_ d: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in d {
            c ^= UInt32(b)
            for _ in 0..<8 { c = c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        }
        return c ^ 0xFFFF_FFFF
    }
}
