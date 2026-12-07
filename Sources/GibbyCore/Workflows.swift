import Compression
import Foundation
import os

/// Argument nach dem Keyword: keins, optional oder Pflicht.
public enum WorkflowArgument: String, Codable, Sendable, CaseIterable { case none, optional, required }

/// Skriptsprache. Das Skript läuft immer als Datei über den Interpreter, nie per `-c`/`-e`.
public enum WorkflowLanguage: String, Codable, Sendable, CaseIterable {
    case zsh, osascript, python3, javascript

    /// Interpreter und Argumente vor dem Skriptpfad.
    var command: (path: String, arguments: [String]) {
        switch self {
        case .zsh: ("/bin/zsh", [])
        case .osascript: ("/usr/bin/osascript", [])
        case .python3: ("/usr/bin/python3", [])
        case .javascript: ("/usr/bin/osascript", ["-l", "JavaScript"])
        }
    }

    public var title: String {
        switch self {
        case .zsh: "zsh"
        case .osascript: "AppleScript"
        case .python3: "Python 3"
        case .javascript: "JavaScript"
        }
    }
}

/// Woher die Eingabe kommt: Text nach dem Keyword (Standard), Zwischenablage, markierter Text der vorigen App, keine.
public enum WorkflowInput: String, Codable, Sendable, CaseIterable { case query, clipboard, selection, none }

/// Markierter Text der vorigen App, gelesen beim Öffnen der Leiste (nur im Speicher).
public enum SelectionRead: Sendable, Equatable { case text(String), empty, noAccess }

/// Eingabe fehlt: Hinweis in der Leiste statt eines leeren Laufs.
public enum WorkflowInputProblem: Error, Sendable, Equatable {
    case emptyClipboard, noSelection, noAccess

    public var message: String { L10n.t("item.workflow.input." + String(describing: self)) }
}

/// Was mit der Ausgabe (stdout) passiert. `replace`: wie `paste`, ersetzt dabei die Markierung der vorigen App.
public enum WorkflowOutput: String, Codable, Sendable, CaseIterable {
    case notification, clipboard, paste, replace, list, none
    /// Abschnitte (JSON): `{"sections":[{"title":"Verben","items":["jump","bounce"]}]}`, je Abschnitt eine Trefferzeile.
    case sections

    /// Zeigt Trefferzeilen in der Leiste (Ergebnisliste, Abschnitte) statt die Ausgabe weiterzugeben.
    public var showsRows: Bool { self == .list || self == .sections }

    /// Ziele für einen gewählten Eintrag der Ergebnisliste.
    public static let itemTargets: [WorkflowOutput] = [.notification, .clipboard, .paste]
}

