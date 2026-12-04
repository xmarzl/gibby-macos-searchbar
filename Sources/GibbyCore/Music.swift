import Foundation

/// Steuerbefehl für die Musik-App.
public enum MusicCommand: String, Sendable, CaseIterable, Codable {
    case playPause, next, previous, volumeUp, volumeDown, love

    /// Titel in der aktuellen Sprache (Key `music.<rawValue>`).
    public var title: String { L10n.t("music." + rawValue) }

    public var symbol: String {
        switch self {
        case .playPause: "playpause.fill"
        case .next: "forward.fill"
        case .previous: "backward.fill"
        case .volumeUp: "speaker.wave.3.fill"
        case .volumeDown: "speaker.wave.1.fill"
        case .love: "star.fill"
        }
    }

    /// Englische Suchwörter neben dem Titel, damit `music next` in jeder Sprache greift.
    var aliases: String {
        switch self {
        case .playPause: "play pause"
        case .next: "next skip"
        case .previous: "previous back"
        case .volumeUp: "louder volume up"
        case .volumeDown: "quieter volume down"
        case .love: "love favorite"
        }
    }
}

/// Aktueller Titel der Musik-App.
public struct NowPlaying: Sendable, Hashable {
    public let title: String
    public let artist: String
    public let album: String
    public let playing: Bool
    /// Cover als Datei, nil ohne Cover.
    public let artwork: String?

    public init(title: String, artist: String, album: String, playing: Bool, artwork: String? = nil) {
        self.title = title
        self.artist = artist
        self.album = album
        self.playing = playing
        self.artwork = artwork
    }
}

/// Treffer der Mediathek-Suche. `id`: persistente ID (Titel, Playlist) bzw. Albumname.
public struct MusicHit: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable { case track, album, playlist }

    public let kind: Kind
    public let id: String
    public let title: String
    public let detail: String

    public init(kind: Kind, id: String, title: String, detail: String = "") {
        self.kind = kind
        self.id = id
        self.title = title
        self.detail = detail
    }
}

/// Fehler einer Abfrage an die Musik-App. Wird nie gecacht.
public enum MusicError: Error, Sendable, Hashable {
    case denied              // Automation-Recht fehlt
    case timedOut
    case failed(String)      // Meldung von osascript

    /// osascript-Ergebnis als Fehler, nil bei Erfolg. Status 124 = Zeitlimit (siehe `MusicScript.run`).
    public static func from(_ r: (status: Int32, output: String, error: String)) -> MusicError? {
        if r.status == 0 { return nil }
        if r.status == 124 { return .timedOut }
        if r.error.contains("(-1743)") || r.error.contains("(-10004)") { return .denied }
        var text = r.error.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: "execution error: ") { text = String(text[range.upperBound...]) }
        return .failed(text.isEmpty ? "osascript \(r.status)" : text)
    }
}

/// Zugriff auf die Musik-App. Abfragen dürfen die App nie starten und keine Rechteabfrage auslösen.
public protocol MusicPlayer: Sendable {
    var isRunning: Bool { get }
    /// Automation-Recht schon erteilt (ohne Systemabfrage geprüft). Ohne Recht keine Abfrage.
    var isAuthorized: Bool { get }
    func nowPlaying() -> Result<NowPlaying?, MusicError>
    func search(_ query: String, isCancelled: () -> Bool) -> Result<[MusicHit], MusicError>
}

/// Apple Music über AppleScript (`osascript`). Abfragen nur, wenn die App läuft und das Recht erteilt ist;
/// beides prüft die App (`isRunning`, `isAuthorized`).
public struct AppleMusic: MusicPlayer {
    public static let bundleID = "com.apple.Music"
    public static let appPath = "/System/Applications/Music.app"

    private let running: @Sendable () -> Bool
    private let authorized: @Sendable () -> Bool
    private let artworkDirectory: URL

    public init(artworkDirectory: URL, isRunning: @escaping @Sendable () -> Bool, isAuthorized: @escaping @Sendable () -> Bool) {
        self.artworkDirectory = artworkDirectory
        self.running = isRunning
        self.authorized = isAuthorized
    }

    public var isRunning: Bool { running() }
    public var isAuthorized: Bool { authorized() }

