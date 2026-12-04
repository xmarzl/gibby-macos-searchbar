import AppKit
import GibbyCore

// Erfundene Demo-Daten (nur Systemapps, example.com/.net, Telefonnummern 555), echte Suchmaschine mit Fake-Anbietern.
// HOME zeigt (per render-media.sh) auf einen leeren Temp-Ordner: Config, Verlauf, Mails liegen nur dort.

struct DemoMusic: MusicPlayer {
    var isRunning: Bool { true }
    var isAuthorized: Bool { true }
    func nowPlaying() -> Result<NowPlaying?, MusicError> {
        .success(NowPlaying(title: "Blue Morning", artist: "The Example Trio", album: "Demo Sessions", playing: true))
    }
    func search(_ query: String, isCancelled: () -> Bool) -> Result<[MusicHit], MusicError> {
        let all = [MusicHit(kind: .playlist, id: "p1", title: "Jazz for a Rainy Day", detail: "24 songs"),
                   MusicHit(kind: .album, id: "a1", title: "Late Night Jazz", detail: "The Example Trio"),
                   MusicHit(kind: .track, id: "t1", title: "Jazz Waltz in Blue", detail: "Demo Quartet · Sample Standards"),
                   MusicHit(kind: .track, id: "t2", title: "Cool Jazz Morning", detail: "Anna Example · Placeholder Live")]
        let q = query.lowercased()
        return .success(all.filter { $0.title.lowercased().contains(q) })
    }
}

/// Erfundener Tresor. Liefert nie ein echtes Geheimnis und startet nie `op` oder `bw`.
struct DemoVault: PasswordProvider {
    var id: PasswordProviderID { .onePassword }
    var executable: String? { "/nonexistent/demo" }
    func status() -> PasswordStatus { .unlocked }
    func list() -> Result<[PasswordItem], PasswordError> {
        .success([
            PasswordItem(provider: .onePassword, id: "d1", title: "Example Mail", username: "anna@example.com",
                         urls: ["https://mail.example.com"], hasTOTP: true),
            PasswordItem(provider: .onePassword, id: "d2", title: "Demo Mail Server", username: "admin",
                         urls: ["https://mx.example.net"]),
            PasswordItem(provider: .onePassword, id: "d3", title: "Sample Shop", username: "anna.example",
                         urls: ["https://shop.example.org"]),
            PasswordItem(provider: .onePassword, id: "d4", title: "Home Wi-Fi", username: "", urls: []),
        ])
    }
    func value(_ field: PasswordField, id: String) -> Result<String, PasswordError> { .success("demo-value") }
}

@MainActor
enum Demo {
    static var engine: SearchEngine!
    static var home: String { NSHomeDirectory() }
    static var logo: NSImage!

    /// Systemapps, die die Demo kennt (kein Scan des echten /Applications).
    static let appPaths = [
        "/Applications/Safari.app", "/System/Applications/System Settings.app", "/System/Applications/Shortcuts.app",
        "/System/Applications/Siri.app", "/System/Applications/Stickies.app", "/System/Applications/Calendar.app",
        "/System/Applications/Music.app", "/System/Applications/Notes.app", "/System/Applications/Preview.app",
        "/System/Applications/Calculator.app", "/System/Applications/Mail.app", "/System/Applications/Maps.app",
        "/System/Applications/Photos.app", "/System/Applications/TextEdit.app", "/System/Applications/Dictionary.app",
        "/System/Applications/Utilities/Screen Sharing.app", "/System/Applications/Utilities/System Information.app",
        "/System/Applications/Utilities/Terminal.app", "/System/Applications/Contacts.app",
    ]