/// Keyword -> Skript -> Ausgabe. Liegt unter `<dataDirectory>/workflows/<id>/` als `workflow.json` plus `script`.
public struct Workflow: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var keyword: String
    public var argument: WorkflowArgument
    /// Woher die Eingabe kommt (`argument` gilt nur bei `.query`).
    public var input: WorkflowInput
    public var language: WorkflowLanguage
    public var output: WorkflowOutput
    /// Ziel eines gewählten Listeneintrags (nur bei `output == .list`), Wert ist dessen `arg`.
    public var itemOutput: WorkflowOutput
    /// Nur Ergebnisliste: Skript läuft bei jeder Eingabe neu (gedrosselt), sonst erst auf Enter.
    public var liveFilter: Bool
    /// Sekunden, danach wird das Skript beendet.
    public var timeout: Int
    public var enabled: Bool
    /// Skripttext. Steht in der Datei `script`, nicht in `workflow.json`.
    public var script: String
    /// Kennung der Vorlage, aus der der Workflow stammt (nur Hinweis, wird nicht angezeigt).
    public var source: String?

    public static let timeoutRange = 1...300

    public init(id: String = UUID().uuidString, name: String, keyword: String, argument: WorkflowArgument = .none,
                language: WorkflowLanguage = .zsh, output: WorkflowOutput = .notification, itemOutput: WorkflowOutput = .clipboard,
                liveFilter: Bool = false, timeout: Int = 10, enabled: Bool = true, script: String = "",
                input: WorkflowInput = .query, source: String? = nil) {
        self.id = id
        self.name = name
        self.keyword = keyword
        self.argument = argument
        self.language = language
        self.output = output
        self.itemOutput = itemOutput
        self.liveFilter = liveFilter
        self.timeout = timeout
        self.enabled = enabled
        self.script = script
        self.input = input
        self.source = source
    }

    enum CodingKeys: String, CodingKey {
        case id, name, keyword, argument, input, language, output, itemOutput, liveFilter, timeout, enabled, source
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.value(.id, UUID().uuidString)
        name = try c.decode(String.self, forKey: .name)
        keyword = try c.value(.keyword, "")
        argument = try c.value(.argument, .none)
        language = try c.decode(WorkflowLanguage.self, forKey: .language)
        output = try c.value(.output, .notification)
        itemOutput = try c.value(.itemOutput, .clipboard)
        liveFilter = try c.value(.liveFilter, false)
        let t = try c.value(.timeout, 10)
        timeout = min(Self.timeoutRange.upperBound, max(Self.timeoutRange.lowerBound, t))
        enabled = try c.value(.enabled, true)
        script = ""
        input = (try? c.decodeIfPresent(WorkflowInput.self, forKey: .input)) ?? .query
        source = (try? c.decodeIfPresent(String.self, forKey: .source)) ?? nil
        // Live-Filter nur mit Eingabe in gibby (sonst liefe das Skript mit dem Suchtext statt der gewählten Eingabe)
        if input != .query { liveFilter = false }
        if !WorkflowOutput.itemTargets.contains(itemOutput) { itemOutput = .clipboard }
    }

    /// Braucht Text nach dem Keyword (Pflicht-Argument bei Eingabe in gibby).
    public var needsQuery: Bool { input == .query && argument == .required }

    /// Im Snippet-Platzhalter wählbar: keine Eingabe nötig (Zwischenablage, keine, optionales Argument).
    /// Markierung und Pflicht-Argument „brauchen Eingabe“, Ergebnislisten liefern JSON statt Text.
    public var snippetReady: Bool { !output.showsRows && !needsQuery && input != .selection }

    /// Argument fürs Skript aus der aufgelösten Eingabe (siehe `resolveInput`).
    func scriptArgument(_ value: String?) -> String? {
        switch input {
        case .query: argument == .none ? nil : value
        case .clipboard, .selection: value
        case .none: nil
        }
    }

    /// Eingabe für einen Lauf aus der Leiste: `query` = Text nach dem Keyword, `clipboard` = Text der Zwischenablage,
    /// `selection` = beim Öffnen gelesene Markierung. Fehlt sie, ein Hinweis statt eines leeren Laufs.
    public func resolveInput(query: String?, clipboard: String?, selection: SelectionRead?) -> Result<String?, WorkflowInputProblem> {
        switch input {
        case .query: return .success(query)
        case .none: return .success(nil)
        case .clipboard:
            guard let clipboard, !clipboard.isEmpty else { return .failure(.emptyClipboard) }
            return .success(clipboard)
        case .selection:
            switch selection {
            case .text(let s) where !s.isEmpty: return .success(s)
            case .noAccess: return .failure(.noAccess)
            default: return .failure(.noSelection)
            }
        }
    }

    /// Vorschau der Eingabe für den Untertitel (erste 40 Zeichen, mit Auslassung) oder der Hinweis; nil bei Eingabe in
    /// gibby und keiner Eingabe. Führt nichts aus.
    public func inputPreview(clipboard: () -> String?, selection: SelectionRead?) -> String? {
        guard input == .clipboard || input == .selection else { return nil }
        switch resolveInput(query: nil, clipboard: input == .clipboard ? clipboard() : nil, selection: selection) {
        case .success(let v): return "„" + Snippet.preview(v ?? "", max: 40) + "“"
        case .failure(let p): return p.message
        }
    }

    /// Workflow-Treffer mit Eingabe aus Zwischenablage oder Markierung: Vorschau der Eingabe vor dem Untertitel.
    public static func previewInputs(_ results: [SearchResult], workflows: [Workflow], clipboard: () -> String?,
                                     selection: SelectionRead?) -> [SearchResult] {
        results.map { r in
            guard case .workflow(let id, _) = r.item.action, let w = workflows.first(where: { $0.id == id }),
                  let preview = w.inputPreview(clipboard: clipboard, selection: selection) else { return r }
            let i = r.item
            let item = SearchItem(id: i.id, kind: i.kind, title: i.title, subtitle: preview + " · " + i.subtitle, path: i.path,
                                  argument: i.argument, action: i.action, icon: i.icon, confirm: i.confirm, autocomplete: i.autocomplete)
            return SearchResult(item: item, score: r.score)
        }
    }

    /// Ordnername: nur Buchstaben, Ziffern, `-` und `_`.
    public static func isValidID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 64
            && id.unicodeScalars.allSatisfy { ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "-" || $0 == "_" }
    }

    /// Keyword ohne Leerraum (der Router trennt am ersten Leerzeichen).
    public static func cleanKeyword(_ s: String) -> String {
        String(s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }.map(Character.init))
    }

    /// Mitgelieferte Beispiele, alle aus.
    static var examples: [Workflow] {
        [
            Workflow(id: "example-uuid", name: L10n.t("workflow.example.uuid"), keyword: "uuid", output: .clipboard,
                     enabled: false, script: "uuidgen\n"),
            Workflow(id: "example-ip", name: L10n.t("workflow.example.ip"), keyword: "ip", output: .notification, enabled: false,
                     script: "iface=$(route -n get default 2>/dev/null | awk '/interface:/ {print $2}')\n"
                         + "ipconfig getifaddr \"${iface:-en0}\"\n"),
            Workflow(id: "example-lower", name: L10n.t("workflow.example.lower"), keyword: "lower", argument: .required,
                     language: .javascript, output: .paste, enabled: false,
                     script: "function run(argv) {\n  return argv[0].toLowerCase()\n}\n"),
        ]
    }
}

