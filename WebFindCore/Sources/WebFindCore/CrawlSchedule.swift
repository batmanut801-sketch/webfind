import Foundation

/// Small schedule rules for one crawl. They keep the crawl fair across seeds.
public enum CrawlSchedule {
    /// How many pages each seed may start in the first round of a crawl, so a
    /// few sites do not take the whole page cap. The share is rounded up.
    /// Pages that a site does not use go to the other sites with links left.
    public static func fairShare(pageCap: Int, siteCount: Int) -> Int {
        guard pageCap > 0, siteCount > 0 else { return 0 }
        return max(1, (pageCap + siteCount - 1) / siteCount)
    }
}
