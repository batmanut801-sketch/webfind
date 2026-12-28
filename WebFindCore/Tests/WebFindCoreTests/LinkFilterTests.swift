import XCTest
@testable import WebFindCore

final class LinkFilterTests: XCTestCase {
    func testCanonicalizeResolvesAndCleansURLs() {
        let base = URL(string: "https://example.com/news/index.html")!

        XCTAssertEqual(LinkFilter.canonicalize("../about.html", baseURL: base)?.absoluteString, "https://example.com/about.html")
        XCTAssertEqual(LinkFilter.canonicalize("/top?utm_source=x&id=7#section", baseURL: base)?.absoluteString, "https://example.com/top?id=7")
        XCTAssertEqual(LinkFilter.canonicalize("https://Example.COM:443/", baseURL: base)?.absoluteString, "https://example.com/")
        XCTAssertEqual(LinkFilter.canonicalize("http://example.com:80/a?fbclid=1&keep=2", baseURL: base)?.absoluteString, "http://example.com/a?keep=2")
        XCTAssertEqual(LinkFilter.canonicalize("http://example.com:8080/x", baseURL: base)?.absoluteString, "http://example.com:8080/x")
        XCTAssertEqual(LinkFilter.canonicalize("page.html", baseURL: base)?.absoluteString, "https://example.com/news/page.html")

        XCTAssertNil(LinkFilter.canonicalize("#top", baseURL: base))
        XCTAssertNil(LinkFilter.canonicalize("mailto:someone@example.com", baseURL: base))
        XCTAssertNil(LinkFilter.canonicalize("javascript:void(0)", baseURL: base))
        XCTAssertNil(LinkFilter.canonicalize("tel:+15551234", baseURL: base))
        XCTAssertNil(LinkFilter.canonicalize("data:text/plain,hello", baseURL: base))
        XCTAssertNil(LinkFilter.canonicalize("   ", baseURL: base))
        XCTAssertNil(LinkFilter.canonicalize("ftp://example.com/file", baseURL: base))
    }

    func testNonHTMLFilesAreRejected() {
        let rejected = [
            "https://example.com/file.pdf",
            "https://example.com/photo.JPG?size=large",
            "https://example.com/video.mp4",
            "https://example.com/archive.tar.gz",
            "https://example.com/data.json",
            "https://example.com/style.css",
            "https://example.com/app.js",
            "https://example.com/feed.xml",
            "https://example.com/font.woff2",
            "https://example.com/notes.txt"
        ]
        for raw in rejected {
            XCTAssertFalse(LinkFilter.isHTMLCandidate(URL(string: raw)!), raw)
        }
        let accepted = [
            "https://example.com/",
            "https://example.com/page.html",
            "https://example.com/article/123",
            "https://example.com/about?ref=home",
            "https://example.com/page.PHP"
        ]
        for raw in accepted {
            XCTAssertTrue(LinkFilter.isHTMLCandidate(URL(string: raw)!), raw)
        }
    }

    func testSameSiteAllowsSubdomainsAndNothingElse() {
        let filter = LinkFilter(seedHost: "www.wikipedia.org")
        XCTAssertTrue(filter.accepts(URL(string: "https://en.wikipedia.org/wiki/Ada")!))
        XCTAssertTrue(filter.accepts(URL(string: "https://wikipedia.org/")!))
        XCTAssertTrue(filter.accepts(URL(string: "https://www.wikipedia.org/")!))
        XCTAssertFalse(filter.accepts(URL(string: "https://wikipedia.org.evil.com/")!))
        XCTAssertFalse(filter.accepts(URL(string: "https://notwikipedia.org/")!))
        XCTAssertFalse(filter.accepts(URL(string: "https://example.com/")!))
        XCTAssertFalse(filter.accepts(URL(string: "ftp://en.wikipedia.org/")!))
    }

    func testBlockedListWinsOverAllowedList() {
        let blocked = LinkFilter(seedHost: "example.com", allowedDomains: [], blockedDomains: ["ads.example.com"])
        XCTAssertFalse(blocked.accepts(URL(string: "https://ads.example.com/x")!))
        XCTAssertFalse(blocked.accepts(URL(string: "https://sub.ads.example.com/x")!))
        XCTAssertTrue(blocked.accepts(URL(string: "https://www.example.com/x")!))

        let allowed = LinkFilter(seedHost: "example.com", allowedDomains: ["docs.example.com"], blockedDomains: [])
        XCTAssertTrue(allowed.accepts(URL(string: "https://docs.example.com/a")!))
        XCTAssertFalse(allowed.accepts(URL(string: "https://www.example.com/a")!))

        let both = LinkFilter(seedHost: "example.com", allowedDomains: ["example.com"], blockedDomains: ["shop.example.com"])
        XCTAssertFalse(both.accepts(URL(string: "https://shop.example.com/a")!))
        XCTAssertTrue(both.accepts(URL(string: "https://example.com/a")!))
    }

    func testDomainRulesNormalizeAndMatch() {
        XCTAssertEqual(DomainRules.normalizeDomain("https://www.Example.com:8443/path?x=1"), "example.com")
        XCTAssertEqual(DomainRules.normalizeDomain("*.example.org"), "example.org")
        XCTAssertTrue(DomainRules.host("sub.example.com", matches: "example.com"))
        XCTAssertTrue(DomainRules.host("example.com", matches: "www.example.com"))
        XCTAssertFalse(DomainRules.host("notexample.com", matches: "example.com"))
        XCTAssertFalse(DomainRules.host("", matches: "example.com"))
        XCTAssertEqual(
            DomainRules.parseList("Example.com, https://www.foo.org\nbar.net; example.com"),
            ["example.com", "foo.org", "bar.net"]
        )
    }

    func testFilterResolvesRejectsAndDeduplicates() {
        let filter = LinkFilter(seedHost: "news.example.com")
        let base = URL(string: "https://news.example.com/a/index.html")!
        let raw = [
            "/b",
            "https://news.example.com/b",
            "https://other.com/x",
            "https://news.example.com/pic.png",
            "mailto:x@y.z",
            "../c?utm_medium=email",
            "#top",
            "https://cdn.news.example.com/d",
            "",
            "javascript:void(0)"
        ]
        let urls = filter.filter(rawLinks: raw, baseURL: base).map(\.absoluteString)
        XCTAssertEqual(urls, [
            "https://news.example.com/b",
            "https://news.example.com/c",
            "https://cdn.news.example.com/d"
        ])
    }
}
