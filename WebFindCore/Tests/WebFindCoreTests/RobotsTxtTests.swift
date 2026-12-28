import XCTest
@testable import WebFindCore

final class RobotsTxtTests: XCTestCase {
    private let robots = """
    # Example robots.txt
    User-agent: *
    Disallow: /private/
    Allow: /private/public/
    Disallow: /*.pdf$

    User-agent: Googlebot
    Disallow: /google-only/

    User-agent: WebFindBot
    Disallow: /secret/
    """

    private let chromeUA = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) CriOS/131.0.6778.73 Mobile/15E148 Safari/604.1"
    private let googlebotUA = "Mozilla/5.0 (compatible; Googlebot/2.1; +http://www.google.com/bot.html)"
    private let bingbotUA = "Mozilla/5.0 (compatible; bingbot/2.0; +http://www.bing.com/bingbot.htm)"
    private let webfindUA = "WebFindBot/1.0 (+https://github.com/batmanut801-sketch/webfind)"

    func testProductTokens() {
        XCTAssertEqual(RobotsUserAgent.productToken(for: googlebotUA), "googlebot")
        XCTAssertEqual(RobotsUserAgent.productToken(for: bingbotUA), "bingbot")
        XCTAssertEqual(RobotsUserAgent.productToken(for: webfindUA), "webfindbot")
        XCTAssertEqual(RobotsUserAgent.productToken(for: chromeUA), "*")
        XCTAssertEqual(RobotsUserAgent.productToken(for: "MyCustomCrawler/2.0"), "*")
    }

    func testWildcardGroupAppliesToBrowserUserAgent() {
        let parsed = RobotsTxt.parse(robots, userAgent: chromeUA)
        XCTAssertTrue(parsed.isAllowed(path: "/"))
        XCTAssertTrue(parsed.isAllowed(path: "/news/today"))
        XCTAssertFalse(parsed.isAllowed(path: "/private/page"))
        XCTAssertTrue(parsed.isAllowed(path: "/private/public/page"))
        XCTAssertTrue(parsed.isAllowed(path: "/private/public/deeper"))
        XCTAssertFalse(parsed.isAllowed(path: "/files/report.pdf"))
        XCTAssertTrue(parsed.isAllowed(path: "/files/report.pdf?download=1"))
        XCTAssertTrue(parsed.isAllowed(path: "/google-only/x"), "The Googlebot group does not apply to browsers")
    }

    func testNamedGroupIsUsedForGooglebotAndBingbot() {
        let google = RobotsTxt.parse(robots, userAgent: googlebotUA)
        XCTAssertFalse(google.isAllowed(path: "/google-only/x"))
        XCTAssertTrue(google.isAllowed(path: "/private/page"), "Googlebot's own group has no /private rule")

        // No Bingbot group: the wildcard group applies.
        let bing = RobotsTxt.parse(robots, userAgent: bingbotUA)
        XCTAssertFalse(bing.isAllowed(path: "/private/page"))
        XCTAssertFalse(bing.isAllowed(path: "/files/report.pdf"))
        XCTAssertTrue(bing.isAllowed(path: "/google-only/x"))
    }

    func testWebFindCrawlerGroup() {
        let parsed = RobotsTxt.parse(robots, userAgent: webfindUA)
        XCTAssertFalse(parsed.isAllowed(path: "/secret/page"))
        XCTAssertTrue(parsed.isAllowed(path: "/private/page"), "WebFindBot has its own group, so the wildcard group does not apply")
        XCTAssertTrue(parsed.isAllowed(path: "/google-only/x"))
    }

    func testURLQueryIsPartOfTheCheckedPath() {
        let text = """
        User-agent: *
        Disallow: /search?q=
        Disallow: /*?sort=private
        """
        let parsed = RobotsTxt.parse(text, userAgent: webfindUA)
        XCTAssertFalse(parsed.isAllowed(url: URL(string: "https://example.com/search?q=swift")!))
        XCTAssertTrue(parsed.isAllowed(url: URL(string: "https://example.com/search")!))
        XCTAssertFalse(parsed.isAllowed(url: URL(string: "https://example.com/list?sort=private")!))
        XCTAssertTrue(parsed.isAllowed(url: URL(string: "https://example.com/list?sort=public")!))
    }

    func testLongestPatternWinsAndAllowWinsTies() {
        let longest = RobotsTxt.parse("User-agent: *\nDisallow: /page\nAllow: /page/about\n", userAgent: webfindUA)
        XCTAssertTrue(longest.isAllowed(path: "/page/about"))
        XCTAssertTrue(longest.isAllowed(path: "/page/about/team"))
        XCTAssertFalse(longest.isAllowed(path: "/page/contact"))

        let tie = RobotsTxt.parse("User-agent: *\nDisallow: /same\nAllow: /same\n", userAgent: webfindUA)
        XCTAssertTrue(tie.isAllowed(path: "/same"))
    }

    func testMultipleGroupsAndMultipleAgents() {
        let text = """
        User-agent: Googlebot
        User-agent: WebFindBot
        Disallow: /both/

        User-agent: *
        Disallow: /all/

        User-agent: Googlebot
        Disallow: /google-extra/
        """
        let wf = RobotsTxt.parse(text, userAgent: webfindUA)
        XCTAssertFalse(wf.isAllowed(path: "/both/x"))
        XCTAssertTrue(wf.isAllowed(path: "/all/x"), "A named agent group replaces the wildcard group")
        XCTAssertTrue(wf.isAllowed(path: "/google-extra/x"))

        let google = RobotsTxt.parse(text, userAgent: googlebotUA)
        XCTAssertFalse(google.isAllowed(path: "/both/x"))
        XCTAssertFalse(google.isAllowed(path: "/google-extra/x"))
        XCTAssertTrue(google.isAllowed(path: "/all/x"))
        XCTAssertTrue(google.isAllowed(path: "/other/x"))
    }

    func testEmptyAndMissingRules() {
        XCTAssertTrue(RobotsTxt.allowAll.isAllowed(path: "/anything"))
        XCTAssertFalse(RobotsTxt.disallowAll.isAllowed(path: "/anything"))

        let emptyDisallow = RobotsTxt.parse("User-agent: *\nDisallow:\n", userAgent: webfindUA)
        XCTAssertTrue(emptyDisallow.isAllowed(path: "/anything"))

        let noRules = RobotsTxt.parse("", userAgent: webfindUA)
        XCTAssertTrue(noRules.isAllowed(path: "/anything"))

        let commentsOnly = RobotsTxt.parse("# nothing here\n\n", userAgent: webfindUA)
        XCTAssertTrue(commentsOnly.hasRules == false)
    }
}
