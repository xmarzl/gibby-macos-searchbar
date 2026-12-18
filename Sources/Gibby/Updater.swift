import AppKit
import CryptoKit
import GibbyCore
import Security

/// Selbst-Update: prüft VERSION im Repo, lädt das Zip, prüft SHA-256 und die Signatur gegen Identifier und Zertifikat
/// der laufenden App (`UpdatePolicy`), ersetzt die App, startet neu. Ad-hoc signiert: nur Hinweis, kein Update.
/// Installiert wird erst nach Zustimmung des Nutzers (`approve()`: Suchleiste, Einstellungen, Menü), außer der Schalter
/// `autoInstallUpdates` ist an. Unbestätigte Bundles werden nach `UpdatePolicy.pendingLifetime` verworfen.
/// Bei jedem Fehler bleibt die alte Version unverändert; `status` meldet es (`GibbyUpdateStatusDidChange`).
@MainActor
final class Updater {
    enum Status: Equatable, Sendable {
        case unknown, checking, upToDate
        case available(String)   // neue Version
        case ready(String)       // geladen und geprüft, wartet auf Zustimmung
        case failed(String)      // Grund
    }

    static let shared = Updater()
    static let statusDidChange = Notification.Name("GibbyUpdateStatusDidChange")
    private nonisolated static let base = "https://raw.githubusercontent.com/xmarzl/gibby-macos-searchbar/main/"

    private(set) var status: Status = .unknown {
        didSet { if status != oldValue { NotificationCenter.default.post(name: Self.statusDidChange, object: self) } }
    }
    /// Einspielen nur bei geschlossenem Panel.
    weak var launcher: LauncherController?
    private var timer: Timer?
    private var busy = false
    private var staged: (pending: UpdatePolicy.Pending, app: URL)?
    private var installTimer: Timer?
    private var discardTimer: Timer?

    private init() {}

