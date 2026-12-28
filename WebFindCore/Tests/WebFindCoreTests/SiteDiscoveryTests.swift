import XCTest
@testable import WebFindCore

final class SitemapLocatorTests: XCTestCase {
    func testRobotsSitemaps() {
        let robots = """
        User-agent: *
        Disallow: /private
        Sitemap: https://example.com/custom-map.xml
        sitemap: https://example.com/sitemap.txt # text list
        Sitemap: not a url
        Sitemap: https://example.com/custom-map.xml
        """
        XCTAssertEqual(
            SitemapLocator.sitemaps(inRobots: robots),
            ["https://example.com/custom-map.xml", "https://example.com/sitemap.txt"]
        )
        XCTAssertEqual(SitemapLocator.sitemaps(inRobots: ""), [])
    }

    func testCandidatesPutRobotsSitemapsFirst() {
        let origin = URL(string: "https://example.com")!
        let robots = "Sitemap: https://www.example.com/map.xml\nSitemap: https://example.com/sitemap.txt\n"
        let candidates = SitemapLocator.candidates(origin: origin, robotsText: robots)
        XCTAssertEqual(candidates.map(\.absoluteString), [
            "https://www.example.com/map.xml",
            "https://example.com/sitemap.txt",
            "https://example.com/sitemap.xml",
            "https://example.com/sitemap_index.xml",
            "https://example.com/sitemap-index.xml"
        ])
    }

    func testCandidatesSkipOtherSitesAndKeepLimit() {
        let origin = URL(string: "https://example.com")!
        let extra = (1...8).map { "Sitemap: https://example.com/sitemap-\($0).xml" }.joined(separator: "\n")
        let robots = "Sitemap: https://other.com/sitemap.xml\n" + extra
        let candidates = SitemapLocator.candidates(origin: origin, robotsText: robots)
        XCTAssertEqual(candidates.count, SitemapLocator.maximumCandidates)
        XCTAssertFalse(candidates.contains { $0.host == "other.com" })
        XCTAssertEqual(
            SitemapLocator.candidates(origin: origin, robotsText: nil).map(\.lastPathComponent),
            ["sitemap.xml", "sitemap_index.xml", "sitemap-index.xml", "sitemap.txt"]
        )
    }

    func testPlainTextSitemap() {
        let text = """
        # hidden sitemap
        https://example.com/a
        https://example.com/a
        https://example.com/b?x=1&y=2

        not a url
        https://example.com/c
        """
        let expected = ["https://example.com/a", "https://example.com/b?x=1&y=2", "https://example.com/c"]
        XCTAssertEqual(SitemapParser.parseTextList(text), expected)
        XCTAssertEqual(SitemapParser.parseAny(text).urls, expected)
        XCTAssertEqual(
            SitemapParser.parseAny("<urlset><url><loc>https://example.com/x</loc></url></urlset>").urls,
            ["https://example.com/x"]
        )
    }
}

final class ScriptLinkExtractorTests: XCTestCase {
    func testQuotedPathsAndFullURLs() {
        let js = """
        const routes = ["/about", '/contact', "/blog/post?ref=nav"];
        const home = "https://example.com/news";
        const other = 'https://other.com/page';
        """
        XCTAssertEqual(ScriptLinkExtractor.links(in: js), [
            "/about",
            "/contact",
            "/blog/post?ref=nav",
            "https://example.com/news",
            "https://other.com/page"
        ])
    }

    func testEscapedSlashesAndTemplates() {
        let js = #"const a = "\/docs\/start"; const b = "\u002fhelp\u002fcenter"; const c = "/item/${id}"; const d = "not a path"; const e = `\/faq`;"#
        XCTAssertEqual(ScriptLinkExtractor.links(in: js), ["/docs/start", "/help/center", "/faq"])
    }

    func testSourceMapReadsSourcesContent() throws {
        let map: [String: Any] = [
            "version": 3,
            "sources": ["app.js"],
            "sourcesContent": ["const a = \"/second\";\nfetch(\"/hidden/page\");"]
        ]
        let data = try JSONSerialization.data(withJSONObject: map)
        XCTAssertEqual(ScriptLinkExtractor.links(inSourceMap: data), ["/second", "/hidden/page"])
    }

    func testSourceMappingURLComments() {
        let js = """
        console.log(1);
        //# sourceMappingURL=app.js.map
        /*# sourceMappingURL=maps/other.map */
        //# sourceMappingURL=data:application/json;base64,AAA
        """
        XCTAssertEqual(ScriptLinkExtractor.sourceMapLinks(in: js), ["app.js.map", "maps/other.map"])
    }

    func testHTMLScriptSources() {
        let html = """
        <html><head><base href="https://example.com/app/"><script src="main.js"></script><script src="/static/vendor.js"></script><script>var x = "<a href='/no'>";</script></head><body><a href="/page">Page</a></body></html>
        """
        let parsed = HTMLTextExtractor.parse(html)
        XCTAssertEqual(parsed.rawScripts, ["https://example.com/app/main.js", "https://example.com/static/vendor.js"])
        XCTAssertEqual(parsed.rawLinks, ["https://example.com/page"])
    }
}
