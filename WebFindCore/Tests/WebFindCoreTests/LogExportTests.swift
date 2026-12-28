import XCTest
@testable import WebFindCore

final class LogExportTests: XCTestCase {
    private func entry(_ time: String, _ kind: String, _ site: String, _ message: String) -> LogExportEntry {
        LogExportEntry(dateText: time, kind: kind, site: site, message: message)
    }

    func testTextHeaderAndCount() {
        let entries = [
            entry("2026-12-28 01:05:47", "info", "walmart.com", "robots.txt: rules loaded"),
            entry("2026-12-28 01:05:50", "indexed", "walmart.com", "Indexed “Walmart” — https://www.walmart.com/"),
        ]
        let text = LogExporter.text(entries: entries, exportedAt: "2026-12-28 01:14:00")
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines[0], "WebFind crawl log")
        XCTAssertEqual(lines[1], "Exported: 2026-12-28 01:14:00")
        XCTAssertEqual(lines[2], "Entries: 2 (newest first)")
        XCTAssertEqual(lines[3], String(repeating: "-", count: 60))
        XCTAssertTrue(text.hasSuffix("\n"))
    }

    func testNewestEntryComesFirst() {
        let entries = [
            entry("2026-12-28 01:05:47", "info", "walmart.com", "first"),
            entry("2026-12-28 01:05:50", "warning", "amazon.com", "second"),
            entry("2026-12-28 01:05:56", "error", "amazon.com", "third"),
        ]
        let lines = LogExporter.text(entries: entries, exportedAt: "now")
            .components(separatedBy: "\n")
            .filter { $0.contains("  ") }
        XCTAssertEqual(lines.count, 3)
        XCTAssertTrue(lines[0].contains("third"))
        XCTAssertTrue(lines[1].contains("second"))
        XCTAssertTrue(lines[2].contains("first"))
    }

    func testEmptySiteAndLineBreaks() {
        let entries = [
            entry("2026-12-28 01:06:00", "done", "", "Crawl finished:\n10 pages indexed.\n\n2 failed."),
        ]
        let text = LogExporter.text(entries: entries, exportedAt: "now")
        let body = text.components(separatedBy: "\n")
            .first { $0.contains("Crawl finished") } ?? ""
        XCTAssertEqual(body, "2026-12-28 01:06:00  [done]  -  Crawl finished: 10 pages indexed. 2 failed.")
        // The entry stays on one line.
        XCTAssertEqual(text.components(separatedBy: "\n").filter { $0.contains("Crawl finished") }.count, 1)
    }

    func testEmptyLogStillGivesValidText() {
        let text = LogExporter.text(entries: [], exportedAt: "now")
        XCTAssertTrue(text.contains("Entries: 0 (newest first)"))
        XCTAssertTrue(text.hasSuffix("\n"))
    }
}