    func start() {
        check(force: false)
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(force: false) }
        }
        // Schalter „Updates ohne Nachfrage installieren“ geändert: Hinweis und Status neu bewerten
        NotificationCenter.default.addObserver(forName: ConfigStore.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
    }

    /// Manuelle Prüfung (Einstellungen), auch wenn automatische Prüfung aus ist.
    func checkNow() { check(force: true) }

    /// Version des geladenen Updates, das auf Zustimmung wartet (nil = keins).
    var readyVersion: String? {
        if case .ready(let v) = status { v } else { nil }
    }

    /// Zustimmung des Nutzers (Return in der Suchleiste, „Jetzt installieren“, Menü): das wartende Update wird wie bisher
    /// nach dem Schließen der Leiste eingespielt. Nur im Speicher, nie in der Config.
    func approve() {
        guard var s = staged, readyVersion == s.pending.version else { return }
        s.pending.approved = true
        staged = s
        advance()
        panelDidClose()
    }

    /// Panel ist zu: Update mit Zustimmung (oder bei eingeschaltetem Schalter) `UpdatePolicy.installDelay` später einspielen,
    /// wenn die Leiste dann noch zu ist und nichts läuft (Einfügen, Workflow, Passwortabruf, Geheimnis in der Zwischenablage).
    /// Sonst erneut warten.
    func panelDidClose() {
        guard mayStart() else { return }
        installTimer?.invalidate()
        installTimer = Timer.scheduledTimer(withTimeInterval: UpdatePolicy.installDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.mayStart(), let staged = self.staged, self.launcher?.isOpen != true else { return }
                let busy = self.launcher?.isBusy == true || SecretPasteboard.isHolding
                guard UpdatePolicy.mayInstall(panelOpen: false, busy: busy) else { self.panelDidClose(); return }
                self.install(staged.app, version: staged.pending.version)
            }
        }
    }

    /// Schalter „ohne Nachfrage“, bei ad-hoc signierter App ohne Wirkung.
    private var autoInstall: Bool {
        UpdatePolicy.autoInstallAllowed(switchOn: ConfigStore.shared.config.autoInstallUpdates, adhoc: Self.isAdhoc)
    }

    private nonisolated static var isAdhoc: Bool {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return false }
        return ((dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0) & SecCodeSignatureFlags.adhoc.rawValue != 0
    }

    /// Darf das wartende Update eingespielt werden (Zustimmung oder Schalter an)?
    private func mayStart() -> Bool {
        guard let s = staged else { return false }
        return UpdatePolicy.step(s.pending, autoInstall: autoInstall, now: Date()) == .install
    }

    /// Status zum wartenden Update: bereit (Nachfrage), verfügbar (wird eingespielt) oder verworfen.
    private func advance() {
        guard let s = staged else { return }
        let v = s.pending.version
        switch UpdatePolicy.step(s.pending, autoInstall: autoInstall, now: Date()) {
        case .install: status = .available(v)
        case .ask: status = .ready(v)
        case .discard:
            discard()
            status = .available(v)
        }
    }

    /// Nach `UpdatePolicy.pendingLifetime` neu bewerten: ohne Zustimmung (und Schalter aus) wird das Bundle verworfen.
    private func scheduleDiscard() {
        discardTimer?.invalidate()
        discardTimer = Timer.scheduledTimer(withTimeInterval: UpdatePolicy.pendingLifetime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.advance() }
        }
    }

    /// Beenden: ein noch wartendes Bundle nicht im temporären Ordner liegen lassen.
    func discardPending() { discard() }

    /// Bundle im Arbeitsordner löschen (zu lange unbestätigt oder von einer neueren Version ersetzt).
    private func discard() {
        guard let s = staged else { return }
        staged = nil
        installTimer?.invalidate()
        discardTimer?.invalidate()
        try? FileManager.default.removeItem(at: s.app.deletingLastPathComponent().deletingLastPathComponent())
    }

    private func check(force: Bool) {
        guard !busy, staged?.pending.approved != true, force || ConfigStore.shared.config.checkUpdates else { return }
        busy = true
        if staged == nil { status = .checking }
        Task {
            defer { busy = false }
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            do {
                let text = try await Self.fetch("VERSION")
                let latest = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isValid(latest), Self.isNewer(latest, than: current) else { discard(); status = .upToDate; return }
                // Gleiche Version wartet schon: nur neu bewerten (verwirft nach Ablauf); neuere ersetzt die wartende
                guard UpdatePolicy.shouldLoad(latest, pending: staged?.pending) else { advance(); return }
                discard()
                status = .available(latest)
                // Ohne Signatur kein Update, nur der Hinweis
                guard let requirement = Self.ownRequirement() else { return }
                // Erst nach bestandener Prüfung (Prüfsumme, Zip, Signatur) wartet das Bundle und wird angeboten
                let app = try await Self.download(latest, requirement: requirement)
                staged = (UpdatePolicy.Pending(version: latest, loadedAt: Date()), app)
                scheduleDiscard()
                advance()
                panelDidClose()
            } catch {
                // Wartet schon ein geprüftes Update (Prüfung nur kurz gescheitert), bleibt dessen Hinweis
                if staged == nil { status = .failed(error.localizedDescription) } else { advance() }
            }
        }
    }

    // MARK: Ablauf

    private struct Failure: LocalizedError { let errorDescription: String? }

    private nonisolated static func fetch(_ path: String) async throws -> Data {
        guard let url = URL(string: base + path) else { throw Failure(errorDescription: L10n.t("app.update.errAddress")) }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        req.setValue("gibby", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(errorDescription: L10n.t("app.update.errServer")) }
        return data
    }

    /// Requirement aus Identifier und Leaf-Zertifikat der laufenden App (ad-hoc: nur Identifier), nil bei fehlender Signatur.
    private nonisolated static func ownRequirement() -> String? {
        var code: SecCode?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        let flags = (dict[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        let leaf = (dict[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first
            .map { Array(Insecure.SHA1.hash(data: SecCertificateCopyData($0) as Data)) }
        return UpdatePolicy.requirement(identifier: dict[kSecCodeInfoIdentifier as String] as? String, leafSHA1: leaf,
                                        adhoc: flags & SecCodeSignatureFlags.adhoc.rawValue != 0)
    }

    /// Neues Bundle: gültige Signatur (auch verschachtelter Code) und erfüllt `requirement`.
    private nonisolated static func verify(_ app: URL, requirement: String) -> Bool {
        var staticCode: SecStaticCode?, req: SecRequirement?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &staticCode) == errSecSuccess, let staticCode,
              SecRequirementCreateWithString(requirement as CFString, [], &req) == errSecSuccess, let req else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(staticCode, flags, req) == errSecSuccess
    }

    /// Lädt Zip und Prüfsumme, prüft, entpackt in ein frisches Arbeitsverzeichnis und liefert das neue Bundle.
    /// Bei Fehlern wird das Arbeitsverzeichnis gelöscht.
    private nonisolated static func download(_ version: String, requirement: String) async throws -> URL {
        let rel = "releases/\(version)/gibby-\(version).zip"
        let zip = try await fetch(rel)
        let sumText = String(decoding: try await fetch(rel + ".sha256"), as: UTF8.self)
        let expected = sumText.split(separator: " ").first.map { $0.lowercased() } ?? ""
        let actual = SHA256.hash(data: zip).map { String(format: "%02x", $0) }.joined()
        guard expected == actual else { throw Failure(errorDescription: L10n.t("app.update.errChecksum")) }

        // Zip vorab vollständig prüfen (Zentralverzeichnis und lokale Header, kein Symlink, kein .., kein absoluter Pfad),
        // entpacken in frischen 0700-Ordner
        guard UpdatePolicy.zipIsSafe(zip) else { throw Failure(errorDescription: L10n.t("app.update.errPackage")) }
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("gibby-update-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do { return try unpack(zip, version: version, requirement: requirement, in: work) } catch {
            try? FileManager.default.removeItem(at: work)
            throw error
        }
    }

    private nonisolated static func unpack(_ zip: Data, version: String, requirement: String, in work: URL) throws -> URL {
        let zipURL = work.appendingPathComponent("update.zip")
        try zip.write(to: zipURL)
        let out = work.appendingPathComponent("x")
        try run("/usr/bin/ditto", ["-x", "-k", zipURL.path, out.path])
        let app = out.appendingPathComponent("gibby.app")
        try check(app, version: version, requirement: requirement)
        return app
    }

    /// Entpacktes Bundle: keine Symlinks, Version und Programmname passen, Signatur erfüllt `requirement`.
    /// Läuft nach dem Entpacken und unmittelbar vor dem Ersetzen (F05).
    private nonisolated static func check(_ app: URL, version: String, requirement: String) throws {
        let keys: [URLResourceKey] = [.isSymbolicLinkKey]
        var st = stat()
        guard lstat(app.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
              let items = FileManager.default.enumerator(at: app, includingPropertiesForKeys: keys)?.allObjects as? [URL],
              !items.contains(where: { (try? $0.resourceValues(forKeys: Set(keys)))?.isSymbolicLink != false }) else {
            throw Failure(errorDescription: L10n.t("app.update.errPackage"))
        }
        let plist = app.appendingPathComponent("Contents/Info.plist")
        guard let info = NSDictionary(contentsOf: plist),
              info["CFBundleShortVersionString"] as? String == version,
              info["CFBundleExecutable"] as? String == "Gibby" else { throw Failure(errorDescription: L10n.t("app.update.errPackage")) }
        guard verify(app, requirement: requirement) else { throw Failure(errorDescription: L10n.t("app.update.errSignature")) }
    }

    private nonisolated static func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw Failure(errorDescription: L10n.t("app.update.errTool", ["tool": URL(fileURLWithPath: tool).lastPathComponent])) }
    }

    private func install(_ new: URL, version: String) {
        let dest = Bundle.main.bundleURL
        staged = nil
        discardTimer?.invalidate()
        // Arbeitsverzeichnis (…/gibby-update-*/x/gibby.app) danach immer löschen
        defer { try? FileManager.default.removeItem(at: new.deletingLastPathComponent().deletingLastPathComponent()) }
        guard dest.pathExtension == "app", FileManager.default.isWritableFile(atPath: dest.deletingLastPathComponent().path) else {
            status = .failed(L10n.t("app.update.errFolder"))
            return
        }
        do {
            // Unmittelbar vor dem Ersetzen erneut prüfen: das Bundle lag seit dem Laden im Arbeitsordner
            guard let requirement = Self.ownRequirement() else { throw Failure(errorDescription: L10n.t("app.update.errSignature")) }
            try Self.check(new, version: version, requirement: requirement)
            _ = try FileManager.default.replaceItemAt(dest, withItemAt: new)
        } catch {
            status = .failed(error.localizedDescription)
            return
        }
        let relaunch = Process()
        relaunch.executableURL = URL(fileURLWithPath: "/bin/sh")
        // Erst nach dem Ende dieser Instanz öffnen, sonst trifft `open` noch die alte
        relaunch.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; /usr/bin/open -n \"$0\"",
                              dest.path, String(ProcessInfo.processInfo.processIdentifier)]
        try? relaunch.run()
        NSApp.terminate(nil)
    }

    // MARK: Versionen

    nonisolated static func isValid(_ v: String) -> Bool {
        !v.isEmpty && v.allSatisfy { $0.isNumber || $0 == "." } && !v.hasPrefix(".") && !v.hasSuffix(".")
    }

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { UpdatePolicy.isNewer(a, than: b) }
}