    public func nowPlaying() -> Result<NowPlaying?, MusicError> {
        guard isRunning else { return .success(nil) }
        guard isAuthorized else { return .failure(.denied) }
        try? FileManager.default.createDirectory(at: artworkDirectory, withIntermediateDirectories: true)
        let r = MusicScript.run(MusicScript.nowPlaying, [artworkDirectory.path])
        if let e = MusicError.from(r) { return .failure(e) }
        let now = MusicScript.parseNowPlaying(r.output, artworkDirectory: artworkDirectory)
        MusicScript.pruneArtwork(artworkDirectory, keep: now?.artwork)
        return .success(now)
    }

    public func search(_ query: String, isCancelled: () -> Bool) -> Result<[MusicHit], MusicError> {
        guard isRunning else { return .success([]) }
        guard isAuthorized else { return .failure(.denied) }
        let r = MusicScript.run(MusicScript.search, [query], isCancelled: isCancelled)
        if let e = MusicError.from(r) { return .failure(e) }
        return .success(MusicScript.parseHits(r.output))
    }
}

/// AppleScript-Quellen für die Musik-App. Nutzereingaben stehen nie im Skripttext, sie kommen nur als argv
/// (`osascript -e <Quelle> -- <Argumente>`, im Skript `on run argv`).
public enum MusicScript {
    static let fieldSeparator: Character = "\u{1F}"
    static let recordSeparator: Character = "\u{1E}"

    /// Befehl ohne Argumente. Startet die Musik-App bei Bedarf (der Nutzer hat ihn gewählt).
    public static func command(_ c: MusicCommand) -> String {
        let body = switch c {
        case .playPause: "playpause"
        case .next: "next track"
        case .previous: "previous track"
        case .volumeUp: "set sound volume to (sound volume + 10)"
        case .volumeDown: "set sound volume to (sound volume - 10)"
        // «class pLov»: „loved“ bis macOS 14.0, „favorited“ danach (gleicher Code)
        case .love: "set «class pLov» of current track to true"
        }
        return "tell application id \"\(AppleMusic.bundleID)\" to " + body
    }

    /// argv: Art (`track`, `album`, `playlist`), ID. Album: erster Titel des Albums.
    public static let play = """
    on run argv
    \tset k to item 1 of argv
    \tset v to item 2 of argv
    \ttell application id "com.apple.Music"
    \t\tif k is "track" then
    \t\t\tplay (first track of library playlist 1 whose persistent ID is v)
    \t\telse if k is "playlist" then
    \t\t\tplay (first user playlist whose persistent ID is v)
    \t\telse
    \t\t\ttry
    \t\t\t\tplay (first track of library playlist 1 whose album is v and track number is 1)
    \t\t\ton error
    \t\t\t\tplay (first track of library playlist 1 whose album is v)
    \t\t\tend try
    \t\tend if
    \tend tell
    end run
    """

    /// argv: Cover-Ordner. Ausgabe: Titel, Interpret, Album, 1/0 (läuft), persistente ID; leer ohne Titel.
    /// Das Cover wird einmal je Titel als `<ID>.art` in den Ordner geschrieben.
    static let nowPlaying = """
    on run argv
    \tset us to character id 31
    \ttell application id "com.apple.Music"
    \t\tif player state is stopped then return ""
    \t\ttry
    \t\t\tset t to current track
    \t\t\tset pid to persistent ID of t
    \t\t\tif player state is playing then
    \t\t\t\tset st to "1"
    \t\t\telse
    \t\t\t\tset st to "0"
    \t\t\tend if
    \t\t\tset info to (name of t) & us & (artist of t) & us & (album of t) & us & st & us & pid
    \t\ton error
    \t\t\treturn ""
    \t\tend try
    \tend tell
    \tset p to (item 1 of argv) & "/" & pid & ".art"
    \ttry
    \t\t(POSIX file p) as alias
    \ton error
    \t\ttry
    \t\t\ttell application id "com.apple.Music" to set d to raw data of artwork 1 of current track
    \t\t\tset f to open for access (POSIX file p) with write permission
    \t\t\ttry
    \t\t\t\tset eof f to 0
    \t\t\t\twrite d to f
    \t\t\tend try
    \t\t\tclose access f
    \t\tend try
    \tend try
    \treturn info
    end run
    """

