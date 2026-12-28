import Foundation

/// A crawl seed. The URL is always an origin, for example `https://www.wikipedia.org`.
public struct Seed: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var url: String
    public var isStarter: Bool
    public var addedAt: Date

    public init(id: UUID = UUID(), url: String, isStarter: Bool = false, addedAt: Date = Date()) {
        self.id = id
        self.url = url
        self.isStarter = isStarter
        self.addedAt = addedAt
    }

    public var host: String {
        URL(string: url)?.host?.lowercased() ?? url.lowercased()
    }

    public var displayName: String {
        var h = host
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }
}

/// One page stored in the local index.
public struct IndexedPage: Codable, Hashable, Sendable {
    public var url: String
    public var site: String
    public var title: String
    public var metaDescription: String
    public var text: String
    public var fetchedAt: Date

    public init(
        url: String,
        site: String,
        title: String,
        metaDescription: String = "",
        text: String,
        fetchedAt: Date = Date()
    ) {
        self.url = url
        self.site = site
        self.title = title
        self.metaDescription = metaDescription
        self.text = text
        self.fetchedAt = fetchedAt
    }
}

/// One search hit. `snippet` uses `[[` and `]]` around matched words.
public struct SearchResult: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var url: String
    public var site: String
    public var title: String
    public var metaDescription: String
    public var snippet: String
    public var fetchedAt: Date

    public init(
        id: Int64,
        url: String,
        site: String,
        title: String,
        metaDescription: String,
        snippet: String,
        fetchedAt: Date
    ) {
        self.id = id
        self.url = url
        self.site = site
        self.title = title
        self.metaDescription = metaDescription
        self.snippet = snippet
        self.fetchedAt = fetchedAt
    }

    public var displayTitle: String {
        title.isEmpty ? url : title
    }
}

public enum UserAgentMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case single
    case rotate

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .single: return "One user agent"
        case .rotate: return "Rotate list"
        }
    }
}

public enum UserAgentPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case googlebot
    case bingbot
    case chromeIPhone
    case webfind
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .googlebot: return "Googlebot"
        case .bingbot: return "Bingbot"
        case .chromeIPhone: return "Chrome on iPhone"
        case .webfind: return "WebFind crawler"
        case .custom: return "Custom"
        }
    }

    public var userAgent: String {
        switch self {
        case .googlebot:
            return "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
        case .bingbot:
            return "Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)"
        case .chromeIPhone:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1"
        case .webfind:
            return "WebFindBot/1.0 (+https://github.com/batmanut801-sketch/webfind)"
        case .custom:
            return ""
        }
    }
}

/// All user settings. Stored as JSON in UserDefaults by the app.
public struct CrawlSettings: Codable, Equatable, Sendable {
    /// AdGuard JSON API endpoint. The JSON API lives at `/resolve`. The path
    /// `/dns-query` only accepts the binary DNS format and answers a JSON-style
    /// `?name=` request with HTTP 400 ("no 'dns' query parameter found").
    public static let defaultDoHEndpoint = "https://dns.adguard-dns.com/resolve"
    /// The old JSON endpoint used by version 1.0.0 and 1.1.0. Saved settings
    /// with this value are moved to `defaultDoHEndpoint`.
    public static let legacyDoHEndpoints = [
        "https://dns.adguard-dns.com/dns-query",
        "https://dns.adguard.com/dns-query",
    ]
    /// Default page cap for one crawl. There is no upper limit: the user can
    /// type any positive number (the floor is 1).
    public static let defaultPageCap = 200
    /// Above this value the screens show a quiet warning that a crawl will take a long time.
    public static let largePageCapWarning = 200
    public static let maximumDepth = 5

    public var pageCap: Int = 200
    public var maxDepth: Int = 2
    public var delaySeconds: Double = 1.0
    public var userAgentMode: UserAgentMode = .single
    public var selectedPreset: UserAgentPreset = .webfind
    public var customUserAgent: String = ""
    public var rotationList: [String] = UserAgentPreset.allCases
        .filter { $0 != .custom }
        .map(\.userAgent)
    public var dohEnabled: Bool = true
    public var dohEndpoint: String = CrawlSettings.defaultDoHEndpoint
    public var allowedDomains: [String] = []
    public var blockedDomains: [String] = []
    public var refreshExisting: Bool = false
    /// How many candidate domain names the "Guess domains from words" mode builds and checks.
    public var guessCandidateLimit: Int = 200
    /// Extra domain endings for "Guess domains from words", for example `ai` or `co.uk`.
    /// The built-in endings (.com, .net, .org, .io, .co, .us) are always used.
    public var customTLDs: [String] = []

    public init() {}

