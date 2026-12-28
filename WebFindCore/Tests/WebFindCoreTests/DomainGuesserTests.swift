import XCTest
@testable import WebFindCore

final class DomainGuesserTests: XCTestCase {
    func testWordsAreCleanedAndFolded() {
        XCTAssertEqual(DomainGuesser.words(from: "Utah Solar"), ["utah", "solar"])
        XCTAssertEqual(DomainGuesser.words(from: "  utah-solar, solar!  "), ["utah", "solar"])
        XCTAssertEqual(DomainGuesser.words(from: "Café crème"), ["cafe", "creme"])
        XCTAssertEqual(DomainGuesser.words(from: "solar 123 solar"), ["solar", "123"])
        XCTAssertEqual(DomainGuesser.words(from: "солнце solar"), ["solar"])
        XCTAssertEqual(DomainGuesser.words(from: ""), [])
        XCTAssertEqual(DomainGuesser.words(from: "   ...  "), [])
        let many = (1...12).map { "w\($0)" }.joined(separator: " ")
        XCTAssertEqual(DomainGuesser.words(from: many).count, DomainGuesser.maximumWords)
    }

    func testBaseNamesForTwoWords() {
        let bases = DomainGuesser.baseNames(for: ["utah", "solar"])
        XCTAssertEqual(bases, ["utahsolar", "utah-solar", "solarutah", "solar-utah", "theutahsolar", "myutahsolar"])
    }

    func testBaseNamesForOneWord() {
        XCTAssertEqual(DomainGuesser.baseNames(for: ["solar"]), ["solar", "thesolar", "mysolar"])
    }

    func testCandidatesForTwoWordsCoverAllFormsAndTLDs() {
        let candidates = DomainGuesser.candidates(forWords: "utah solar")
        XCTAssertEqual(candidates.count, 36)
        XCTAssertEqual(candidates.first?.host, "utahsolar.com")
        XCTAssertEqual(candidates.first?.url, "https://utahsolar.com")
        let hosts = Set(candidates.map(\.host))
        XCTAssertEqual(hosts.count, candidates.count)
        for expected in [
            "utahsolar.com", "utahsolar.net", "utahsolar.org", "utahsolar.io", "utahsolar.co", "utahsolar.us",
            "utah-solar.com", "solarutah.com", "solar-utah.org", "theutahsolar.net", "myutahsolar.us"
        ] {
            XCTAssertTrue(hosts.contains(expected), "Missing \(expected)")
        }
        XCTAssertTrue(candidates.allSatisfy { $0.url == "https://\($0.host)" })
        XCTAssertTrue(candidates.allSatisfy { DomainGuesser.tlds.contains(String($0.host.split(separator: ".").last!)) })
        XCTAssertTrue(candidates.allSatisfy { SeedParser.normalize($0.url)?.url == $0.url })
    }

    func testCandidatesForThreeWordsIncludeWordPairs() {
        let candidates = DomainGuesser.candidates(forWords: "utah solar power", limit: 2000)
        let hosts = Set(candidates.map(\.host))
        XCTAssertEqual(candidates.count, 18 * 6)
        for expected in ["utahsolarpower.com", "utah-solar-power.com", "power-solar-utah.net", "theutahsolarpower.org", "solarpower.com", "powerutah.co", "utahpower.us"] {
            XCTAssertTrue(hosts.contains(expected), "Missing \(expected)")
        }
        XCTAssertTrue(hosts.allSatisfy { !$0.hasPrefix("-") && !$0.hasSuffix("-") })
    }

    func testCandidateLimitIsAppliedAndClamped() {
        XCTAssertEqual(DomainGuesser.candidates(forWords: "utah solar power", limit: 5).count, 5)
        XCTAssertEqual(DomainGuesser.candidates(forWords: "utah solar power", limit: 5).first?.host, "utahsolarpower.com")
        XCTAssertEqual(DomainGuesser.candidates(forWords: "utah solar power", limit: 0).count, 1)
        XCTAssertEqual(DomainGuesser.candidates(forWords: "utah solar power", limit: -4).count, 1)
        // Three words give 108 candidates, four words give 180, five words give 276.
        XCTAssertEqual(DomainGuesser.candidates(forWords: "a b c").count, 108)
        XCTAssertEqual(DomainGuesser.candidates(forWords: "a b c d").count, 180)
        XCTAssertEqual(DomainGuesser.candidates(forWords: "a b c d e").count, 200)
        XCTAssertEqual(DomainGuesser.candidates(forWords: "a b c d e", limit: 2000).count, 276)
        XCTAssertEqual(DomainGuesser.candidates(forWords: "a b c d e", limit: 50000).count, 276)

        XCTAssertEqual(DomainGuesser.normalizedLimit(0), 1)
        XCTAssertEqual(DomainGuesser.normalizedLimit(1), 1)
        XCTAssertEqual(DomainGuesser.normalizedLimit(200), 200)
        XCTAssertEqual(DomainGuesser.normalizedLimit(5000), 2000)
        XCTAssertEqual(DomainGuesser.normalizedLimit(99999), 2000)
    }

    func testEmptyOrUselessInputGivesNoCandidates() {
        XCTAssertTrue(DomainGuesser.candidates(forWords: "").isEmpty)
        XCTAssertTrue(DomainGuesser.candidates(forWords: "   ").isEmpty)
        XCTAssertTrue(DomainGuesser.candidates(forWords: "!!!").isEmpty)
    }
}

final class ParkedPageDetectorTests: XCTestCase {
    func testParkedAndForSaleTitles() {
        for title in [
            "utahsolar.com is for sale",
            "This domain is parked",
            "Domain for sale | example.com",
            "example.com - Buy this domain",
            "Welcome to example.com - Future home of something quite cool",
            "Under Construction",
            "Welcome to nginx!",
            "Index of /",
            "example.com - Domain parking",
            "Website Coming Soon"
        ] {
            XCTAssertTrue(ParkedPageDetector.looksParked(title: title), "Should be parked: \(title)")
        }
    }

    func testRealSiteTitlesAreNotParked() {
        for title in [
            "Utah Solar Power Association",
            "Homes for sale in Utah",
            "Solar panels for sale | Utah Solar Co.",
            "Utah Solar",
            "Example Domain"
        ] {
            XCTAssertFalse(ParkedPageDetector.looksParked(title: title), "Should be real: \(title)")
        }
        XCTAssertFalse(ParkedPageDetector.looksParked(title: ""))
        XCTAssertFalse(ParkedPageDetector.looksParked(title: "   "))
    }
}
