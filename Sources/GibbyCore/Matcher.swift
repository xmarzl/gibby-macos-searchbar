import Foundation

/// Normalisierter Name: Kleinbuchstaben, Diakritika gefaltet, Trenner als ein Leerzeichen,
/// Wortgrenzen an Trennern, CamelCase und Ziffer/Buchstabe-Wechsel.
struct NormalizedName: Sendable {
    let bytes: [UInt8]
    let wordStarts: [Int]       // Byte-Offsets der Wortanfänge
    let isWordStart: [Bool]
    let acronym: [UInt8]        // Anfangsbuchstaben je Wort

    init(_ s: String) {
        var bytes: [UInt8] = []
        var starts: [Int] = []
        var prev: Character? = nil
        var pendingSpace = false
        for ch in s {
            guard ch.isLetter || ch.isNumber else {
                prev = nil
                pendingSpace = !bytes.isEmpty
                continue
            }
            var boundary = prev == nil
            if let p = prev {
                if p.isLowercase && ch.isUppercase { boundary = true }
                if p.isNumber != ch.isNumber { boundary = true }
            }
            if pendingSpace { bytes.append(0x20); pendingSpace = false }
            if boundary { starts.append(bytes.count) }
            bytes.append(contentsOf: NormalizedName.fold(ch))
            prev = ch
        }
        var flags = [Bool](repeating: false, count: bytes.count)
        for i in starts { flags[i] = true }
        self.bytes = bytes
        self.wordStarts = starts
        self.isWordStart = flags
        self.acronym = starts.map { bytes[$0] }
    }

    static func fold(_ ch: Character) -> [UInt8] {
        if let a = ch.asciiValue {
            return [(a >= 65 && a <= 90) ? a + 32 : a]
        }
        let f = String(ch).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return Array(f.utf8)
    }

    /// Normalisierte Anfrage als Bytes (mit Leerzeichen zwischen Wörtern).
    static func query(_ s: String) -> [UInt8] { NormalizedName(s).bytes }

    /// Umlaut-Schreibweise (ü -> ue, ß -> ss), nil wenn gleich. `jürgen` passt so auch auf `juergen`.
    static func umlautSpelling(_ s: String) -> String? {
        let u = s.replacingOccurrences(of: "ä", with: "ae").replacingOccurrences(of: "ö", with: "oe")
            .replacingOccurrences(of: "ü", with: "ue").replacingOccurrences(of: "Ä", with: "Ae")
            .replacingOccurrences(of: "Ö", with: "Oe").replacingOccurrences(of: "Ü", with: "Ue")
            .replacingOccurrences(of: "ß", with: "ss")
        return u == s ? nil : u
    }
}

/// Matching-Kaskade nach docs/architektur-suche.md. Qualität in [0, 1].
enum Quality {
    static let exact = 1.0
    static let prefix = 0.9
    static let wordPrefix = 0.8
    static let acronymFull = 0.75
    static let acronymPrefix = 0.7
    static let subsequenceMax = 0.65
    static let subsequenceMin = 0.3
    static let typo = 0.25
}

struct Query {
    let bytes: [UInt8]          // mit Leerzeichen
    let words: [[UInt8]]
    let compact: [UInt8]        // ohne Leerzeichen

    init(_ s: String) {
        bytes = NormalizedName.query(s)
        words = bytes.split(separator: 0x20).map(Array.init)
        compact = bytes.filter { $0 != 0x20 }
    }
}

enum Matcher {
    /// Stufen 3–6: exakt, Präfix ganzer Name, Präfix ab Wortgrenze, Akronym.
    static func cheap(_ q: Query, _ n: NormalizedName) -> Double? {
        let b = n.bytes
        if b.count < q.bytes.count { return wordOrAcronym(q, n) }
        if b == q.bytes { return Quality.exact }
        if b.starts(with: q.bytes) { return Quality.prefix }
        return wordOrAcronym(q, n)
    }

    private static func wordOrAcronym(_ q: Query, _ n: NormalizedName) -> Double? {
        if wordPrefix(q.words, n) { return Quality.wordPrefix }
        let c = q.compact
        if c.count >= 2, c.count <= n.acronym.count, n.acronym.starts(with: c) {
            return c.count == n.acronym.count ? Quality.acronymFull : Quality.acronymPrefix
        }
        return nil
    }

