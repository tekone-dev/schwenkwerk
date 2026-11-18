import Foundation

/// Sprachauswahl: Deutsch ist die Grundsprache (Texte stehen deutsch im Code),
/// Englisch kommt aus `Translations.en`. `tr()` übersetzt fertige Texte – auch mit
/// eingesetzten Werten (Vorlage „Keyframe {} erreicht“ passt auf „Keyframe 3 erreicht“).
enum I18n {
    static let languageKey = "language"
    static var language: String = UserDefaults.standard.string(forKey: languageKey) ?? "de" {
        didSet { lock.lock(); cache.removeAll(); lock.unlock() }
    }
    static var isEnglish: Bool { language == "en" }

    private static var cache: [String: String] = [:]
    private static let lock = NSLock()   // tr() wird auch vom Netzwerk-Thread der Fernsteuerung aufgerufen
    private static let exact: [String: String] = Translations.en.filter { !$0.key.contains("{") }
    /// Vorlagen mit Platzhaltern, die mit den meisten festen Zeichen zuerst
    private static let patterns: [(regex: NSRegularExpression, english: String)] = {
        Translations.en.filter { $0.key.contains("{}") }
            .sorted { $0.key.replacingOccurrences(of: "{}", with: "").count > $1.key.replacingOccurrences(of: "{}", with: "").count }
            .compactMap { de, en in
                let parts = de.components(separatedBy: "{}").map(NSRegularExpression.escapedPattern(for:))
                guard let re = try? NSRegularExpression(pattern: "^" + parts.joined(separator: "(.+?)") + "$",
                                                        options: [.dotMatchesLineSeparators]) else { return nil }
                return (re, en)
            }
    }()
    private static let printfSpec = try! NSRegularExpression(pattern: "%[-+ 0#]*\\d*(?:\\.\\d+)?(?:ll|l)?[dfs@]")

    static func tr(_ text: String) -> String {
        guard isEnglish, !text.isEmpty else { return text }
        lock.lock(); defer { lock.unlock() }
        if let hit = cache[text] { return hit }
        let result = translate(text, depth: 0)
        if cache.count > 2000 { cache.removeAll() }
        cache[text] = result
        return result
    }

    private static func translate(_ text: String, depth: Int) -> String {
        // Leerzeichen am Rand erhalten
        let edge: Set<Character> = [" ", "·"]
        let lead = String(text.prefix(while: { edge.contains($0) }))
        let trail = String(String(text.dropFirst(lead.count)).reversed().prefix(while: { $0 == " " }).reversed())
        let core = String(text.dropFirst(lead.count).dropLast(trail.count))
        guard !core.isEmpty else { return text }
        func wrap(_ s: String) -> String { lead + s + trail }

        if let e = exact[core] { return wrap(e) }

        // Format-Vorlage mit %d/%.1f … (vor String(format:)) → wie {} behandeln
        let ns = core as NSString
        let specs = printfSpec.matches(in: core, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
        if !specs.isEmpty {
            let template = printfSpec.stringByReplacingMatches(in: core, range: NSRange(location: 0, length: ns.length), withTemplate: "{}")
            if let en = Translations.en[template] {
                return wrap(fill(en, specs))
            }
        }

        // Vorlagen mit eingesetzten Werten
        let range = NSRange(location: 0, length: ns.length)
        for (re, en) in patterns {
            guard let m = re.firstMatch(in: core, range: range) else { continue }
            var values: [String] = []
            for i in 1..<m.numberOfRanges {
                let v = ns.substring(with: m.range(at: i))
                values.append(depth < 3 ? translate(v, depth: depth + 1) : v)
            }
            return wrap(fill(en, values))
        }

        // Zusammengesetzte Meldungen: an „ · “ bzw. „: “ trennen und Teile übersetzen
        if depth < 3 {
            for sep in [" · ", ": ", " – "] where core.contains(sep) {
                let parts = core.components(separatedBy: sep)
                let translated = parts.map { translate($0, depth: depth + 1) }
                if translated != parts { return wrap(translated.joined(separator: sep)) }
            }
        }
        return text
    }

    /// Setzt Werte in `{}` (der Reihe nach) bzw. `{1}`, `{2}` … (nach Position im Deutschen) ein.
    private static func fill(_ template: String, _ values: [String]) -> String {
        var out = ""
        var next = 0
        var i = template.startIndex
        while i < template.endIndex {
            if template[i] == "{", let close = template[i...].firstIndex(of: "}") {
                let inner = template[template.index(after: i)..<close]
                if inner.isEmpty, next < values.count {
                    out += values[next]; next += 1; i = template.index(after: close); continue
                }
                if let n = Int(inner), n >= 1, n <= values.count {
                    out += values[n - 1]; i = template.index(after: close); continue
                }
            }
            out.append(template[i])
            i = template.index(after: i)
        }
        return out
    }
}

/// Übersetzt einen fertigen (deutschen) Text in die gewählte Sprache.
func tr(_ text: String) -> String { I18n.tr(text) }
