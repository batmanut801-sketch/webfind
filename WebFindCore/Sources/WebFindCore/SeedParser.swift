import Foundation

/// Turns user input and .txt files into seeds.
public enum SeedParser {
    /// Accepts a domain ("example.com"), a full link ("https://example.com/page")
    /// or a link without a scheme ("www.example.com"). The seed is always the
    /// origin (scheme + host + optional port), because a crawl starts at the
    /// homepage and at /sitemap.xml.
    public static func normalize(_ input: String) -> Seed? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.contains(" ") || s.contains("\t") { return nil }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        if s.isEmpty { return nil }
        if let schemeRange = s.range(of: "://") {
            let scheme = s[..<schemeRange.lowerBound].lowercased()
            if scheme != "http" && scheme != "https" { return nil }
        } else {
            s = "https://" + s
        }
        guard let url = URL(string: s), var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        guard let host = components.host?.lowercased(), !host.isEmpty, host.contains(".") else { return nil }
        guard !host.contains(".."), !host.hasPrefix("."), !host.hasSuffix(".") else { return nil }
        if let port = components.port, port < 1 || port > 65535 { return nil }
        components.host = host
        components.user = nil
        components.password = nil
        components.path = ""
        components.query = nil
        components.fragment = nil
        guard let origin = components.url else { return nil }
        return Seed(url: origin.absoluteString.hasSuffix("/") ? String(origin.absoluteString.dropLast()) : origin.absoluteString, isStarter: false)
    }

    /// Parses a .txt file: one seed per line. Empty lines and lines that start
    /// with "#" are ignored. Duplicates are removed.
    public static func parseTextFile(_ text: String) -> [Seed] {
        var out: [Seed] = []
        var seen = Set<String>()
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let line = String(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            guard let seed = normalize(line) else { continue }
            if seen.contains(seed.url) { continue }
            seen.insert(seed.url)
            out.append(seed)
        }
        return out
    }
}

/// The built-in starter list: 50 popular sites in four groups.
public enum StarterSeeds {
    public static let domains: [String] = [
        // News (12)
        "bbc.com", "cnn.com", "npr.org", "reuters.com", "apnews.com", "theguardian.com",
        "nytimes.com", "aljazeera.com", "foxnews.com", "usatoday.com", "washingtonpost.com", "abcnews.go.com",
        // Reference (10)
        "wikipedia.org", "britannica.com", "dictionary.com", "merriam-webster.com", "imdb.com",
        "archive.org", "wikihow.com", "stackexchange.com", "weather.com", "nationalgeographic.com",
        // Forums (8)
        "reddit.com", "news.ycombinator.com", "stackoverflow.com", "quora.com", "xdaforums.com",
        "forums.macrumors.com", "discuss.python.org", "community.spotify.com",
        // Shops (12)
        "amazon.com", "ebay.com", "etsy.com", "walmart.com", "target.com", "bestbuy.com",
        "homedepot.com", "costco.com", "aliexpress.com", "shopify.com", "wayfair.com", "ikea.com",
        // Tech (8)
        "apple.com", "github.com", "arstechnica.com", "theverge.com", "wired.com", "engadget.com",
        "cnet.com", "techcrunch.com"
    ]

    public static func make() -> [Seed] {
        domains.compactMap { SeedParser.normalize($0) }.map { seed in
            var copy = seed
            copy.isStarter = true
            return copy
        }
    }
}
