import XCTest
@testable import WebFindCore

final class CrawlScheduleTests: XCTestCase {
    func testFairShareSplitsThePageCapAcrossSeeds() {
        // 200 pages over 50 seeds: 4 pages each.
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 200, siteCount: 50), 4)
        // 200 pages over 3 seeds: 67 each (rounded up), and the cap still stops the crawl.
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 200, siteCount: 3), 67)
        // 10 pages over 4 seeds: 3 each, rounded up.
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 10, siteCount: 4), 3)
        // One seed gets the whole cap, and the share is never zero.
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 200, siteCount: 1), 200)
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 1, siteCount: 50), 1)
    }

    func testFairShareWithBadInput() {
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 0, siteCount: 50), 0)
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: 200, siteCount: 0), 0)
        XCTAssertEqual(CrawlSchedule.fairShare(pageCap: -5, siteCount: -1), 0)
    }
}
