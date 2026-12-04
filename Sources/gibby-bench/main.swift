import Foundation
import GibbyCore

// Benchmark: Suchzeit je Tastendruck über 5.000 synthetische plus echte Apps, 500 Verlaufseinträge (`clip`)
// 2.000 erfundene Kontakte (Standardsuche und `contact`) und 2.000 erfundene Passwort-Einträge (`pass`, Fake-Anbieter).
// Exit 0 nur bei p99 < 2 ms.

struct SplitMix {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func pick<T>(_ a: [T]) -> T { a[Int(next() % UInt64(a.count))] }
}

let words = ["Pro", "Studio", "Code", "Photo", "Editor", "Manager", "Cloud", "Sync", "Mail", "Note", "Music",
             "Video", "Player", "Data", "Mission", "Control", "Terminal", "Office", "Design", "Light", "Room",
             "Book", "Reader", "Chat", "Talk", "Map", "Time", "Sheet", "Word", "Paint", "Draw", "Sound", "Mixer",
             "Server", "Admin", "Docker", "Desk", "Remote", "Viewer", "Builder", "Über", "Größe", "Café"]
var rng = SplitMix(state: 42)
var synthetic: [SearchItem] = []
for i in 0..<5000 {
    let count = 1 + Int(rng.next() % 3)
    var name = (0..<count).map { _ in rng.pick(words) }.joined(separator: rng.next() % 4 == 0 ? "" : " ")
    if rng.next() % 5 == 0 { name += " \(2020 + Int(rng.next() % 6))" }
    let p = "/Applications/Bench/\(i)/\(name).app"
    synthetic.append(SearchItem(id: p, kind: .application, title: name, subtitle: p, path: p, argument: p))
}

let real = AppScanner.scan(scopes: EngineConfig.default.appScopes)
let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gibby-bench-\(UUID().uuidString)")
ConfigStore(directory: dir).update { $0.clipboard.enabled = true; $0.contacts.enabled = true; $0.passwords.enabled = true }
let engine = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: dir))
engine.setItems(real + synthetic)
// Verlauf: 500 Einträge (Maximum), Texte aus denselben Wörtern, teils lang
var clipCfg = ClipboardConfig()
clipCfg.enabled = true
let now = Date()
for i in 0..<500 {
    let n = 3 + Int(rng.next() % 40)
    let text = (0..<n).map { _ in rng.pick(words) }.joined(separator: " ") + (i % 7 == 0 ? " Rechnung \(i)" : "")
    engine.clipboard.record(.text(text), app: "com.apple.Safari", config: clipCfg, now: now - Double(500 - i))
}
precondition(engine.clipboard.entries.count == 500)
// Kontakte: 2.000 erfundene Namen, Adressen unter example.com, Nummern aus dem 0100-Block
let first = ["Anna", "Jürgen", "Zoe", "Max", "Lena", "Paul", "Mia", "Felix", "Söhnke", "Clara", "Ben", "Ida"]
let last = ["Beispiel", "Muster", "Probe", "Müller-Test", "Platzhalter", "Fiktiv", "Erfunden", "Vorlage", "Schablone"]
let firms = ["", "", "Beispiel GmbH", "Muster AG", "Example Labs", "Probe & Co"]
struct BenchContacts: ContactSource {
    let list: [Contact]
    func contacts() throws -> [Contact] { list }
}
var people: [Contact] = []
for i in 0..<2000 {
    let f = rng.pick(first), l = rng.pick(last)
    people.append(Contact(id: "bench-\(i):ABPerson", name: f + " " + l, organization: rng.pick(firms),
                          emails: ["\(f.lowercased()).\(i)@example.com"], phones: ["+49 30 555 \(1000 + i)"]))
}
engine.contacts.reload(from: BenchContacts(list: people))
while engine.contacts.count < 2000 { usleep(1000) }
// Passwörter: Fake-Anbieter ohne CLI, Liste nur im Speicher
struct BenchPasswords: PasswordProvider {
    let id: PasswordProviderID
    let items: [PasswordItem]
    var executable: String? { nil }
    func status() -> PasswordStatus { .unlocked }
    func list() -> Result<[PasswordItem], PasswordError> { .success(items) }
    func value(_ field: PasswordField, id: String) -> Result<String, PasswordError> { .failure(.noValue) }
}
var vault: [PasswordItem] = []
for i in 0..<2000 {
    let p: PasswordProviderID = i % 2 == 0 ? .onePassword : .bitwarden
    vault.append(PasswordItem(provider: p, id: "pw-\(i)", title: rng.pick(words) + " " + rng.pick(last) + (i % 3 == 0 ? " Mail" : ""),
                              username: "\(rng.pick(first).lowercased()).\(i)@example.com", urls: ["https://h\(i % 97).example.org/login"],
                              hasTOTP: p == .bitwarden ? i % 5 == 0 : nil))
}
engine.passwordProviders = PasswordProviderID.allCases.map { p in BenchPasswords(id: p, items: vault.filter { $0.provider == p }) }
_ = engine.searchAsync("pass ", limit: 9) { _ in }
while engine.passwordStatus(.bitwarden).count != 1000 || engine.passwordStatus(.onePassword).count != 1000 { usleep(1000) }

let targets = ["safari", "google chrome", "mission control", "msnctl", "termnial", "visual studio code", "vsc",
               "system settings", "ffox", "photo editor", "zzqxv", "15*3+2", "=sqrt(16)", "ueber", "cafe",
               "clip rechnung", "clip mission control", "anna beispiel", "jurgen", "contact zoe.12@example",
               "contact 555 1234", "pass mail", "pass anna.4@example", "pass h12.example"]
var samples: [Double] = []
var worst: [String: Double] = [:]
let clock = ContinuousClock()
for round in 0..<40 {
    for t in targets {
        var q = ""
        for ch in t {
            q.append(ch)
            let start = clock.now
            let r = engine.search(q, limit: 9)
            let d = clock.now - start
            let ms = Double(d.components.attoseconds) / 1e15 + Double(d.components.seconds) * 1000
            if round > 0 { samples.append(ms); worst[q] = max(worst[q] ?? 0, ms) }
            precondition(!r.isEmpty || q == "contact ")   // `contact ` ohne Text: noch keine Treffer
        }
    }
}
samples.sort()
func pct(_ p: Double, _ samples: [Double]) -> Double { samples[min(samples.count - 1, Int(Double(samples.count) * p))] }
let p99 = pct(0.99, samples)
print("Items: \(real.count) echt + \(synthetic.count) synthetisch + 500 Verlauf + \(engine.contacts.count) Kontakte + \(vault.count) Passwörter, Messungen: \(samples.count)")
print(String(format: "p50 %.3f ms, p90 %.3f ms, p99 %.3f ms, max %.3f ms", pct(0.5, samples), pct(0.9, samples), p99, samples.last ?? 0))
let slow = worst.sorted { $0.value > $1.value }.prefix(5).map { String(format: "%@ %.3f", $0.key, $0.value) }
print("Langsamste Anfragen (max ms): " + slow.joined(separator: ", "))
print(p99 < 2 ? "PASS p99 < 2 ms" : "FAIL p99 >= 2 ms")
engine.clipboard.flush()
try? FileManager.default.removeItem(at: dir)
exit(p99 < 2 ? 0 : 1)
