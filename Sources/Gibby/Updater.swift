import AppKit
import CryptoKit
import GibbyCore
import Security

/// Selbst-Update: prüft VERSION im Repo, lädt das Zip, prüft SHA-256 und die Signatur gegen Identifier und Zertifikat
/// der laufenden App (`UpdatePolicy`), ersetzt die App, startet neu. Ad-hoc signiert: nur Hinweis, kein Update.
/// Bei jedem Fehler bleibt die alte Version unverändert; `status` meldet es (`GibbyUpdateStatusDidChange`).
@MainActor
final class Updater {
    enum Status: Equatable, Sendable {
        case unknown, checking, upToDate
        case available(String)   // neue Version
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
    private var staged: (version: String, app: URL)?
    private var installTimer: Timer?

    private init() {}

    func start() {
        check(force: false)
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check(force: false) }
        }
    }

    /// Manuelle Prüfung (Einstellungen), auch wenn automatische Prüfung aus ist.
    func checkNow() { check(force: true) }

    /// Panel ist zu: fertig geladenes Update `UpdatePolicy.installDelay` später einspielen, wenn die Leiste dann noch zu
    /// ist und nichts läuft (Einfügen, Workflow, Passwortabruf, Geheimnis in der Zwischenablage). Sonst erneut warten.
    func panelDidClose() {
        guard staged != nil else { return }
        installTimer?.invalidate()
        installTimer = Timer.scheduledTimer(withTimeInterval: UpdatePolicy.installDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let staged = self.staged, self.launcher?.isOpen != true else { return }
                let busy = self.launcher?.isBusy == true || SecretPasteboard.isHolding
                guard UpdatePolicy.mayInstall(panelOpen: false, busy: busy) else { self.panelDidClose(); return }
                self.install(staged.app, version: staged.version)
            }
        }
    }

    private func check(force: Bool) {
        guard !busy, staged == nil, force || ConfigStore.shared.config.checkUpdates else { return }
        busy = true
        status = .checking
        Task {
            defer { busy = false }
            let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            do {
                let text = try await Self.fetch("VERSION")
                let latest = String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard Self.isValid(latest), Self.isNewer(latest, than: current) else { status = .upToDate; return }
                status = .available(latest)
                // Ohne stabile Signatur (ad-hoc) kein automatisches Update, nur der Hinweis
                guard let requirement = Self.ownRequirement() else { return }
                let app = try await Self.download(latest, requirement: requirement)
                staged = (latest, app)
                panelDidClose()
            } catch {
                status = .failed(error.localizedDescription)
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

    /// Requirement aus Identifier und Leaf-Zertifikat der laufenden App, nil bei ad-hoc oder fehlender Signatur.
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

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }
}
