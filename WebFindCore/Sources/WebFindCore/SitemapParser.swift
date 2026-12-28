import Foundation

/// Reads sitemap XML: a normal urlset or a sitemap index.
public enum SitemapParser {
    public struct Result: Equatable, Sendable {
        public var urls: [String]
        public var sitemaps: [String]
        public init(urls: [String] = [], sitemaps: [String] = []) {
            self.urls = urls
            self.sitemaps = sitemaps
        }
    }

    public static func parse(_ xml: String) -> Result {
        let locs = locValues(in: xml)
        let lower = xml.lowercased()
        if lower.contains("<sitemapindex") {
            return Result(urls: [], sitemaps: locs)
        }
        return Result(urls: locs, sitemaps: [])
    }

    /// Reads a plain-text sitemap: one URL per line. Lines that are empty,
    /// start with `#`, or are not http(s) URLs are ignored.
    public static func parseTextList(_ text: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            guard let url = URL(string: line),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty else { continue }
            if seen.insert(line).inserted { out.append(line) }
        }
        return out
    }

    /// Parses XML, or a plain-text URL list when the text has no XML tags.
    public static func parseAny(_ text: String) -> Result {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<") { return parse(trimmed) }
        return Result(urls: parseTextList(trimmed), sitemaps: [])
    }

    /// Returns the text of every <loc> element in document order.
    static func locValues(in xml: String) -> [String] {
        var out: [String] = []
        var searchStart = xml.startIndex
        let end = xml.endIndex
        while searchStart < end {
            guard let open = xml.range(of: "<loc", options: [.caseInsensitive], range: searchStart..<end) else { break }
            // Make sure "<loc" is the element name and not "<location".
            let afterName = open.upperBound
            if afterName < end {
                let ch = xml[afterName]
                if ch != ">" && ch != " " && ch != "\t" && ch != "\n" && ch != "\r" {
                    searchStart = afterName
                    continue
                }
            }
            guard let openEnd = xml[open.lowerBound...].firstIndex(of: ">") else { break }
            let contentStart = xml.index(after: openEnd)
            guard let close = xml.range(of: "</loc", options: [.caseInsensitive], range: contentStart..<end) else { break }
            let raw = String(xml[contentStart..<close.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty {
                out.append(HTMLTextExtractor.decodeEntities(raw))
            }
            searchStart = close.upperBound
        }
        return out
    }
}
