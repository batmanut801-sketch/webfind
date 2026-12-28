import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import WebFindCore

private final class Counter {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class TestClock {
    private let lock = NSLock()
    private var current: Date

    init(now: Date) {
        self.current = now
    }

    var now: Date {
        get {
            lock.lock()
            defer { lock.unlock() }
            return current
        }
        set {
            lock.lock()
            current = newValue
            lock.unlock()
        }
    }
}

private final class RequestLog {
    private let lock = NSLock()
    private var items: [URLRequest] = []

    func append(_ request: URLRequest) {
        lock.lock()
        items.append(request)
        lock.unlock()
    }

    var all: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return items
    }
}

private func jsonResponse(_ json: String, for request: URLRequest, status: Int = 200) -> (Data, URLResponse) {
    let url = request.url ?? URL(string: "https://dns.adguard-dns.com/resolve")!
    let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/dns-json"])!
    return (Data(json.utf8), response)
}

final class DoHResolverTests: XCTestCase {
    private let aAndAaaaJSON = """
    {"Status":0,"TC":false,"RD":true,"RA":true,"AD":false,"CD":false,\
    "Question":[{"name":"example.com.","type":1}],\
    "Answer":[{"name":"example.com.","type":1,"TTL":300,"data":"93.184.216.34"},\
    {"name":"example.com.","type":28,"TTL":120,"data":"2606:2800:220:1:248:1893:25c8:1946"}]}
    """

    // MARK: - Parsing

    func testParsesAddressesAndSmallestTTL() throws {
        let response = try DoHResponseParser.parse(data: Data(aAndAaaaJSON.utf8))
        XCTAssertEqual(response.status, 0)
        XCTAssertEqual(response.addresses, ["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"])
        XCTAssertEqual(response.minTTL, 120)
    }

    func testBlockedZeroAddressIsNotAnAnswer() throws {
        let json = #"{"Status":0,"Answer":[{"name":"ads.example.com.","type":1,"TTL":10,"data":"0.0.0.0"},{"name":"ads.example.com.","type":28,"TTL":10,"data":"::"}]}"#
        let response = try DoHResponseParser.parse(data: Data(json.utf8))
        XCTAssertEqual(response.status, 0)
        XCTAssertTrue(response.addresses.isEmpty)
    }

    func testOnlyAddressRecordsAreUsed() throws {
        let json = #"{"Status":0,"Answer":[{"name":"example.com.","type":5,"TTL":300,"data":"cdn.example.net."},{"name":"example.com.","type":1,"TTL":45,"data":"192.0.2.10"}]}"#
        let response = try DoHResponseParser.parse(data: Data(json.utf8))
        XCTAssertEqual(response.addresses, ["192.0.2.10"])
        XCTAssertEqual(response.minTTL, 45)
    }

