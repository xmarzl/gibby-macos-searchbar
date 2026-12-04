import AppKit
import GibbyCore

/// Lädt Favicons direkt von der Zielseite (kein Drittanbieter) und legt sie unter
/// ~/Library/Application Support/gibby/icons/<host>.png ab.
@MainActor
final class FaviconLoader {
    private var memory: [String: NSImage] = [:]
    private var pending: Set<String> = []
    private var failed: Set<String> = []
    private let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("gibby/icons", isDirectory: true)

    /// Host aus `ItemIcon.web(host:)`.
    static func host(of item: SearchItem) -> String? {
        if case .web(let h) = item.icon { return h }
        return nil
    }

    /// Sofort verfügbares Bild (Speicher oder Cache-Datei), sonst nil.
    func cachedImage(host: String) -> NSImage? {
        if let m = memory[host] { return m }
        guard let img = NSImage(contentsOf: dir.appendingPathComponent(host + ".png")) else { return nil }
        memory[host] = img
        return img
    }

    /// Lädt im Hintergrund; `done` läuft auf dem Main-Thread nur bei Erfolg.
    func load(host: String, done: @escaping @MainActor () -> Void) {
        guard memory[host] == nil, !pending.contains(host), !failed.contains(host) else { return }
        pending.insert(host)
        let file = dir.appendingPathComponent(host + ".png"), dir = dir
        Task.detached {
            var data: Data?
            for path in ["favicon.ico", "apple-touch-icon.png"] {
                guard let url = URL(string: "https://\(host)/\(path)") else { continue }
                var req = URLRequest(url: url, timeoutInterval: 5)
                req.setValue("gibby", forHTTPHeaderField: "User-Agent")
                guard let (d, resp) = try? await URLSession.shared.data(for: req),
                      let http = resp as? HTTPURLResponse, http.statusCode == 200,
                      http.mimeType?.hasPrefix("image/") == true, d.count <= 256 * 1024,
                      let img = NSImage(data: d), let tiff = img.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
                data = png
                break
            }
            if let data {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? data.write(to: file)
            }
            let ok = data != nil
            await MainActor.run {
                self.pending.remove(host)
                if !ok { self.failed.insert(host) }
                if ok, let img = NSImage(contentsOf: file) { self.memory[host] = img; done() }
            }
        }
    }
}
