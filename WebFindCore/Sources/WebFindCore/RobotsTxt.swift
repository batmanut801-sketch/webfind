import Foundation

/// A parsed robots.txt file for one user agent.
public struct RobotsTxt: Equatable, Sendable {
    public struct Rule: Equatable, Sendable {
        public let allow: Bool
        public let pattern: String
        public init(allow: Bool, pattern: String) {
            self.allow = allow
            self.pattern = pattern
        }
    }

    public let rules: [Rule]

    public init(rules: [Rule]) {
        self.rules = rules
    }

    public static let allowAll = RobotsTxt(rules: [])
    public static let disallowAll = RobotsTxt(rules: [Rule(allow: false, pattern: "/")])

    public var hasRules: Bool { !rules.isEmpty }

    /// Parses robots.txt and keeps the rules for the best matching group.
    /// The user agent token comes from `RobotsUserAgent.productToken(for:)`.
    /// A `*` token selects the wildcard group.
    public static func parse(_ text: String, userAgent: String) -> RobotsTxt {
        let token = RobotsUserAgent.productToken(for: userAgent)

        var groups: [(agents: [String], rules: [Rule])] = []
        var currentAgents: [String] = []
        var currentRules: [Rule] = []
        var sawRuleInGroup = false

        func flush() {
            if !currentAgents.isEmpty {
                groups.append((agents: currentAgents, rules: currentRules))
            }
            currentAgents = []
            currentRules = []
            sawRuleInGroup = false
        }

        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            var line = String(rawLine)
            if let hash = line.firstIndex(of: "#") {
                line = String(line[..<hash])
            }
            line = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)

            switch field {
            case "user-agent":
                if sawRuleInGroup { flush() }
                let agent = value.lowercased()
                if !agent.isEmpty { currentAgents.append(agent) }
            case "allow", "disallow":
                if currentAgents.isEmpty { continue }
                sawRuleInGroup = true
                if value.isEmpty { continue } // "Disallow:" with no path allows everything
                currentRules.append(Rule(allow: field == "allow", pattern: value))
            default:
                break
            }
        }
        flush()

        // Best match: a group that names our token. Otherwise the "*" group.
        var selected: [Rule] = []
        if token != "*" {
            for group in groups where group.agents.contains(where: { $0 == token || $0.contains(token) }) {
                selected.append(contentsOf: group.rules)
            }
        }
        if selected.isEmpty {
            for group in groups where group.agents.contains("*") {
                selected.append(contentsOf: group.rules)
            }
        }
        return RobotsTxt(rules: selected)
    }

    /// Checks a path (and optional query) against the rules.
    /// The longest matching pattern wins. On a tie, Allow wins.
    public func isAllowed(path: String) -> Bool {
        if rules.isEmpty { return true }
        var target = path
        if target.isEmpty { target = "/" }
        var bestLength = -1
        var bestAllow = true
        for rule in rules {
            if let length = RobotsTxt.matchLength(pattern: rule.pattern, target: target) {
                if length > bestLength || (length == bestLength && rule.allow && !bestAllow) {
                    bestLength = length
                    bestAllow = rule.allow
                }
            }
        }
        return bestLength < 0 ? true : bestAllow
    }

    /// Checks a URL's path and query.
    public func isAllowed(url: URL) -> Bool {
        var path = url.path
        if path.isEmpty { path = "/" }
        if let query = url.query, !query.isEmpty {
            path += "?" + query
        }
        return isAllowed(path: path)
    }

    /// Returns the matched pattern length, or nil when the pattern does not match.
    /// Supports `*` (any characters) and a trailing `$` (end of path).
    static func matchLength(pattern: String, target: String) -> Int? {
        if pattern.isEmpty { return nil }
        var regex = "^"
        let chars = Array(pattern)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "*" {
                regex += ".*"
            } else if c == "$" && i == chars.count - 1 {
                regex += "$"
            } else {
                regex += NSRegularExpression.escapedPattern(for: String(c))
            }
            i += 1
        }
        guard let re = try? NSRegularExpression(pattern: regex) else { return nil }
        let ns = target as NSString
        let range = NSRange(location: 0, length: ns.length)
        guard re.firstMatch(in: target, options: [], range: range) != nil else { return nil }
        return pattern.count
    }
}
