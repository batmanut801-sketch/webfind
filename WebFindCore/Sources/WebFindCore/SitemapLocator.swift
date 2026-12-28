import Foundation

/// Finds where a site keeps its sitemap. Sitemaps named in robots.txt come
/// first, then common file names: sitemap.xml, sitemap_index.xml,
/// sitemap-index.xml and sitemap.txt.
public enum SitemapLocator {
    /// Common sitemap file names tried when robots.txt does not list one.
    public static let commonPaths = ["sitemap.xml", "sitemap_index.xml", "sitemap-index.xml", "sitemap.txt"]
    /// Maximum number of sitemap URLs to try for one seed.
    public static let maximumCandidates = 6

    /// Reads `Sitemap:` lines from robots.txt. Returns http(s) URLs, in order,
    /// without duplicates. Comments after `#` are ignored.
    public static func sitemaps(inRobots text: String) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = String(rawLine)
            if let hash = line.firstIndex(of: "#") { line = String(line[..<hash]) }
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            guard field == "sitemap" else { continue }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard let url = URL(string: value),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
                  let host = url.host, !host.isEmpty else { continue }
            let key = url.absoluteString
            if seen.insert(key).inserted { out.append(key) }
        }
        return out
    }

    /// Candidate sitemap URLs for one seed. Sitemaps named in robots.txt come
    /// first (same site only), then the common paths that are not in the list
    /// yet. The result has at most `maximumCandidates` entries.
    public static func candidates(origin: URL, robotsText: String?) -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        let seedHost = origin.host ?? ""
        func add(_ url: URL) {
            guard out.count < maximumCandidates else { return }
            guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
            guard let host = url.host, !host.isEmpty, DomainRules.host(host, matches: seedHost) else { return }
            let key = url.absoluteString
            if seen.insert(key).inserted { out.append(url) }
        }
        if let robotsText {
            for text in sitemaps(inRobots: robotsText) {
                if let url = URL(string: text) { add(url) }
            }
        }
        for path in commonPaths {
            add(origin.appendingPathComponent(path))
        }
        return out
    }
}