    static func setUp(logoPath: String) {
        logo = NSImage(contentsOfFile: logoPath)
        let resources = (logoPath as NSString).deletingLastPathComponent
        NSApp.applicationIconImage = NSImage(contentsOfFile: resources + "/AppIcon.icns")
        precondition(home.contains("gibby-media"), "HOME muss der Temp-Ordner von render-media.sh sein")
        AppText.register()
        L10n.set(language: "en")
        ConfigStore.shared.update { c in
            c.language = "en"
            c.clipboard.enabled = true
            c.contacts.enabled = true
            c.mail.enabled = true
            c.passwords.enabled = true
            // Nie die echten CLIs finden oder anzeigen: eigener Pfad, den es nicht gibt
            c.passwords.onePassword.path = "/opt/demo/bin/op"
            c.passwords.bitwarden.path = "/opt/demo/bin/bw"
            c.sshHosts = [
                SSHHost(name: "Web server", host: "web.example.com", user: "deploy"),
                SSHHost(name: "Build box", host: "build.example.net", user: "ci", port: 2222),
                SSHHost(name: "Staging", host: "staging.example.org", user: "anna"),
            ]
            c.snippets.items = [
                Snippet(name: "Email signature", keyword: "sig", text: "Best regards,\nAnna Example\nanna@example.com", collection: "Mail"),
                Snippet(name: "Meeting reply", keyword: "meet", text: "Thanks! {date} works for me. See you then.", collection: "Mail"),
                Snippet(name: "Office address", keyword: "addr", text: "Example Inc., 1 Sample Street, Demo City", collection: "Personal"),
                Snippet(name: "Today", keyword: "today", text: "{date}", collection: "Personal"),
            ]
        }
        let e = SearchEngine(config: EngineConfig(appScopes: [], dataDirectory: EngineConfig.default.dataDirectory))
        e.setItems(appPaths.filter { FileManager.default.fileExists(atPath: $0) }.map { p in
            SearchItem(id: p, kind: .application, title: AppScanner.finderName(atPath: p), subtitle: p, path: p, argument: p)
        })
        e.runningApps = {
            [("Calendar", "com.apple.iCal", "/System/Applications/Calendar.app"),
             ("Music", "com.apple.Music", "/System/Applications/Music.app"),
             ("Notes", "com.apple.Notes", "/System/Applications/Notes.app"),
             ("Preview", "com.apple.Preview", "/System/Applications/Preview.app"),
             ("Safari", "com.apple.Safari", "/Applications/Safari.app"),
             ("Finder", "com.apple.finder", "/System/Library/CoreServices/Finder.app")]
                .map { RunningApp(name: $0.0, bundleID: $0.1, path: $0.2) }
        }
        e.music = DemoMusic()
        e.passwordProviders = [DemoVault()]
        e.mailAccess = { true }
        let mailHome = home
        e.mailRunner = { text, cfg, cancelled, progress in
            MailSearch.lookup(text, config: cfg, home: mailHome, isCancelled: cancelled, progress: progress)
        }
        e.dictionary = { word in
            word.lowercased() == "serendipity"
                ? "serendipity | noun | the luck of finding something good without looking for it."
                : nil
        }
        e.contacts.set([
            Contact(id: "c1", name: "Anna Example", organization: "Example Inc.", emails: ["anna@example.com"],
                    phones: ["+1 555 0100"], addresses: ["1 Sample Street, Demo City"]),
            Contact(id: "c2", name: "Annabel Sample", organization: "Sample Studio", emails: ["annabel@example.org"],
                    phones: ["+1 555 0142"]),
            Contact(id: "c3", name: "Ben Demo", organization: "Demo Labs", emails: ["ben@example.net"], phones: ["+1 555 0199"]),
        ])
        // Beispiel-Workflow „Generate UUID“ (mitgeliefert, aus) einschalten
        if var w = e.workflows.item(id: "example-uuid") { w.enabled = true; e.workflows.save(w) }
        engine = e
        clipboard(Date())
        writeMails()
    }

    /// Erfundene Einträge im Verlauf der Zwischenablage, Zeiten relativ zu `now`.
    static func clipboard(_ now: Date) {
        let cfg = ConfigStore.shared.config.clipboard
        let entries: [(String, String, TimeInterval)] = [
            ("200 g flour, 2 eggs, 300 ml milk, a pinch of salt", "com.apple.TextEdit", 26 * 3600),
            ("Invoice 2026-0142: 1,240.00 EUR", "com.apple.mail", 70 * 60),
            ("https://example.com/docs/getting-started", "com.apple.Safari", 18 * 60),
            ("1 Sample Street, Demo City", "com.apple.Notes", 3 * 60),
            ("Meeting on Thursday at 10 am", "com.apple.Notes", 10),
        ]
        for (text, app, ago) in entries {
            engine.clipboard.record(.text(text), app: app, config: cfg, now: now.addingTimeInterval(-ago))
        }
        engine.clipboard.flush()
    }

    /// Synthetische .emlx-Dateien unter `<HOME>/Library/Mail/V10` (nur Temp-Ordner).
    static func writeMails() {
        let dir = home + "/Library/Mail/V10/DEMO-ACCOUNT/INBOX.mbox/DEMO/Data/Messages"
        try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let mails: [(String, String, String, String)] = [
            ("Invoice #2026-0142", "Anna Example <anna@example.com>", "Wed, 02 Dec 2026 09:14:00 +0100", "Please find the invoice attached."),
            ("Re: November invoice", "Ben Demo <ben@example.net>", "Tue, 01 Dec 2026 16:42:00 +0100", "Thanks, the invoice is paid."),
            ("Your invoice is ready", "Example Shop <shop@example.org>", "Sat, 28 Nov 2026 08:05:00 +0100", "Your invoice for order 1001."),
            ("Lunch on Friday?", "Annabel Sample <annabel@example.org>", "Fri, 27 Nov 2026 12:30:00 +0100", "Shall we meet at noon?"),
            ("Invoice and delivery note", "Clara Demo <clara@example.com>", "Sat, 21 Nov 2026 11:30:00 +0100", "Invoice and delivery note."),
            ("Reminder: open invoice", "Accounting <billing@example.com>", "Sat, 14 Nov 2026 10:00:00 +0100", "A friendly reminder."),
        ]
        for (i, m) in mails.enumerated() {
            let msg = "From: \(m.1)\r\nTo: Demo <demo@example.com>\r\nSubject: \(m.0)\r\nDate: \(m.2)\r\n"
                + "Message-ID: <demo-\(i)@example.com>\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(m.3)\r\n"
            let bytes = Array(msg.utf8)
            let trailer = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<plist version=\"1.0\"><dict/></plist>\n"
            let file = "\(bytes.count)\n" + msg + trailer
            let path = "\(dir)/\(100 + i).emlx"
            try! file.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