/// Eintrag der Ergebnisliste. Das Skript liefert JSON-Zeilen oder ein JSON-Array mit `title`, `subtitle`, `arg`.
public struct WorkflowItem: Sendable, Hashable {
    public let title: String
    public let subtitle: String
    public let arg: String

    public init(title: String, subtitle: String = "", arg: String) {
        self.title = title
        self.subtitle = subtitle
        self.arg = arg
    }

    /// Ungültige Zeilen und Einträge ohne `title` entfallen. Fehlt `arg`, gilt der Titel.
    public static func parse(_ text: String, limit: Int = 200) -> [WorkflowItem] {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let objects: [Any]
        if t.hasPrefix("[") {
            objects = (try? JSONSerialization.jsonObject(with: Data(t.utf8))) as? [Any] ?? []
        } else {
            objects = t.split(whereSeparator: \.isNewline).compactMap { line in
                try? JSONSerialization.jsonObject(with: Data(line.utf8))
            }
        }
        return objects.lazy.compactMap { o -> WorkflowItem? in
            guard let d = o as? [String: Any], let title = d["title"] as? String,
                  !title.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
            let arg = d["arg"] as? String ?? (d["arg"] as? NSNumber)?.stringValue ?? title
            return WorkflowItem(title: title, subtitle: d["subtitle"] as? String ?? "", arg: arg)
        }.prefix(limit).map { $0 }
    }
}

/// Zuletzt gelaufene Ergebnisliste eines Workflows (Einträge, Abschnitte oder Fehlertext). Nur im Speicher.
struct WorkflowList: Sendable {
    let id: String
    let query: String
    let items: [WorkflowItem]
    let error: String?
    var sections: [TranslationSection] = []
    var url: String? = nil
}

/// Workflows im Ordner `directory` (0700), je Workflow ein Unterordner (0700) mit `workflow.json` und `script` (0600).
/// Beim ersten Anlegen kommen die Beispiele dazu (aus). Änderungen posten `didChange`.
public final class WorkflowStore: @unchecked Sendable {
    public static let didChange = Notification.Name("GibbyWorkflowsDidChange")
    public static let maxScript = 256 * 1024
    static let maxManifest = 64 * 1024

    public let directory: URL
    private let state = OSAllocatedUnfairLock(initialState: [Workflow]())

    public init(directory: URL) {
        self.directory = directory
        let fresh = !FileManager.default.fileExists(atPath: directory.path)
        Self.makeDirectory(directory)
        if fresh { for w in Workflow.examples { write(w) } }
        let all = load()
        state.withLock { $0 = all }
    }

    /// Alle Workflows, nach Name sortiert.
    public var items: [Workflow] { state.withLock { $0 } }

    public func item(id: String) -> Workflow? { state.withLock { s in s.first { $0.id == id } } }

    public func folder(id: String) -> URL { directory.appendingPathComponent(id, isDirectory: true) }

