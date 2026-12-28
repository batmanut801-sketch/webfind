import Foundation

/// Finds page links inside JavaScript files and source map files. Pages that
/// build their menus with JavaScript often list the real page paths there.
public enum ScriptLinkExtractor {
    private static let quotedRegex = try? NSRegularExpression(
        pattern: #""(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|`(?:[^`\\]|\\.)*`"#
    )
    private static let urlRegex = try? NSRegularExpression(
        pattern: #"https?://[A-Za-z0-9\-._~:/?#\[\]@!$&()*+,;=%]+"#
    )
    private static let sourceMapRegex = try? NSRegularExpression(
        pattern: #"(?://|/\*)[#@]\s*sourceMappingURL=([^\s*]+)"#
    )

    /// Returns link candidates found in script text: root-relative paths
    /// ("/page") and full http(s) URLs. This does not apply the site rules;
    /// pass the results to `LinkFilter`.
    public static func links(in script: String) -> [String] {
        let text = normalizeEscapes(script)
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var out: [String] = []
        var seen = Set<String>()
        func add(_ raw: String) {
            guard let cleaned = cleanedCandidate(raw) else { return }
            if seen.insert(cleaned).inserted { out.append(cleaned) }
        }
        if let quotedRegex {
            for match in quotedRegex.matches(in: text, options: [], range: whole) {
                let token = ns.substring(with: match.range)
                guard token.count >= 2 else { continue }
                let inner = String(token.dropFirst().dropLast())
                add(unescape(inner))
            }
        }
        if let urlRegex {
            for match in urlRegex.matches(in: text, options: [], range: whole) {
                add(ns.substring(with: match.range))
            }
        }
        return out
    }

    /// Reads `sourceMappingURL=` comments in a script and returns the targets.
    public static func sourceMapLinks(in script: String) -> [String] {
        guard let sourceMapRegex else { return [] }
        let ns = script as NSString
        let whole = NSRange(location: 0, length: ns.length)
        var out: [String] = []
        var seen = Set<String>()
        for match in sourceMapRegex.matches(in: script, options: [], range: whole) {
            guard match.numberOfRanges > 1 else { continue }
            let value = ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.isEmpty || value.hasPrefix("data:") { continue }
            if seen.insert(value).inserted { out.append(value) }
        }
        return out
    }

    /// Finds links in a source map (.js.map) file. Reads `sourcesContent`
    /// when it is present, else reads the raw text.
    public static func links(inSourceMap data: Data) -> [String] {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let contents = (object["sourcesContent"] as? [Any])?.compactMap { $0 as? String } ?? []
            if !contents.isEmpty {
                return links(in: contents.joined(separator: "\n"))
            }
        }
        return links(in: HTMLTextExtractor.decode(data: data))
    }

    private static func normalizeEscapes(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "\\/", with: "/")
        s = s.replacingOccurrences(of: "\\u002f", with: "/").replacingOccurrences(of: "\\u002F", with: "/")
        return s
    }

    private static func unescape(_ value: String) -> String {
        value.replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\'", with: "'")
    }

    private static func cleanedCandidate(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = s.last, ".,;:!?'\"`".contains(last) { s.removeLast() }
        if s.isEmpty || s.count > 300 { return nil }
        if s.contains(" ") || s.contains("\n") || s.contains("\t") { return nil }
        if s.contains("{") || s.contains("}") || s.contains("<") || s.contains(">") || s.contains("\\") { return nil }
        let lower = s.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") { return s }
        if s.hasPrefix("/") && !s.hasPrefix("/*") && s != "/" { return s }
        return nil
    }
}
