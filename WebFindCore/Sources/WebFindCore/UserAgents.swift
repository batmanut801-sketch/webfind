import Foundation

/// Picks the robots.txt user-agent token for a given User-Agent string.
public enum RobotsUserAgent {
    /// Returns the robots.txt group token for a User-Agent.
    /// Crawler names match their own group. Browser-like user agents get `*`,
    /// because robots.txt crawler groups do not apply to browsers.
    public static func productToken(for userAgent: String) -> String {
        let ua = userAgent.lowercased()
        if ua.contains("googlebot") { return "googlebot" }
        if ua.contains("bingbot") { return "bingbot" }
        if ua.contains("webfindbot") { return "webfindbot" }
        return "*"
    }
}

/// Gives out the next user agent for each request. In rotate mode the list is
/// used one entry per request, in order, and starts again at the end.
public final class UserAgentProvider {
    private let settings: CrawlSettings
    private var rotationIndex = 0
    private let lock = NSLock()

    public init(settings: CrawlSettings) {
        self.settings = settings.normalized()
    }

    public var singleUserAgent: String {
        settings.singleUserAgent
    }

    public var mode: UserAgentMode {
        settings.userAgentMode
    }

    public var rotationCount: Int {
        settings.rotationList.count
    }

    public func next() -> String {
        switch settings.userAgentMode {
        case .single:
            return settings.singleUserAgent
        case .rotate:
            lock.lock()
            defer { lock.unlock() }
            let list = settings.rotationList
            guard !list.isEmpty else { return UserAgentPreset.webfind.userAgent }
            let ua = list[rotationIndex % list.count]
            rotationIndex += 1
            return ua
        }
    }
}