    /// Neu oder geändert: Dateien schreiben, Liste aktualisieren, `didChange` posten.
    public func save(_ w: Workflow) {
        guard Workflow.isValidID(w.id) else { return }
        write(w)
        state.withLock { s in
            s.removeAll { $0.id == w.id }
            s.append(w)
            s.sort(by: Self.order)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    public func remove(id: String) {
        guard Workflow.isValidID(id) else { return }
        try? FileManager.default.removeItem(at: folder(id: id))
        state.withLock { $0.removeAll { $0.id == id } }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    private static func order(_ a: Workflow, _ b: Workflow) -> Bool {
        let r = a.name.localizedStandardCompare(b.name)
        return r != .orderedSame ? r == .orderedAscending : a.id < b.id
    }

    private func write(_ w: Workflow) {
        let dir = folder(id: w.id)
        Self.makeDirectory(dir)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let json = try? enc.encode(w) else { return }
        Self.writePrivate(json, to: dir.appendingPathComponent("workflow.json"))
        Self.writePrivate(Data(w.script.utf8), to: dir.appendingPathComponent("script"))
    }

    private func load() -> [Workflow] {
        let fm = FileManager.default
        let ids = (try? fm.contentsOfDirectory(atPath: directory.path)) ?? []
        return ids.filter(Workflow.isValidID).compactMap { id -> Workflow? in
            let dir = folder(id: id)
            guard let json = Self.read(dir.appendingPathComponent("workflow.json"), max: Self.maxManifest),
                  var w = try? JSONDecoder().decode(Workflow.self, from: json) else { return nil }
            w.id = id
            w.script = Self.read(dir.appendingPathComponent("script"), max: Self.maxScript).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return w
        }.sorted(by: Self.order)
    }

    private static func read(_ url: URL, max: Int) -> Data? {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber,
              size.intValue <= max else { return nil }
        return try? Data(contentsOf: url)
    }

    static func makeDirectory(_ dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    static func writePrivate(_ data: Data, to url: URL) {
        guard (try? data.write(to: url, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: Paket .gibbyworkflow

/// `.gibbyworkflow` = ZIP mit `workflow.json` und `script`. Lesen nur im Speicher (kein Entpacken auf die Platte),
/// höchstens 1 MB, nur diese zwei Einträge (ein Ordner davor ist erlaubt), gespeichert oder Deflate, CRC geprüft.
public enum WorkflowPackage {
    public static let fileExtension = "gibbyworkflow"
    public static let maxSize = 1 << 20

    public enum Failure: Error, Sendable, Equatable { case tooLarge, invalid }

    /// ZIP (ohne Kompression) mit `workflow.json` und `script`.
    public static func export(_ w: Workflow) -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        let json = (try? enc.encode(w)) ?? Data()
        return Zip.write([("workflow.json", json), ("script", Data(w.script.utf8))])
    }

    /// Workflow aus einem Paket, mit neuer ID. Wirft bei zu großen oder fehlerhaften Paketen.
    public static func read(_ data: Data) throws -> Workflow {
        guard data.count <= maxSize else { throw Failure.tooLarge }
        let files = try Zip.read(data, limits: ["workflow.json": WorkflowStore.maxManifest, "script": WorkflowStore.maxScript])
        guard let json = files["workflow.json"], let script = files["script"],
              var w = try? JSONDecoder().decode(Workflow.self, from: json),
              let text = String(data: script, encoding: .utf8) else { throw Failure.invalid }
        let name = w.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 200, w.keyword.count <= 64, Workflow.cleanKeyword(w.keyword) == w.keyword
        else { throw Failure.invalid }
        w.id = UUID().uuidString
        w.name = name
        w.script = text
        // Importiert bleibt aus, bis der Nutzer ihn einschaltet
        w.enabled = false
        return w
    }
}

/// Minimales ZIP: schreibt gespeicherte Einträge, liest gespeicherte und Deflate-Einträge (kein ZIP64, keine Verschlüsselung).
enum Zip {
    static func write(_ entries: [(name: String, data: Data)]) -> Data {
        var out = Data(), central = Data()
        for e in entries {
            let name = Data(e.name.utf8), crc = CRC32.checksum(e.data), offset = UInt32(out.count)
            out.le32(0x0403_4b50); out.le16(20); out.le16(0x0800); out.le16(0); out.le16(0); out.le16(0x21)
            out.le32(crc); out.le32(UInt32(e.data.count)); out.le32(UInt32(e.data.count)); out.le16(UInt16(name.count)); out.le16(0)
            out.append(name)
            out.append(e.data)
            central.le32(0x0201_4b50); central.le16(0x0314); central.le16(20); central.le16(0x0800); central.le16(0)
            central.le16(0); central.le16(0x21); central.le32(crc); central.le32(UInt32(e.data.count)); central.le32(UInt32(e.data.count))
            central.le16(UInt16(name.count)); central.le16(0); central.le16(0); central.le16(0); central.le16(0)
            central.le32(UInt32(0o100600) << 16); central.le32(offset)
            central.append(name)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        out.le32(0x0605_4b50); out.le16(0); out.le16(0); out.le16(UInt16(entries.count)); out.le16(UInt16(entries.count))
        out.le32(UInt32(central.count)); out.le32(cdOffset); out.le16(0)
        return out
    }

    /// Einträge nach Dateiname (letzte Pfadkomponente). `limits`: erlaubte Namen mit Höchstgröße entpackt.
    /// Verzeichnisse, `__MACOSX/`, `.DS_Store` und AppleDouble (`._*`) werden übersprungen, alles andere ist ein Fehler.
    static func read(_ data: Data, limits: [String: Int]) throws -> [String: Data] {
        let b = [UInt8](data)
        func u16(_ o: Int) throws -> Int {
            guard o >= 0, o + 2 <= b.count else { throw WorkflowPackage.Failure.invalid }
            return Int(b[o]) | Int(b[o + 1]) << 8
        }
        func u32(_ o: Int) throws -> Int {
            guard o >= 0, o + 4 <= b.count else { throw WorkflowPackage.Failure.invalid }
            return Int(b[o]) | Int(b[o + 1]) << 8 | Int(b[o + 2]) << 16 | Int(b[o + 3]) << 24
        }
        guard b.count >= 22 else { throw WorkflowPackage.Failure.invalid }
        var eocd = -1
        for o in stride(from: b.count - 22, through: max(0, b.count - 22 - 65535), by: -1) {
            if try u32(o) == 0x0605_4b50 { eocd = o; break }
        }
        guard eocd >= 0 else { throw WorkflowPackage.Failure.invalid }
        let count = try u16(eocd + 10), cdOffset = try u32(eocd + 16)
        guard count <= 16 else { throw WorkflowPackage.Failure.invalid }
        var files: [String: Data] = [:]
        var p = cdOffset
        for _ in 0..<count {
            guard try u32(p) == 0x0201_4b50 else { throw WorkflowPackage.Failure.invalid }
            let flags = try u16(p + 8), method = try u16(p + 10), crc = try u32(p + 16)
            let csize = try u32(p + 20), usize = try u32(p + 24)
            let nlen = try u16(p + 28), xlen = try u16(p + 30), clen = try u16(p + 32), local = try u32(p + 42)
            guard p + 46 + nlen <= b.count, let name = String(bytes: b[(p + 46)..<(p + 46 + nlen)], encoding: .utf8)
            else { throw WorkflowPackage.Failure.invalid }
            p += 46 + nlen + xlen + clen
            let base = (name as NSString).lastPathComponent
            if name.hasSuffix("/") || name.hasPrefix("__MACOSX/") || base == ".DS_Store" || base.hasPrefix("._") { continue }
            guard let limit = limits[base], files[base] == nil, flags & 1 == 0, method == 0 || method == 8,
                  name.split(separator: "/").count <= 2, !name.hasPrefix("/"), !name.contains("..")
            else { throw WorkflowPackage.Failure.invalid }
            guard usize <= limit else { throw WorkflowPackage.Failure.tooLarge }
            guard try u32(local) == 0x0403_4b50 else { throw WorkflowPackage.Failure.invalid }
            let start = local + 30 + (try u16(local + 26)) + (try u16(local + 28))
            guard start + csize <= b.count else { throw WorkflowPackage.Failure.invalid }
            let raw = Data(b[start..<(start + csize)])
            let body: Data
            if method == 0 {
                guard csize == usize else { throw WorkflowPackage.Failure.invalid }
                body = raw
            } else {
                guard let d = Inflate.raw(raw, size: usize) else { throw WorkflowPackage.Failure.invalid }
                body = d
            }
            guard CRC32.checksum(body) == UInt32(crc) else { throw WorkflowPackage.Failure.invalid }
            files[base] = body
        }
        return files
    }
}

/// Deflate über das Compression-Framework (`COMPRESSION_ZLIB` = rohes Deflate wie in ZIP).
enum Inflate {
    /// Genau `size` Bytes, sonst nil (schützt vor falschen Größenangaben).
    static func raw(_ data: Data, size: Int) -> Data? {
        if size == 0 { return data.isEmpty || data == Data([3, 0]) ? Data() : nil }
        var out = [UInt8](repeating: 0, count: size + 1)
        let n = data.withUnsafeBytes { src -> Int in
            guard let base = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(&out, out.count, base, data.count, nil, COMPRESSION_ZLIB)
        }
        return n == size ? Data(out.prefix(size)) : nil
    }
}

enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i in
        (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data { c = table[Int((c ^ UInt32(byte)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

private extension Data {
    mutating func le16(_ v: UInt16) { append(UInt8(v & 0xFF)); append(UInt8(v >> 8)) }
    mutating func le32(_ v: UInt32) { for s in stride(from: 0, to: 32, by: 8) { append(UInt8((v >> UInt32(s)) & 0xFF)) } }
}
