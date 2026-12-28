import Foundation

/// One likely domain name built from the user's words.
public struct DomainCandidate: Hashable, Identifiable, Sendable {
    /// The host name, for example `utahsolar.com`.
    public let host: String
    /// The seed URL, for example `https://utahsolar.com`.
    public let url: String

    public var id: String { host }

    public init(host: String, url: String) {
        self.host = host
        self.url = url
    }
}

/// Builds likely domain names from words the user types. The app checks these
/// names with the AdGuard DoH resolver only. No search engine or outside index
/// is used.
public enum DomainGuesser {
    public static let tlds = ["com", "net", "org", "io", "co", "us"]
    public static let prefixes = ["the", "my"]
    public static let defaultCandidateLimit = 200
    public static let maximumCandidateLimit = 2000
    public static let maximumWords = 8
    /// Most custom domain endings a user can add.
    public static let maximumCustomTLDs = 20
    /// Longest custom domain ending, in characters (for example `co.uk`).
    public static let maximumTLDLength = 40

    /// Cleans one custom domain ending. A leading dot is optional (`ai` and
    /// `.ai` give the same result). It must have one or more labels of ASCII
    /// letters, digits and hyphens, with single dots between them, and at least
    /// one letter. Returns nil when the text is not a valid ending.
    public static func normalizedTLD(_ raw: String) -> String? {
        let folded = raw.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var value = folded.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while value.hasPrefix(".") { value.removeFirst() }
        while value.hasSuffix(".") { value.removeLast() }
        guard !value.isEmpty, value.count <= maximumTLDLength else { return nil }
        guard value.contains(where: { $0.isASCII && $0.isLetter }) else { return nil }
        let labels = value.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard !label.isEmpty, label.count <= 24 else { return nil }
            guard label.first != "-", label.last != "-" else { return nil }
            for ch in label {
                guard ch.isASCII, ch.isLetter || ch.isNumber || ch == "-" else { return nil }
            }
        }
        return value
    }

    /// Cleans a list of custom domain endings: drops invalid entries, removes
    /// the built-in endings and duplicates, and keeps at most `maximumCustomTLDs`.
    public static func normalizeTLDs(_ raw: [String]) -> [String] {
        var out: [String] = []
        for item in raw {
            guard let tld = normalizedTLD(item) else { continue }
            if tlds.contains(tld) || out.contains(tld) { continue }
            out.append(tld)
            if out.count >= maximumCustomTLDs { break }
        }
        return out
    }

    /// Reads custom domain endings typed in a text field. Entries can be
    /// separated by commas, semicolons, spaces or new lines.
    public static func parseTLDList(_ text: String) -> [String] {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == ";" || $0.isWhitespace })
        return normalizeTLDs(parts.map(String.init))
    }

    /// The built-in endings followed by the valid custom endings.
    public static func effectiveTLDs(custom: [String]) -> [String] {
        tlds + normalizeTLDs(custom)
    }

    /// Keeps a typed candidate limit inside 1 to 2000.
    public static func normalizedLimit(_ value: Int) -> Int {
        min(maximumCandidateLimit, max(1, value))
    }

    /// Splits the input into lower-case ASCII words. Punctuation and marks are
    /// treated as spaces. Diacritics are folded (café -> cafe). Duplicate words
    /// are dropped, and only the first `maximumWords` words are used.
    public static func words(from input: String) -> [String] {
        let folded = input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
        var out: [String] = []
        var current = ""
        func flush() {
            if !current.isEmpty && !out.contains(current) { out.append(current) }
            current = ""
        }
        for ch in folded {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                current.append(ch)
            } else {
                flush()
            }
        }
        flush()
        return Array(out.prefix(maximumWords))
    }

    /// The base names (without a TLD) for the given words, most likely first:
    /// joined, hyphenated, reversed, reversed and hyphenated, prefixes on the
    /// joined form, and for three or more words also joined and hyphenated word
    /// pairs in both orders. Duplicates are removed.
    public static func baseNames(for words: [String]) -> [String] {
        guard !words.isEmpty else { return [] }
        var bases: [String] = []
        func add(_ value: String) {
            if !value.isEmpty && !bases.contains(value) { bases.append(value) }
        }
        let joined = words.joined()
        let hyphenated = words.joined(separator: "-")
        let reversed = words.reversed().joined()
        let reversedHyphenated = words.reversed().joined(separator: "-")
        add(joined)
        add(hyphenated)
        add(reversed)
        add(reversedHyphenated)
        for prefix in prefixes {
            add(prefix + joined)
        }
        if words.count >= 3 {
            for i in words.indices {
                for j in words.indices where j != i {
                    add(words[i] + words[j])
                    add(words[i] + "-" + words[j])
                }
            }
        }
        return bases
    }

    /// Builds the candidate list for the typed words, in order, with each base
    /// name across the common TLDs and any custom endings. Stops at `limit`
    /// (clamped to 1 to 2000).
    public static func candidates(forWords input: String, limit: Int = defaultCandidateLimit, customTLDs: [String] = []) -> [DomainCandidate] {
        let words = words(from: input)
        guard !words.isEmpty else { return [] }
        let cap = normalizedLimit(limit)
        let endings = effectiveTLDs(custom: customTLDs)
        var out: [DomainCandidate] = []
        var seen = Set<String>()
        for base in baseNames(for: words) {
            for tld in endings {
                let host = "\(base).\(tld)"
                if !seen.insert(host).inserted { continue }
                out.append(DomainCandidate(host: host, url: "https://\(host)"))
                if out.count >= cap { return out }
            }
        }
        return out
    }
}

/// Spots parked, for-sale and placeholder pages from their HTML title. The
/// guess mode uses it to skip pages that are obviously not real sites.
public enum ParkedPageDetector {
    /// Lower-case phrases that show a parked, for-sale, empty or placeholder page.
    public static let phrases: [String] = [
        "is for sale",
        "domain is for sale",
        "domain for sale",
        "domain name for sale",
        "this domain is parked",
        "domain is parked",
        "domain parking",
        "parked domain",
        "parked page",
        "parked free",
        "this page is parked",
        "buy this domain",
        "purchase this domain",
        "make an offer",
        "inquire about this domain",
        "domain inquiry",
        "this domain may be for sale",
        "domain expired",
        "domain has expired",
        "expired domain",
        "coming soon",
        "under construction",
        "future home",
        "website coming soon",
        "default web site page",
        "domain default page",
        "plesk default page",
        "welcome to nginx",
        "apache2 ubuntu default page",
        "test page for the apache",
        "index of /",
        "account suspended",
        "page not found",
        "site not found",
        "related searches",
        "sponsored listings"
    ]

    /// Returns true when the title looks like a parked, for-sale or placeholder page.
    public static func looksParked(title: String) -> Bool {
        let lowered = title.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if lowered.isEmpty { return false }
        return phrases.contains { lowered.contains($0) }
    }
}