    /// argv: Suchtext. Ausgabe: Datensätze `Art, ID, Titel, Detail`. Bis 15 Titel, Alben aus 60 Titeln, 10 Playlists.
    static let search = """
    on run argv
    \tset q to item 1 of argv
    \tset us to character id 31
    \tset out to {}
    \ttell application id "com.apple.Music"
    \t\tset lib to library playlist 1
    \t\tset found to {}
    \t\ttry
    \t\t\tset found to (search lib for q only names)
    \t\tend try
    \t\trepeat with i from 1 to (count of found)
    \t\t\tif i > 15 then exit repeat
    \t\t\tset t to item i of found
    \t\t\tset end of out to "track" & us & (persistent ID of t) & us & (name of t) & us & (artist of t)
    \t\tend repeat
    \t\tset found to {}
    \t\ttry
    \t\t\tset found to (search lib for q only albums)
    \t\tend try
    \t\trepeat with i from 1 to (count of found)
    \t\t\tif i > 60 then exit repeat
    \t\t\tset t to item i of found
    \t\t\tset end of out to "album" & us & (album of t) & us & (album of t) & us & (artist of t)
    \t\tend repeat
    \t\tset n to 0
    \t\trepeat with p in (every user playlist whose name contains q and special kind is none)
    \t\t\tset n to n + 1
    \t\t\tif n > 10 then exit repeat
    \t\t\tset end of out to "playlist" & us & (persistent ID of p) & us & (name of p) & us & ""
    \t\tend repeat
    \tend tell
    \tset AppleScript's text item delimiters to character id 30
    \treturn out as text
    end run
    """

    /// osascript-Argumente: Quelle per `-e`, Eingaben nur nach `--` als argv (auch solche, die mit `-` beginnen).
    public static func arguments(_ source: String, _ args: [String]) -> [String] {
        ["-e", source, "--"] + args
    }

    /// Führt AppleScript synchron aus (nie auf dem Hauptthread). Zeitlimit oder `isCancelled` beenden den Lauf (Status 124).
    public static func run(_ source: String, _ args: [String], timeout: TimeInterval = 5,
                           isCancelled: () -> Bool = { false }) -> (status: Int32, output: String, error: String) {
        let r = CommandRunner.run("/usr/bin/osascript", arguments(source, args), timeout: timeout, maxOutput: 1 << 20,
                                  isCancelled: isCancelled)
        return (r.status, r.output, r.error)
    }

    static func parseNowPlaying(_ output: String, artworkDirectory: URL) -> NowPlaying? {
        let f = output.split(separator: fieldSeparator, omittingEmptySubsequences: false).map(String.init)
        guard f.count == 5, !f[0].isEmpty else { return nil }
        let art = artworkDirectory.appendingPathComponent(f[4] + ".art").path
        let size = (try? FileManager.default.attributesOfItem(atPath: art))?[.size] as? Int ?? 0
        return NowPlaying(title: f[0], artist: f[1], album: f[2], playing: f[3] == "1", artwork: size > 0 ? art : nil)
    }

    /// Titel, Alben (ohne Doppelte, höchstens 5), Playlists in dieser Reihenfolge.
    public static func parseHits(_ output: String) -> [MusicHit] {
        var hits: [MusicHit] = []
        var albums = Set<String>()
        for record in output.split(separator: recordSeparator) {
            let f = record.split(separator: fieldSeparator, omittingEmptySubsequences: false).map(String.init)
            guard f.count == 4, let kind = MusicHit.Kind(rawValue: f[0]), !f[1].isEmpty else { continue }
            if kind == .album {
                guard albums.count < 5, albums.insert(f[1].lowercased()).inserted else { continue }
            }
            hits.append(MusicHit(kind: kind, id: f[1], title: f[2], detail: f[3]))
        }
        return hits
    }

    /// Nur das aktuelle Cover behalten.
    static func pruneArtwork(_ dir: URL, keep: String?) {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where name.hasSuffix(".art") {
            let path = dir.appendingPathComponent(name).path
            if path != keep { try? fm.removeItem(atPath: path) }
        }
    }
}

extension Result {
    /// Fehler oder nil.
    var failure: Failure? { if case .failure(let e) = self { e } else { nil } }
}
