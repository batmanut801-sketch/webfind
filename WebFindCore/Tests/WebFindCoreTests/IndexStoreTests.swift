import XCTest
@testable import WebFindCore

final class IndexStoreTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        tempDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("webfind-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
    }

    /// End-to-end dry run of the FTS index with fake pages: add pages, search
    /// one word, a prefix, two words, check snippets, replace a page, check the
    /// 200 result cap, remove a page and clear the index.
    func testEndToEndDryRunWithFakePages() throws {
        let store = try IndexStore(path: tempDir.appendingPathComponent("index.sqlite").path)
        XCTAssertEqual(store.pageCount(), 0)

        let pages: [IndexedPage] = [
            IndexedPage(
                url: "https://example.com/quantum",
                site: "example.com",
                title: "Quantum computing explained",
                metaDescription: "Qubits for beginners",
                text: "Quantum computers use qubits. A qubit can be zero and one at the same time. Quantum gates change qubits.",
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)
            ),
            IndexedPage(
                url: "https://example.com/gardening",
                site: "example.com",
                title: "Tomato gardening guide",
                metaDescription: "Grow tomatoes",
                text: "Plant tomatoes in spring. Water the garden every morning. Tomatoes need sun.",
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_100)
            ),
            IndexedPage(
                url: "https://news.example.org/space",
                site: "news.example.org",
                title: "Space telescopes",
                metaDescription: "New telescope",
                text: "A quantum sensor on a space telescope finds faint galaxies. The telescope orbits Earth.",
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_200)
            ),
            IndexedPage(
                url: "https://news.example.org/coffee",
                site: "news.example.org",
                title: "Coffee",
                metaDescription: "",
                text: "Espresso, filter coffee and cold brew. Nothing about physics here.",
                fetchedAt: Date(timeIntervalSince1970: 1_700_000_300)
            )
        ]
        for page in pages {
            try store.upsert(page)
        }
        XCTAssertEqual(store.pageCount(), 4)

        // One word. Two fake pages contain "quantum".
        let quantum = store.search("quantum")
        XCTAssertEqual(quantum.count, 2)
        XCTAssertEqual(quantum.first?.url, "https://example.com/quantum")
        XCTAssertEqual(quantum.first?.title, "Quantum computing explained")
        XCTAssertEqual(quantum.first?.site, "example.com")
        XCTAssertEqual(quantum.first?.metaDescription, "Qubits for beginners")
        XCTAssertEqual(quantum.first?.fetchedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertTrue(quantum.allSatisfy { $0.snippet.contains("[[") && $0.snippet.contains("]]") }, "Each snippet marks the matched word")
        XCTAssertTrue(quantum.first?.snippet.contains("[[Quantum]]") == true)

        // Prefix match and case-insensitive match.
        XCTAssertEqual(store.search("qub").count, 1)
        XCTAssertEqual(store.search("TOMATO").count, 1)
        XCTAssertEqual(store.search("telescope").first?.url, "https://news.example.org/space")

        // More than one word: every word must be on the same page.
        let both = store.search("quantum telescope")
        XCTAssertEqual(both.count, 1)
        XCTAssertEqual(both.first?.url, "https://news.example.org/space")

        // No match and empty input.
        XCTAssertTrue(store.search("dinosaurs").isEmpty)
        XCTAssertTrue(store.search("   ").isEmpty)
        XCTAssertTrue(store.search("?!,.").isEmpty)

        // Special FTS characters do not break the query.
        XCTAssertEqual(store.search("quantum AND OR (").count, 0)
        XCTAssertEqual(store.search("\"quantum\" (computers) * -qubit").count, 1)

        // Contains.
        XCTAssertTrue(store.contains(url: "https://example.com/quantum"))
        XCTAssertFalse(store.contains(url: "https://example.com/missing"))

        // Refresh: the same URL replaces the page and the FTS index follows.
        var updated = pages[1]
        updated.title = "Orchid gardening guide"
        updated.metaDescription = "Grow orchids"
        updated.text = "Plant orchids in shade. Water orchids weekly."
        try store.upsert(updated)
        XCTAssertEqual(store.pageCount(), 4, "An upsert of an existing URL must not add a page")
        XCTAssertTrue(store.search("tomato").isEmpty, "Old text must not stay in the index")
        XCTAssertEqual(store.search("orchid").count, 1)

        // The 200 result cap.
        for i in 0..<210 {
            try store.upsert(IndexedPage(
                url: "https://bulk.example.com/page-\(i)",
                site: "bulk.example.com",
                title: "Bulk page \(i)",
                text: "A common filler word on bulk page \(i)."
            ))
        }
        XCTAssertEqual(store.pageCount(), 214)
        XCTAssertEqual(store.search("bulk").count, 200)
        XCTAssertEqual(store.search("bulk", limit: 1000).count, 200)
        XCTAssertEqual(store.search("bulk", limit: 5).count, 5)

        // Remove one page.
        try store.remove(url: "https://bulk.example.com/page-0")
        XCTAssertEqual(store.pageCount(), 213)
        XCTAssertFalse(store.contains(url: "https://bulk.example.com/page-0"))
        XCTAssertEqual(store.search("bulk").count, 200)

        // Clear everything.
        try store.clear()
        XCTAssertEqual(store.pageCount(), 0)
        XCTAssertTrue(store.search("quantum").isEmpty)
        XCTAssertTrue(store.search("bulk").isEmpty)
    }

    func testIndexSurvivesReopen() throws {
        let path = tempDir.appendingPathComponent("persist.sqlite").path
        do {
            let store = try IndexStore(path: path)
            try store.upsert(IndexedPage(
                url: "https://example.com/persist",
                site: "example.com",
                title: "Persistence test",
                text: "This page tests persistence across app launches."
            ))
            XCTAssertEqual(store.pageCount(), 1)
        }
        let reopened = try IndexStore(path: path)
        XCTAssertEqual(reopened.pageCount(), 1)
        XCTAssertEqual(reopened.search("persistence").count, 1)
    }

    func testDiacriticsAreFolded() throws {
        let store = try IndexStore(path: ":memory:")
        try store.upsert(IndexedPage(
            url: "https://example.com/cafe",
            site: "example.com",
            title: "Caf\u{00E9} guide",
            text: "A caf\u{00E9} in Z\u{00FC}rich serves cr\u{00E8}me br\u{00FB}l\u{00E9}e."
        ))
        XCTAssertEqual(store.search("cafe").count, 1)
        XCTAssertEqual(store.search("zurich").count, 1)
        XCTAssertEqual(store.search("creme brulee").count, 1)
    }

    func testSiteSummariesAndPagesBySite() throws {
        let store = try IndexStore(path: ":memory:")
        try store.upsert(IndexedPage(url: "https://example.com/b", site: "example.com", title: "B", text: "beta", fetchedAt: Date(timeIntervalSince1970: 1_700_000_000)))
        try store.upsert(IndexedPage(url: "https://example.com/a", site: "example.com", title: "A", text: "alpha", fetchedAt: Date(timeIntervalSince1970: 1_700_000_500)))
        try store.upsert(IndexedPage(url: "https://news.example.org/space", site: "news.example.org", title: "Space", text: "gamma", fetchedAt: Date(timeIntervalSince1970: 1_700_000_900)))

        // The site with more pages comes first; newest fetch time is kept.
        let sites = store.siteSummaries()
        XCTAssertEqual(sites.map(\.site), ["example.com", "news.example.org"])
        XCTAssertEqual(sites.first?.pageCount, 2)
        XCTAssertEqual(sites.first?.lastFetchedAt, Date(timeIntervalSince1970: 1_700_000_500))
        XCTAssertEqual(sites.last?.pageCount, 1)

        // Pages of one site are sorted by URL and do not include other sites.
        let pages = store.pages(inSite: "example.com")
        XCTAssertEqual(pages.map(\.url), ["https://example.com/a", "https://example.com/b"])
        XCTAssertEqual(pages.first?.displayTitle, "A")
        XCTAssertTrue(pages.allSatisfy { $0.site == "example.com" })

        // An empty title shows the URL.
        try store.upsert(IndexedPage(url: "https://example.com/untitled", site: "example.com", title: "", text: "delta"))
        let untitled = store.pages(inSite: "example.com").first { $0.url.hasSuffix("/untitled") }
        XCTAssertEqual(untitled?.displayTitle, "https://example.com/untitled")
    }

    func testRemoveSiteAndSinglePageKeepSearchInSync() throws {
        let store = try IndexStore(path: ":memory:")
        try store.upsert(IndexedPage(url: "https://example.com/a", site: "example.com", title: "Alpha page", text: "alpha words here"))
        try store.upsert(IndexedPage(url: "https://example.com/b", site: "example.com", title: "Beta page", text: "beta words here"))
        try store.upsert(IndexedPage(url: "https://other.example.org/c", site: "other.example.org", title: "Other page", text: "gamma words here"))

        // Delete one page.
        try store.remove(url: "https://example.com/a")
        XCTAssertEqual(store.pageCount(), 2)
        XCTAssertTrue(store.search("alpha").isEmpty)
        XCTAssertEqual(store.search("beta").count, 1)
        XCTAssertEqual(store.pages(inSite: "example.com").map(\.url), ["https://example.com/b"])

        // Delete the rest of the site.
        let removed = try store.removeAll(inSite: "example.com")
        XCTAssertEqual(removed, 1)
        XCTAssertEqual(store.pageCount(), 1)
        XCTAssertTrue(store.search("beta").isEmpty)
        XCTAssertTrue(store.pages(inSite: "example.com").isEmpty)
        XCTAssertEqual(store.search("gamma").count, 1, "Other sites must stay in the index")
        XCTAssertEqual(store.siteSummaries().map(\.site), ["other.example.org"])

        // Deleting a site that is not in the index removes nothing.
        XCTAssertEqual(try store.removeAll(inSite: "missing.example.com"), 0)
        XCTAssertEqual(store.pageCount(), 1)
    }

    func testSearchTokens() {
        XCTAssertEqual(SearchQuery.tokens(from: "  Hello, WORLD!! hello 42 "), ["hello", "world", "42"])
        XCTAssertEqual(SearchQuery.tokens(from: "caf\u{00E9} na\u{00EF}ve"), ["caf\u{00E9}", "na\u{00EF}ve"])
        XCTAssertEqual(SearchQuery.ftsExpression(for: "two words"), "\"two\"* AND \"words\"*")
        XCTAssertNil(SearchQuery.ftsExpression(for: "?! ,,"))
        XCTAssertEqual(SearchQuery.tokens(from: (1...20).map { "w\($0)" }.joined(separator: " ")).count, 12)
    }
}