    /// Jedes Anfragewort ist Präfix eines Wortes, Reihenfolge bleibt.
    private static func wordPrefix(_ words: [[UInt8]], _ n: NormalizedName) -> Bool {
        guard !words.isEmpty else { return false }
        var wi = 0
        for w in words {
            var found = false
            while wi < n.wordStarts.count {
                let s = n.wordStarts[wi]
                wi += 1
                if hasPrefix(n.bytes, at: s, w) { found = true; break }
            }
            if !found { return false }
        }
        return true
    }

    private static func hasPrefix(_ b: [UInt8], at s: Int, _ p: [UInt8]) -> Bool {
        if s + p.count > b.count { return false }
        for i in 0..<p.count where b[s + i] != p[i] { return false }
        return true
    }

    /// Stufe 7: Subsequenz, Start an Wortgrenze. Bonus Wortanfang und Folgezeichen,
    /// Malus je übersprungenem Zeichen und für Namenslänge.
    static func subsequence(_ q: Query, _ n: NormalizedName) -> Double? {
        let c = q.compact
        guard !c.isEmpty, let first = c.first else { return nil }
        var best: Double? = nil
        // Start an jedem passenden Wortanfang probieren, bestes Ergebnis zählt.
        for s in n.wordStarts where n.bytes[s] == first {
            for preferStarts in [true, false] {
                if let v = score(c, n, start: s, preferStarts: preferStarts), v > (best ?? -1) { best = v }
            }
        }
        guard let raw = best else { return nil }
        let norm = max(0, min(1, raw / (Double(c.count) * 3.5)))
        return Quality.subsequenceMin + (Quality.subsequenceMax - Quality.subsequenceMin) * norm
    }

    private static func score(_ c: [UInt8], _ n: NormalizedName, start: Int, preferStarts: Bool) -> Double? {
        let b = n.bytes
        var pos = start
        var last = -1
        var raw = 0.0
        var gaps = 0
        for ch in c {
            var hit = -1
            var i = pos
            while i < b.count {
                if b[i] == ch { hit = i; break }
                i += 1
            }
            if hit < 0 { return nil }
            if preferStarts, last + 1 != hit, !n.isWordStart[hit] {
                // späteren Wortanfang mit gleichem Zeichen bevorzugen
                var j = hit + 1
                while j < b.count {
                    if b[j] == ch && n.isWordStart[j] { hit = j; break }
                    j += 1
                }
            }
            raw += 1
            if n.isWordStart[hit] { raw += 1.5 }
            if last >= 0 && hit == last + 1 { raw += 1 }
            if last >= 0 { gaps += hit - last - 1 }
            last = hit
            pos = hit + 1
        }
        return raw - 0.15 * Double(gaps) - 0.02 * Double(b.count)
    }

    /// Stufe 8: Tippfehler, Damerau (OSA) <= 1 auf Wörter ab 4 Zeichen.
    static func typo(_ q: Query, _ n: NormalizedName) -> Double? {
        guard q.words.count == 1, let w = q.words.first, w.count >= 4 else { return nil }
        for (k, s) in n.wordStarts.enumerated() {
            let e = k + 1 < n.wordStarts.count ? n.wordStarts[k + 1] : n.bytes.count
            var end = e
            if end > s, n.bytes[end - 1] == 0x20 { end -= 1 }
            let len = end - s
            if len >= 4, abs(len - w.count) <= 1, withinOne(n.bytes[s..<end], w[...]) { return Quality.typo }
        }
        return nil
    }

    /// Damerau (OSA) <= 1: gleich, eine Ersetzung, Einfügung, Löschung oder Nachbartausch. Linear.
    static func withinOne(_ a: ArraySlice<UInt8>, _ b: ArraySlice<UInt8>) -> Bool {
        var i = a.startIndex, j = b.startIndex
        while i < a.endIndex, j < b.endIndex, a[i] == b[j] { i += 1; j += 1 }
        let ra = a[i...], rb = b[j...]
        if ra.isEmpty && rb.isEmpty { return true }
        if ra.count == rb.count {
            if ra.dropFirst().elementsEqual(rb.dropFirst()) { return true }          // Ersetzung
            return ra.count >= 2 && ra[i] == rb[j + 1] && ra[i + 1] == rb[j]
                && ra.dropFirst(2).elementsEqual(rb.dropFirst(2))                    // Nachbartausch
        }
        if ra.count == rb.count + 1 { return ra.dropFirst().elementsEqual(rb) }      // Löschung
        if rb.count == ra.count + 1 { return rb.dropFirst().elementsEqual(ra) }      // Einfügung
        return false
    }
}
