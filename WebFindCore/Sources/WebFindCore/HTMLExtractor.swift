import Foundation

/// The useful parts of an HTML page.
public struct ParsedHTMLPage: Equatable, Sendable {
    public var title: String
    public var metaDescription: String
    public var text: String
    public var rawLinks: [String]
    public var rawScripts: [String]

    public init(title: String = "", metaDescription: String = "", text: String = "", rawLinks: [String] = [], rawScripts: [String] = []) {
        self.title = title
        self.metaDescription = metaDescription
        self.text = text
        self.rawLinks = rawLinks
        self.rawScripts = rawScripts
    }
}

/// A small, dependency-free HTML reader. It does not build a DOM. It reads
/// the title, the meta description, the visible text and the link targets.
public enum HTMLTextExtractor {
    private static let skipContainerTags: Set<String> = [
        "script", "style", "noscript", "svg", "template", "iframe", "canvas", "object", "math"
    ]

    private static let blockTags: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "dd", "div", "dl", "dt", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header",
        "hr", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tbody", "td", "tfoot",
        "th", "thead", "tr", "ul", "button", "option", "caption", "details", "summary"
    ]

    private static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ",
        "ensp": " ", "emsp": " ", "thinsp": " ", "zwnj": "", "zwj": "", "shy": "",
        "ndash": "\u{2013}", "mdash": "\u{2014}", "hellip": "\u{2026}", "copy": "\u{00A9}",
        "reg": "\u{00AE}", "trade": "\u{2122}", "rsquo": "\u{2019}", "lsquo": "\u{2018}",
        "rdquo": "\u{201D}", "ldquo": "\u{201C}", "sbquo": "\u{201A}", "bdquo": "\u{201E}",
        "middot": "\u{00B7}", "bull": "\u{2022}", "laquo": "\u{00AB}", "raquo": "\u{00BB}",
        "times": "\u{00D7}", "divide": "\u{00F7}", "deg": "\u{00B0}", "euro": "\u{20AC}",
        "pound": "\u{00A3}", "yen": "\u{00A5}", "cent": "\u{00A2}", "sect": "\u{00A7}",
        "para": "\u{00B6}", "plusmn": "\u{00B1}", "frac12": "\u{00BD}", "frac14": "\u{00BC}",
        "frac34": "\u{00BE}", "eacute": "\u{00E9}", "egrave": "\u{00E8}", "aacute": "\u{00E1}",
        "agrave": "\u{00E0}", "iacute": "\u{00ED}", "oacute": "\u{00F3}", "uacute": "\u{00FA}",
        "ntilde": "\u{00F1}", "ccedil": "\u{00E7}", "uuml": "\u{00FC}", "ouml": "\u{00F6}",
        "auml": "\u{00E4}", "szlig": "\u{00DF}", "acirc": "\u{00E2}", "ecirc": "\u{00EA}",
        "ocirc": "\u{00F4}", "icirc": "\u{00EE}", "ucirc": "\u{00FB}", "euml": "\u{00EB}",
        "iuml": "\u{00EF}", "yuml": "\u{00FF}", "check": "\u{2713}", "star": "\u{2606}"
    ]

    // MARK: - Public API

    /// Parses HTML into title, meta description, visible text and raw links.
    public static func parse(_ html: String) -> ParsedHTMLPage {
        var parser = Parser(html: html)
        return parser.run()
    }

    public static func title(from html: String) -> String {
        parse(html).title
    }

    public static func visibleText(from html: String) -> String {
        parse(html).text
    }

    public static func links(from html: String) -> [String] {
        parse(html).rawLinks
    }

    /// Turns downloaded bytes into a string. Tries UTF-8, then the declared
    /// charset, then Windows-1252 / Latin-1.
    public static func decode(data: Data, charset: String? = nil) -> String {
        var bytes = data
        // Remove a UTF-8 BOM if it is present.
        if bytes.count >= 3 && bytes[bytes.startIndex] == 0xEF && bytes[bytes.startIndex + 1] == 0xBB && bytes[bytes.startIndex + 2] == 0xBF {
            bytes = bytes.dropFirst(3)
        }
        if let s = String(data: bytes, encoding: .utf8) { return s }
        if let charset {
            let name = charset.lowercased()
            if name.contains("1252") {
                if let s = String(data: bytes, encoding: .windowsCP1252) { return s }
            }
            if name.contains("8859-1") || name.contains("latin") {
                if let s = String(data: bytes, encoding: .isoLatin1) { return s }
            }
            if name.contains("utf-16") {
                if let s = String(data: bytes, encoding: .utf16) { return s }
            }
            if name.contains("ascii") {
                if let s = String(data: bytes, encoding: .ascii) { return s }
            }
            if name.contains("1251") {
                if let s = String(data: bytes, encoding: .windowsCP1251) { return s }
            }
            if name.contains("1250") {
                if let s = String(data: bytes, encoding: .windowsCP1250) { return s }
            }
        }
        return String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    /// Decodes named and numeric HTML character references.
    public static func decodeEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }
        var out = String()
        out.reserveCapacity(input.count)
        var i = input.startIndex
        let end = input.endIndex
        while i < end {
            let c = input[i]
            if c == "&" {
                let limit = input.index(i, offsetBy: 12, limitedBy: end) ?? end
                if let semi = input[i..<limit].firstIndex(of: ";") {
                    let body = String(input[input.index(after: i)..<semi])
                    if !body.isEmpty, let decoded = decodeEntityBody(body) {
                        out.append(decoded)
                        i = input.index(after: semi)
                        continue
                    }
                }
            }
            out.append(c)
            i = input.index(after: i)
        }
        return out
    }

    // MARK: - Text helpers

    static func decodeEntityBody(_ body: String) -> String? {
        if body.hasPrefix("#") {
            let num = body.dropFirst()
            var value: UInt32?
            if num.hasPrefix("x") || num.hasPrefix("X") {
                value = UInt32(num.dropFirst(), radix: 16)
            } else {
                value = UInt32(num, radix: 10)
            }
            if let value, let scalar = UnicodeScalar(value) {
                return String(Character(scalar))
            }
            return nil
        }
        if let direct = namedEntities[body] { return direct }
        if let lower = namedEntities[body.lowercased()] { return lower }
        return nil
    }

    static func collapseSpaces(_ s: String) -> String {
        var out = String()
        out.reserveCapacity(s.count)
        var pendingSpace = false
        for ch in s {
            if ch == " " || ch == "\t" || ch == "\n" || ch == "\r" || ch == "\u{00A0}" || ch == "\u{000C}" {
                if !out.isEmpty { pendingSpace = true }
            } else {
                if pendingSpace {
                    out.append(" ")
                    pendingSpace = false
                }
                out.append(ch)
            }
        }
        return out
    }

    static func normalizeWhitespace(_ text: String) -> String {
        var lines: [String] = []
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = collapseSpaces(String(rawLine))
            if !line.isEmpty { lines.append(line) }
        }
        return lines.joined(separator: "\n")
    }

    static func cleanInline(_ s: String) -> String {
        collapseSpaces(decodeEntities(s))
    }

    /// Reads attributes from the part of a tag after the tag name.
    static func parseAttributes(_ source: String) -> [String: String] {
        var result: [String: String] = [:]
        let chars = Array(source)
        var i = 0
        let n = chars.count
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{000C}" }

        while i < n {
            while i < n && (isSpace(chars[i]) || chars[i] == "/") { i += 1 }
            if i >= n { break }
            let nameStart = i
            while i < n && !isSpace(chars[i]) && chars[i] != "=" && chars[i] != "/" && chars[i] != ">" { i += 1 }
            let name = String(chars[nameStart..<i]).lowercased()
            while i < n && isSpace(chars[i]) { i += 1 }
            if i < n && chars[i] == "=" {
                i += 1
                while i < n && isSpace(chars[i]) { i += 1 }
                var value = ""
                if i < n && (chars[i] == "\"" || chars[i] == "'") {
                    let quote = chars[i]
                    i += 1
                    let valueStart = i
                    while i < n && chars[i] != quote { i += 1 }
                    value = String(chars[valueStart..<i])
                    if i < n { i += 1 }
                } else {
                    let valueStart = i
                    while i < n && !isSpace(chars[i]) && chars[i] != ">" { i += 1 }
                    value = String(chars[valueStart..<i])
                }
                if !name.isEmpty && result[name] == nil {
                    result[name] = decodeEntities(value)
                }
            } else if !name.isEmpty && result[name] == nil {
                result[name] = ""
            }
        }
        return result
    }

    // MARK: - Parser

    private struct Parser {
        let html: String
        var idx: String.Index
        var title = ""
        var metaDescription = ""
        var ogDescription = ""
        var text = ""
        var rawLinks: [String] = []
        var rawScripts: [String] = []
        var inHead = false
        var inTitle = false
        var titleBuffer = ""
        var baseURL: URL?

        init(html: String) {
            self.html = html
            self.idx = html.startIndex
        }

        mutating func run() -> ParsedHTMLPage {
            let end = html.endIndex
            while idx < end {
                guard let lt = html[idx...].firstIndex(of: "<") else {
                    appendText(String(html[idx...]))
                    break
                }
                if lt > idx {
                    appendText(String(html[idx..<lt]))
                }
                idx = lt

                if html[idx...].hasPrefix("<!--") {
                    if let close = html.range(of: "-->", range: idx..<end) {
                        idx = close.upperBound
                    } else {
                        idx = end
                    }
                    continue
                }
                if html[idx...].hasPrefix("<!") || html[idx...].hasPrefix("<?") {
                    if let gt = html[idx...].firstIndex(of: ">") {
                        idx = html.index(after: gt)
                    } else {
                        idx = end
                    }
                    continue
                }

                let afterLt = html.index(after: idx)
                guard afterLt < end else { break }

                // Closing tag
                if html[afterLt] == "/" {
                    var p = html.index(after: afterLt)
                    let nameStart = p
                    while p < end, isTagNameChar(html[p]) { p = html.index(after: p) }
                    let name = html[nameStart..<p].lowercased()
                    if let gt = html[p...].firstIndex(of: ">") {
                        idx = html.index(after: gt)
                    } else {
                        idx = end
                    }
                    if name == "head" {
                        inHead = false
                    } else if name == "title" {
                        if inTitle {
                            inTitle = false
                            if title.isEmpty { title = HTMLTextExtractor.cleanInline(titleBuffer) }
                        }
                    } else if HTMLTextExtractor.blockTags.contains(name) {
                        appendSeparator()
                    }
                    continue
                }

                // Opening tag
                var p = afterLt
                let nameStart = p
                while p < end, isTagNameChar(html[p]) { p = html.index(after: p) }
                let name = String(html[nameStart..<p]).lowercased()

                // Find the end of the tag, skipping quoted attribute values.
                var quote: Character? = nil
                var q = p
                var tagEnd: String.Index? = nil
                while q < end {
                    let ch = html[q]
                    if let activeQuote = quote {
                        if ch == activeQuote { quote = nil }
                    } else if ch == "\"" || ch == "'" {
                        quote = ch
                    } else if ch == ">" {
                        tagEnd = q
                        break
                    }
                    q = html.index(after: q)
                }
                let attrString = String(html[p..<(tagEnd ?? end)])
                idx = tagEnd.map { html.index(after: $0) } ?? end
                if name.isEmpty { continue }

                // Skip whole containers such as script and style. The src of a
                // script tag is kept so the crawl can read the script for links.
                if HTMLTextExtractor.skipContainerTags.contains(name) {
                    if name == "script" {
                        let attrs = HTMLTextExtractor.parseAttributes(attrString)
                        if let src = attrs["src"]?.trimmingCharacters(in: .whitespacesAndNewlines), !src.isEmpty {
                            if let baseURL, let resolved = URL(string: src, relativeTo: baseURL) {
                                rawScripts.append(resolved.absoluteString)
                            } else {
                                rawScripts.append(src)
                            }
                        }
                    }
                    let closing = "</" + name
                    if let closeRange = html.range(of: closing, options: [.caseInsensitive], range: idx..<end) {
                        if let gt = html[closeRange.lowerBound...].firstIndex(of: ">") {
                            idx = html.index(after: gt)
                        } else {
                            idx = end
                        }
                    } else {
                        idx = end
                    }
                    continue
                }

                switch name {
                case "head":
                    inHead = true
                case "body":
                    inHead = false
                case "base":
                    let attrs = HTMLTextExtractor.parseAttributes(attrString)
                    if let href = attrs["href"], let url = URL(string: href) {
                        baseURL = url
                    }
                case "title":
                    if inHead {
                        inTitle = true
                        titleBuffer = ""
                    }
                case "meta":
                    let attrs = HTMLTextExtractor.parseAttributes(attrString)
                    let key = (attrs["name"] ?? attrs["property"] ?? "").lowercased()
                    if let content = attrs["content"], !content.isEmpty {
                        if key == "description", metaDescription.isEmpty {
                            metaDescription = HTMLTextExtractor.cleanInline(content)
                        } else if key == "og:description", ogDescription.isEmpty {
                            ogDescription = HTMLTextExtractor.cleanInline(content)
                        }
                    }
                case "a":
                    let attrs = HTMLTextExtractor.parseAttributes(attrString)
                    if let href = attrs["href"]?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty {
                        if let baseURL, let resolved = URL(string: href, relativeTo: baseURL) {
                            rawLinks.append(resolved.absoluteString)
                        } else {
                            rawLinks.append(href)
                        }
                    }
                default:
                    break
                }

                if HTMLTextExtractor.blockTags.contains(name) {
                    appendSeparator()
                }
            }

            if inTitle && title.isEmpty {
                title = HTMLTextExtractor.cleanInline(titleBuffer)
            }
            if metaDescription.isEmpty {
                metaDescription = ogDescription
            }
            let cleaned = HTMLTextExtractor.normalizeWhitespace(text)
            let finalTitle = HTMLTextExtractor.collapseSpaces(title)
            return ParsedHTMLPage(
                title: finalTitle,
                metaDescription: metaDescription,
                text: cleaned,
                rawLinks: rawLinks,
                rawScripts: rawScripts
            )
        }

        private func isTagNameChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "-" || c == ":"
        }

        private mutating func appendText(_ raw: String) {
            if inTitle {
                titleBuffer += raw
                return
            }
            if inHead { return }
            text += HTMLTextExtractor.decodeEntities(raw)
        }

        private mutating func appendSeparator() {
            if !inHead && !inTitle {
                text += "\n"
            }
        }
    }
}
