import XCTest
@testable import WebFindCore

final class SitemapAndSeedTests: XCTestCase {
    func testSitemapURLSet() {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
          <url><loc>https://example.com/</loc></url>
          <url><loc>https://example.com/a?x=1&amp;y=2</loc><lastmod>2026-01-01</lastmod></url>
          <url><loc>
            https://example.com/b
          </loc></url>
        </urlset>
        """
        let parsed = SitemapParser.parse(xml)
        XCTAssertEqual(parsed.urls, ["https://example.com/", "https://example.com/a?x=1&y=2", "https://example.com/b"])
        XCTAssertTrue(parsed.sitemaps.isEmpty)
    }

    func testSitemapIndex() {
        let xml = """
        <sitemapindex xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
          <sitemap><loc>https://example.com/sitemap-1.xml</loc></sitemap>
          <sitemap><loc>https://example.com/sitemap-2.xml</loc></sitemap>
        </sitemapindex>
        """
        let parsed = SitemapParser.parse(xml)
        XCTAssertTrue(parsed.urls.isEmpty)
        XCTAssertEqual(parsed.sitemaps, ["https://example.com/sitemap-1.xml", "https://example.com/sitemap-2.xml"])
    }

    func testSitemapIgnoresLocationElementsWithLongerNames() {
        let xml = "<urlset><location>nope</location><url><loc>https://example.com/ok</loc></url></urlset>"
        XCTAssertEqual(SitemapParser.parse(xml).urls, ["https://example.com/ok"])
    }

    func testSitemapGarbageGivesNoURLs() {
        XCTAssertEqual(SitemapParser.parse("<html><body>Not a sitemap</body></html>").urls, [])
        XCTAssertEqual(SitemapParser.parse("").urls, [])
    }

    func testSeedNormalization() {
        XCTAssertEqual(SeedParser.normalize("Example.com")?.url, "https://example.com")
        XCTAssertEqual(SeedParser.normalize("  https://www.example.com/some/page?x=1#top  ")?.url, "https://www.example.com")
        XCTAssertEqual(SeedParser.normalize("http://example.com:8080/x")?.url, "http://example.com:8080")
        XCTAssertEqual(SeedParser.normalize("example.com/path")?.url, "https://example.com")
        XCTAssertEqual(SeedParser.normalize("Example.com")?.isStarter, false)

        XCTAssertNil(SeedParser.normalize(""))
        XCTAssertNil(SeedParser.normalize("   "))
        XCTAssertNil(SeedParser.normalize("not a domain"))
        XCTAssertNil(SeedParser.normalize("localhost"))
        XCTAssertNil(SeedParser.normalize("ftp://example.com"))
        XCTAssertNil(SeedParser.normalize("https://"))
        XCTAssertNil(SeedParser.normalize("example..com"))
    }

    func testSeedTextFile() {
        let text = """
        # My seeds
        example.com

        https://www.example.org/news
        example.com
        not a domain
        news.ycombinator.com
        """
        let seeds = SeedParser.parseTextFile(text)
        XCTAssertEqual(seeds.map(\.url), ["https://example.com", "https://www.example.org", "https://news.ycombinator.com"])
    }

    func testStarterListHasFiftyUniqueSites() {
        let starters = StarterSeeds.make()
        XCTAssertEqual(starters.count, 50)
        XCTAssertEqual(Set(starters.map(\.url)).count, 50)
        XCTAssertTrue(starters.allSatisfy(\.isStarter))
        XCTAssertTrue(starters.allSatisfy { $0.url.hasPrefix("https://") })
        XCTAssertTrue(starters.contains { $0.displayName == "wikipedia.org" })
    }
}

final class UserAgentsTests: XCTestCase {
    func testPresets() {
        let presets = UserAgentPreset.allCases.filter { $0 != .custom }
        XCTAssertEqual(presets.count, 4)
        for preset in presets {
            XCTAssertFalse(preset.userAgent.isEmpty)
            XCTAssertFalse(preset.displayName.isEmpty)
        }
        XCTAssertTrue(UserAgentPreset.googlebot.userAgent.contains("Googlebot"))
        XCTAssertTrue(UserAgentPreset.bingbot.userAgent.contains("bingbot"))
        XCTAssertTrue(UserAgentPreset.chromeIPhone.userAgent.contains("iPhone"))
        XCTAssertTrue(UserAgentPreset.chromeIPhone.userAgent.contains("CriOS"))
        XCTAssertTrue(UserAgentPreset.webfind.userAgent.contains("WebFindBot"))
        XCTAssertEqual(Set(presets.map(\.userAgent)).count, 4)
    }

    func testSingleModeUsesPresetAndCustom() {
        var settings = CrawlSettings()
        settings.userAgentMode = .single
        settings.selectedPreset = .googlebot
        XCTAssertEqual(UserAgentProvider(settings: settings).next(), UserAgentPreset.googlebot.userAgent)

        settings.selectedPreset = .custom
        settings.customUserAgent = "  MyFinder/3.1 (+https://example.com/bot)  "
        let provider = UserAgentProvider(settings: settings)
        XCTAssertEqual(provider.next(), "MyFinder/3.1 (+https://example.com/bot)")
        XCTAssertEqual(provider.next(), "MyFinder/3.1 (+https://example.com/bot)")

        // An empty custom field falls back to the WebFind crawler user agent.
        settings.customUserAgent = "   "
        XCTAssertEqual(UserAgentProvider(settings: settings).next(), UserAgentPreset.webfind.userAgent)
    }

    func testRotationModeUsesOneEntryPerRequestAndCycles() {
        var settings = CrawlSettings()
        settings.userAgentMode = .rotate
        settings.rotationList = ["UA-A", "UA-B", "UA-C"]
        let provider = UserAgentProvider(settings: settings)
        let got = (0..<7).map { _ in provider.next() }
        XCTAssertEqual(got, ["UA-A", "UA-B", "UA-C", "UA-A", "UA-B", "UA-C", "UA-A"])
    }

    func testSettingsAreClampedAndCleaned() {
        var settings = CrawlSettings()
        // The page cap has no upper limit. 5000 is kept as typed.
        XCTAssertEqual(settings.pageCap, 200)
        XCTAssertEqual(CrawlSettings.defaultPageCap, 200)
        settings.pageCap = 5000
        settings.guessCandidateLimit = 9999
        settings.customTLDs = [".AI", "ai", "com", "bad tld", "-x", "co.uk"]
        settings.maxDepth = 99
        settings.delaySeconds = -3
        settings.allowedDomains = ["https://www.Example.com/x", "example.com"]
        settings.blockedDomains = ["Ads.Example.com"]
        settings.dohEndpoint = "  "
        settings.rotationList = []
        let normalized = settings.normalized()
        XCTAssertEqual(normalized.pageCap, 5000)
        XCTAssertEqual(normalized.guessCandidateLimit, 2000)
        XCTAssertEqual(normalized.customTLDs, ["ai", "co.uk"])
        XCTAssertEqual(normalized.maxDepth, 5)
        XCTAssertEqual(normalized.delaySeconds, 0)
        XCTAssertEqual(normalized.allowedDomains, ["example.com"])
        XCTAssertEqual(normalized.blockedDomains, ["ads.example.com"])
        XCTAssertEqual(normalized.dohEndpoint, CrawlSettings.defaultDoHEndpoint)
        XCTAssertEqual(normalized.rotationList.count, 4)

        // Very big values are kept too, up to the Int limit.
        settings.pageCap = 1_000_000
        XCTAssertEqual(settings.normalized().pageCap, 1_000_000)

        // The floor is 1.
        settings.pageCap = 0
        XCTAssertEqual(settings.normalized().pageCap, 1)
        settings.pageCap = -10
        XCTAssertEqual(settings.normalized().pageCap, 1)
        settings.guessCandidateLimit = 0
        XCTAssertEqual(settings.normalized().guessCandidateLimit, 1)

        settings.pageCap = 5000
        settings.guessCandidateLimit = 200
        settings.maxDepth = 3
        settings.delaySeconds = 0.6
        let topUp = CrawlSettings().topUp(base: settings)
        XCTAssertEqual(topUp.pageCap, 12)
        XCTAssertEqual(topUp.maxDepth, 1)
        XCTAssertEqual(topUp.delaySeconds, 0.2)
        XCTAssertTrue(topUp.refreshExisting)
    }

    func testOldSettingsWithoutGuessLimitStillDecode() throws {
        let oldJSON = """
        {"pageCap":5000,"maxDepth":2,"delaySeconds":1,"userAgentMode":"single","selectedPreset":"webfind","customUserAgent":"","rotationList":["UA"],"dohEnabled":true,"dohEndpoint":"https://dns.adguard-dns.com/dns-query","allowedDomains":[],"blockedDomains":[],"refreshExisting":false}
        """
        let decoded = try JSONDecoder().decode(CrawlSettings.self, from: Data(oldJSON.utf8))
        XCTAssertEqual(decoded.pageCap, 5000)
        XCTAssertEqual(decoded.guessCandidateLimit, 200)
        XCTAssertEqual(decoded.customTLDs, [])
        XCTAssertEqual(decoded.rotationList, ["UA"])
        // The old AdGuard JSON path (`/dns-query`) now gives HTTP 400 and is moved to `/resolve`.
        XCTAssertEqual(decoded.dohEndpoint, "https://dns.adguard-dns.com/dns-query")
        XCTAssertEqual(decoded.normalized().dohEndpoint, CrawlSettings.defaultDoHEndpoint)
        XCTAssertEqual(CrawlSettings.defaultDoHEndpoint, "https://dns.adguard-dns.com/resolve")
    }

    func testLegacyAdGuardEndpointsAreMigrated() {
        XCTAssertEqual(
            CrawlSettings.migratedDoHEndpoint("https://dns.adguard-dns.com/dns-query"),
            "https://dns.adguard-dns.com/resolve"
        )
        XCTAssertEqual(
            CrawlSettings.migratedDoHEndpoint("https://dns.adguard.com/dns-query/"),
            "https://dns.adguard-dns.com/resolve"
        )
        // Other endpoints are kept as typed.
        XCTAssertEqual(
            CrawlSettings.migratedDoHEndpoint("https://dns.example.com/dns-query"),
            "https://dns.example.com/dns-query"
        )
        XCTAssertEqual(
            CrawlSettings.migratedDoHEndpoint("https://dns.adguard-dns.com/resolve"),
            "https://dns.adguard-dns.com/resolve"
        )
    }

    func testSettingsRoundTripThroughJSON() throws {
        var settings = CrawlSettings()
        settings.pageCap = 5000
        settings.guessCandidateLimit = 350
        settings.customTLDs = ["ai", "co.uk"]
        settings.maxDepth = 3
        settings.delaySeconds = 0.6
        settings.userAgentMode = .rotate
        settings.rotationList = ["One/1.0", "Two/2.0"]
        settings.dohEnabled = false
        settings.allowedDomains = ["example.com"]
        settings.blockedDomains = ["ads.example.com"]
        settings.refreshExisting = true

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(CrawlSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }
}