    private enum CodingKeys: String, CodingKey {
        case pageCap, maxDepth, delaySeconds, userAgentMode, selectedPreset, customUserAgent
        case rotationList, dohEnabled, dohEndpoint, allowedDomains, blockedDomains, refreshExisting
        case guessCandidateLimit, customTLDs
    }

    /// Decodes saved settings. A key that is missing (for example settings
    /// saved by an older version of the app) takes its default value.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = CrawlSettings()
        pageCap = try container.decodeIfPresent(Int.self, forKey: .pageCap) ?? defaults.pageCap
        maxDepth = try container.decodeIfPresent(Int.self, forKey: .maxDepth) ?? defaults.maxDepth
        delaySeconds = try container.decodeIfPresent(Double.self, forKey: .delaySeconds) ?? defaults.delaySeconds
        userAgentMode = try container.decodeIfPresent(UserAgentMode.self, forKey: .userAgentMode) ?? defaults.userAgentMode
        selectedPreset = try container.decodeIfPresent(UserAgentPreset.self, forKey: .selectedPreset) ?? defaults.selectedPreset
        customUserAgent = try container.decodeIfPresent(String.self, forKey: .customUserAgent) ?? defaults.customUserAgent
        rotationList = try container.decodeIfPresent([String].self, forKey: .rotationList) ?? defaults.rotationList
        dohEnabled = try container.decodeIfPresent(Bool.self, forKey: .dohEnabled) ?? defaults.dohEnabled
        dohEndpoint = try container.decodeIfPresent(String.self, forKey: .dohEndpoint) ?? defaults.dohEndpoint
        allowedDomains = try container.decodeIfPresent([String].self, forKey: .allowedDomains) ?? defaults.allowedDomains
        blockedDomains = try container.decodeIfPresent([String].self, forKey: .blockedDomains) ?? defaults.blockedDomains
        refreshExisting = try container.decodeIfPresent(Bool.self, forKey: .refreshExisting) ?? defaults.refreshExisting
        guessCandidateLimit = try container.decodeIfPresent(Int.self, forKey: .guessCandidateLimit) ?? defaults.guessCandidateLimit
        customTLDs = try container.decodeIfPresent([String].self, forKey: .customTLDs) ?? defaults.customTLDs
    }

    /// The user agent used when mode is `.single`.
    public var singleUserAgent: String {
        if selectedPreset == .custom {
            let custom = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
            return custom.isEmpty ? UserAgentPreset.webfind.userAgent : custom
        }
        return selectedPreset.userAgent
    }

    /// Returns a copy with values clamped to valid ranges and lists cleaned.
    public func normalized() -> CrawlSettings {
        var copy = self
        copy.pageCap = max(1, pageCap)
        copy.guessCandidateLimit = min(DomainGuesser.maximumCandidateLimit, max(1, guessCandidateLimit))
        copy.customTLDs = DomainGuesser.normalizeTLDs(customTLDs)
        copy.maxDepth = min(CrawlSettings.maximumDepth, max(0, maxDepth))
        copy.delaySeconds = min(30, max(0, delaySeconds))
        copy.customUserAgent = customUserAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.dohEndpoint = dohEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        if copy.dohEndpoint.isEmpty { copy.dohEndpoint = CrawlSettings.defaultDoHEndpoint }
        copy.dohEndpoint = CrawlSettings.migratedDoHEndpoint(copy.dohEndpoint)
        copy.allowedDomains = DomainRules.normalizeList(allowedDomains)
        copy.blockedDomains = DomainRules.normalizeList(blockedDomains)
        copy.rotationList = rotationList
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if copy.rotationList.isEmpty {
            copy.rotationList = UserAgentPreset.allCases
                .filter { $0 != .custom }
                .map(\.userAgent)
        }
        return copy
    }

    /// Moves the old AdGuard JSON path (`/dns-query`) to the working `/resolve`
    /// path. Any other custom endpoint is returned as is.
    public static func migratedDoHEndpoint(_ endpoint: String) -> String {
        var cleaned = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix("/") { cleaned.removeLast() }
        if legacyDoHEndpoints.contains(cleaned.lowercased()) {
            return defaultDoHEndpoint
        }
        return endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Settings for the small BGProcessingTask top-up crawl.
    public func topUp(base: CrawlSettings, pageCap: Int = 12, maxDepth: Int = 1, delaySeconds: Double = 0.2) -> CrawlSettings {
        var copy = base.normalized()
        copy.pageCap = min(copy.pageCap, pageCap)
        copy.maxDepth = min(copy.maxDepth, maxDepth)
        copy.delaySeconds = min(copy.delaySeconds, delaySeconds)
        copy.refreshExisting = true
        return copy
    }
}