    func testNXDomainAndServFailStatuses() throws {
        let nxdomain = try DoHResponseParser.parse(data: Data(#"{"Status":3}"#.utf8))
        XCTAssertEqual(nxdomain.status, 3)
        XCTAssertTrue(nxdomain.addresses.isEmpty)

        let servfail = try DoHResponseParser.parse(data: Data(#"{"Status":2}"#.utf8))
        XCTAssertEqual(servfail.status, 2)
        XCTAssertEqual(servfail.minTTL, 60)
    }

    func testInvalidResponsesThrow() {
        XCTAssertThrowsError(try DoHResponseParser.parse(data: Data("not json".utf8))) { error in
            XCTAssertEqual(error as? DoHParseError, .invalidJSON)
        }
        XCTAssertThrowsError(try DoHResponseParser.parse(data: Data("[1,2,3]".utf8))) { error in
            XCTAssertEqual(error as? DoHParseError, .notAnObject)
        }
    }

    func testIPValidation() {
        XCTAssertTrue(DoHResponseParser.isValidIP("93.184.216.34"))
        XCTAssertTrue(DoHResponseParser.isValidIP("2606:2800:220:1:248:1893:25c8:1946"))
        XCTAssertFalse(DoHResponseParser.isValidIP("999.1.1.1"))
        XCTAssertFalse(DoHResponseParser.isValidIP("example.com"))
        XCTAssertFalse(DoHResponseParser.isValidIP(""))
    }

    // MARK: - Resolver

    func testResolveBuildsRequestAndCachesAnswer() async {
        let counter = Counter()
        let requests = RequestLog()
        let resolver = DoHResolver(
            now: { Date(timeIntervalSince1970: 10_000) },
            transport: { request in
                counter.increment()
                requests.append(request)
                return jsonResponse(self.aAndAaaaJSON, for: request)
            }
        )

        let first = await resolver.resolve(host: "Example.COM.", userAgent: "WebFindTest/1.0")
        let second = await resolver.resolve(host: "example.com", userAgent: "WebFindTest/1.0")

        XCTAssertEqual(first, .resolved(["93.184.216.34", "2606:2800:220:1:248:1893:25c8:1946"]))
        XCTAssertEqual(second, first)
        XCTAssertEqual(counter.value, 1, "The second lookup must come from the memory cache")
        XCTAssertEqual(resolver.cacheCount, 1)

        let request = requests.all.first
        XCTAssertNotNil(request)
        let url = request?.url?.absoluteString ?? ""
        XCTAssertTrue(url.hasPrefix("https://dns.adguard-dns.com/resolve?"), url)
        XCTAssertTrue(url.contains("name=example.com"), url)
        XCTAssertTrue(url.contains("type=A"), url)
        XCTAssertEqual(request?.value(forHTTPHeaderField: "Accept"), "application/dns-json")
        XCTAssertEqual(request?.value(forHTTPHeaderField: "User-Agent"), "WebFindTest/1.0")
    }

    func testResolveRefetchesAfterTTL() async {
        let counter = Counter()
        let clock = TestClock(now: Date(timeIntervalSince1970: 5_000))
        let resolver = DoHResolver(
            now: { clock.now },
            transport: { request in
                counter.increment()
                return jsonResponse(self.aAndAaaaJSON, for: request)
            }
        )

        _ = await resolver.resolve(host: "example.com")
        // The smallest TTL in the answer is 120 seconds.
        clock.now = clock.now.addingTimeInterval(121)
        _ = await resolver.resolve(host: "example.com")

        XCTAssertEqual(counter.value, 2)
    }

    func testBlockedHostWhenNoAddressComesBack() async {
        let counter = Counter()
        let resolver = DoHResolver(
            transport: { request in
                counter.increment()
                let type = request.url?.query?.contains("type=AAAA") == true ? "AAAA" : "A"
                _ = type
                return jsonResponse(#"{"Status":0,"Answer":[{"name":"ads.example.com.","type":1,"TTL":10,"data":"0.0.0.0"}]}"#, for: request)
            }
        )

        let status = await resolver.resolve(host: "ads.example.com")
        XCTAssertEqual(status, .blocked("no address (blocked or not found)"))
        // A first, then AAAA, because there was no A answer.
        XCTAssertEqual(counter.value, 2)
        XCTAssertEqual(resolver.cacheCount, 0, "A blocked host must not be cached as resolved")
    }

    func testNXDomainIsReportedAsBlocked() async {
        let resolver = DoHResolver(
            transport: { request in
                jsonResponse(#"{"Status":3}"#, for: request)
            }
        )
        let status = await resolver.resolve(host: "does-not-exist.example")
        XCTAssertEqual(status, .blocked("host not found (NXDOMAIN)"))
    }

    func testNetworkFailureIsReportedAsFailed() async {
        let resolver = DoHResolver(
            transport: { _ in
                throw URLError(.notConnectedToInternet)
            }
        )
        let status = await resolver.resolve(host: "example.com")
        guard case .failed(let message) = status else {
            return XCTFail("Expected .failed, got \(status)")
        }
        XCTAssertFalse(message.isEmpty)
    }

    func testHTTPErrorIsReportedAsFailed() async {
        let counter = Counter()
        let resolver = DoHResolver(
            transport: { request in
                counter.increment()
                return jsonResponse("server error", for: request, status: 500)
            }
        )
        let status = await resolver.resolve(host: "example.com")
        XCTAssertEqual(status, .failed("DoH HTTP 500: server error"))
        // An A lookup that fails must not be followed by an AAAA lookup.
        XCTAssertEqual(counter.value, 1)
    }

    func testHTTPErrorWithoutBodyShowsOnlyTheStatus() async {
        let resolver = DoHResolver(
            transport: { request in
                jsonResponse("", for: request, status: 400)
            }
        )
        let status = await resolver.resolve(host: "example.com")
        XCTAssertEqual(status, .failed("DoH HTTP 400"))
    }

    func testHTTPErrorBodyIsTrimmedToASingleShortLine() async {
        let resolver = DoHResolver(
            transport: { request in
                jsonResponse("no 'dns' query parameter found\n", for: request, status: 400)
            }
        )
        let status = await resolver.resolve(host: "movies.com")
        XCTAssertEqual(status, .failed("DoH HTTP 400: no 'dns' query parameter found"))
    }

    func testInvalidJSONIsReportedAsFailed() async {
        let resolver = DoHResolver(
            transport: { request in
                jsonResponse("<html>not json</html>", for: request)
            }
        )
        let status = await resolver.resolve(host: "example.com")
        guard case .failed(let message) = status else {
            return XCTFail("Expected .failed, got \(status)")
        }
        XCTAssertTrue(message.contains("JSON"))
    }

    func testIPLiteralDoesNotUseTheNetwork() async {
        let counter = Counter()
        let resolver = DoHResolver(
            transport: { request in
                counter.increment()
                return jsonResponse(self.aAndAaaaJSON, for: request)
            }
        )
        let status = await resolver.resolve(host: "192.0.2.5")
        XCTAssertEqual(status, .resolved(["192.0.2.5"]))
        XCTAssertEqual(counter.value, 0)
    }

    func testIPv6OnlyHostResolvesWithSecondQuery() async {
        let requests = RequestLog()
        let resolver = DoHResolver(
            now: { Date(timeIntervalSince1970: 20_000) },
            transport: { request in
                requests.append(request)
                let query = request.url?.query ?? ""
                if query.contains("type=AAAA") {
                    return jsonResponse(#"{"Status":0,"Answer":[{"name":"v6.example.","type":28,"TTL":90,"data":"2001:db8::1"}]}"#, for: request)
                }
                return jsonResponse(#"{"Status":0,"Answer":[]}"#, for: request)
            }
        )

        let status = await resolver.resolve(host: "v6.example")
        XCTAssertEqual(status, .resolved(["2001:db8::1"]))
        XCTAssertEqual(requests.all.count, 2)
        XCTAssertTrue(requests.all[0].url?.query?.contains("type=A") == true)
        XCTAssertTrue(requests.all[1].url?.query?.contains("type=AAAA") == true)

        // The IPv6 answer is cached too.
        let again = await resolver.resolve(host: "v6.example")
        XCTAssertEqual(again, .resolved(["2001:db8::1"]))
        XCTAssertEqual(requests.all.count, 2)
    }

    func testCustomEndpointIsUsed() async {
        let requests = RequestLog()
        let resolver = DoHResolver(
            endpoint: "https://dns.example.test/resolve",
            transport: { request in
                requests.append(request)
                return jsonResponse(self.aAndAaaaJSON, for: request)
            }
        )
        _ = await resolver.resolve(host: "example.com")
        XCTAssertTrue(requests.all.first?.url?.absoluteString.hasPrefix("https://dns.example.test/resolve?") == true)
    }

    func testEmptyHostFailsWithoutNetwork() async {
        let counter = Counter()
        let resolver = DoHResolver(
            transport: { request in
                counter.increment()
                return jsonResponse(self.aAndAaaaJSON, for: request)
            }
        )
        let status = await resolver.resolve(host: "  ")
        XCTAssertEqual(status, .failed("empty host name"))
        XCTAssertEqual(counter.value, 0)
    }
}
