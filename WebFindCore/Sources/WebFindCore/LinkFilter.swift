import Foundation

/// Domain list helpers: normalize, parse and match domains and subdomains.
public enum DomainRules {
    /// Turns "https://www.Example.com/path" or "*.example.com" into "example.com".
    public static func normalizeDomain(_ raw: String) -> String {
        var d = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let schemeRange = d.range(of: "://") {
            d = String(d[schemeRange.upperBound...])
        }
        if let slash = d.firstIndex(of: "/") { d = String(d[..<slash]) }
        if let colon = d.firstIndex(of: ":") { d = String(d[..<colon]) }
        while d.hasPrefix("*.") { d.removeFirst(2) }
        while d.hasPrefix(".") { d.removeFirst() }
        while d.hasSuffix(".") { d.removeLast() }
        if d.hasPrefix("www.") { d.removeFirst(4) }
        return d
    }

    /// Lowercase host without a trailing dot or leading "www.".
    public static func normalizeHost(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    /// True when the host is the domain itself or a subdomain of it.
    public static func host(_ host: String, matches domain: String) -> Bool {
        let h = normalizeHost(host)
        let d = normalizeDomain(domain)
        if h.isEmpty || d.isEmpty { return false }
        return h == d || h.hasSuffix("." + d)
    }

    public static func matchesAny(_ hostname: String, domains: [String]) -> Bool {
        domains.contains { DomainRules.host(hostname, matches: $0) }
    }

    /// Splits text on new lines, commas, semicolons and spaces, then normalizes.
    public static func normalizeList(_ list: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in list {
            let pieces = raw.split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "," || $0 == ";" || $0 == " " || $0 == "\t" })
            for piece in pieces {
                let domain = normalizeDomain(String(piece))
                if !domain.isEmpty && !seen.contains(domain) {
                    seen.insert(domain)
                    out.append(domain)
                }
            }
        }
        return out
    }

    public static func parseList(_ text: String) -> [String] {
        normalizeList([text])
    }
}

/// Decides which links a crawl may follow.
public struct LinkFilter: Equatable, Sendable {
    public var seedHost: String
    public var allowedDomains: [String]
    public var blockedDomains: [String]

    public init(seedHost: String, allowedDomains: [String] = [], blockedDomains: [String] = []) {
        self.seedHost = DomainRules.normalizeHost(seedHost)
        self.allowedDomains = allowedDomains
        self.blockedDomains = blockedDomains
    }

    /// File extensions that are never HTML pages.
    public static let nonHTMLFileExtensions: Set<String> = [
        // images
        "jpg", "jpeg", "png", "gif", "webp", "svg", "ico", "bmp", "tif", "tiff", "avif", "heic",
        // documents
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "rtf", "epub", "mobi", "csv",
        // archives and binaries
        "zip", "gz", "tgz", "bz2", "xz", "rar", "7z", "tar", "iso", "dmg", "exe", "msi", "apk", "ipa", "deb", "rpm", "bin", "pkg",
        // audio and video
        "mp3", "mp4", "m4a", "m4v", "mov", "avi", "mkv", "webm", "wav", "ogg", "ogv", "flac", "aac", "wmv", "mpg", "mpeg", "3gp",
        // web assets and data
        "css", "js", "mjs", "json", "xml", "rss", "atom", "woff", "woff2", "ttf", "otf", "eot", "map", "wasm", "txt", "md", "ics", "vcf"
    ]

    public static let trackingQueryPrefixes: [String] = ["utm_", "mc_", "pk_", "mtm_"]
    public static let trackingQueryNames: Set<String> = [
        "fbclid", "gclid", "dclid", "msclkid", "igshid", "yclid", "twclid", "gbraid", "wbraid",
        "mc_cid", "mc_eid", "_ga", "_gl", "ref_src", "ref_url", "spm", "si"
    ]

    /// Makes an absolute, clean http(s) URL. Returns nil for non-http(s) links,
    /// fragments, scripts and empty input. The fragment is removed and common
    /// tracking parameters are removed from the query.
    public static func canonicalize(_ raw: String, baseURL: URL?) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("#") { return nil }
        if lower.hasPrefix("mailto:") || lower.hasPrefix("javascript:") || lower.hasPrefix("tel:") ||
            lower.hasPrefix("data:") || lower.hasPrefix("sms:") || lower.hasPrefix("about:") {
            return nil
        }
        let resolved: URL
        if let baseURL, let url = URL(string: trimmed, relativeTo: baseURL) {
            resolved = url.absoluteURL
        } else if let url = URL(string: trimmed) {
            resolved = url
        } else {
            return nil
        }
        guard let scheme = resolved.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
        guard var components = URLComponents(url: resolved, resolvingAgainstBaseURL: false) else { return nil }
        guard let host = components.host?.lowercased(), !host.isEmpty else { return nil }
        components.host = host
        components.fragment = nil
        if let port = components.port, (scheme == "http" && port == 80) || (scheme == "https" && port == 443) {
            components.port = nil
        }
        if let items = components.queryItems, !items.isEmpty {
            let kept = items.filter { item in
                let name = item.name.lowercased()
                if trackingQueryNames.contains(name) { return false }
                return !trackingQueryPrefixes.contains { name.hasPrefix($0) }
            }
            components.queryItems = kept.isEmpty ? nil : kept
        }
        if components.path.isEmpty { components.path = "/" }
        return components.url
    }

    /// True when the URL path does not point to a known non-HTML file.
    public static func isHTMLCandidate(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if ext.isEmpty { return true }
        return !nonHTMLFileExtensions.contains(ext)
    }

    /// The host is the seed host or a subdomain of it.
    public func isSameSite(host: String) -> Bool {
        DomainRules.host(host, matches: seedHost)
    }

    /// True when the blocked list does not contain the host and the allowed
    /// list (when not empty) does contain it.
    public func isAllowedByLists(host: String) -> Bool {
        if DomainRules.matchesAny(host, domains: blockedDomains) { return false }
        if allowedDomains.isEmpty { return true }
        return DomainRules.matchesAny(host, domains: allowedDomains)
    }

    /// Full check for a canonical URL.
    public func accepts(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return false }
        guard let host = url.host, !host.isEmpty else { return false }
        guard LinkFilter.isHTMLCandidate(url) else { return false }
        guard isSameSite(host: host) else { return false }
        return isAllowedByLists(host: host)
    }

    /// Resolves, canonicalizes and filters raw href values from a page.
    public func filter(rawLinks: [String], baseURL: URL) -> [URL] {
        var out: [URL] = []
        var seen = Set<String>()
        for raw in rawLinks {
            guard let url = LinkFilter.canonicalize(raw, baseURL: baseURL) else { continue }
            guard accepts(url) else { continue }
            let key = url.absoluteString
            if seen.contains(key) { continue }
            seen.insert(key)
            out.append(url)
        }
        return out
    }
}
