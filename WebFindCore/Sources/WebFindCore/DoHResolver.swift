import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Result of a DNS over HTTPS lookup.
public enum DoHStatus: Equatable, Sendable {
    /// The host has at least one IP address.
    case resolved([String])
    /// The DoH server gave no address (blocked by the DNS filter or NXDOMAIN).
    case blocked(String)
    /// The lookup itself did not work (network error, bad response, HTTP error).
    case failed(String)
}

/// The parts of an AdGuard DNS JSON response that WebFind uses.
public struct DoHResponse: Equatable, Sendable {
    public let status: Int
    public let addresses: [String]
    public let minTTL: Int

    public init(status: Int, addresses: [String], minTTL: Int) {
        self.status = status
        self.addresses = addresses
        self.minTTL = minTTL
    }
}

public enum DoHParseError: Error, LocalizedError, Equatable {
    case invalidJSON
    case notAnObject

    public var errorDescription: String? {
        switch self {
        case .invalidJSON: return "DoH response is not valid JSON"
        case .notAnObject: return "DoH response has an unexpected shape"
        }
    }
}

/// Parses the JSON answer of the AdGuard DoH API:
/// `{"Status":0,"Answer":[{"name":"example.com.","type":1,"TTL":60,"data":"93.184.216.34"}]}`
public enum DoHResponseParser {
    public static func parse(data: Data, host: String? = nil) throws -> DoHResponse {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw DoHParseError.invalidJSON
        }
        guard let root = object as? [String: Any] else { throw DoHParseError.notAnObject }
        let status = (root["Status"] as? Int) ?? -1
        var addresses: [String] = []
        var minTTL: Int?
        if let answers = root["Answer"] as? [[String: Any]] {
            for answer in answers {
                let type = (answer["type"] as? Int) ?? -1
                guard type == 1 || type == 28 else { continue } // A or AAAA
                guard let raw = answer["data"] as? String else { continue }
                let ip = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                // AdGuard returns 0.0.0.0 or :: for blocked hosts.
                if ip == "0.0.0.0" || ip == "::" || ip == "::0" { continue }
                guard isValidIP(ip) else { continue }
                if !addresses.contains(ip) { addresses.append(ip) }
                if let ttl = answer["TTL"] as? Int {
                    minTTL = min(minTTL ?? ttl, ttl)
                }
            }
        }
        return DoHResponse(status: status, addresses: addresses, minTTL: minTTL ?? 60)
    }

    public static func isValidIP(_ s: String) -> Bool {
        var v4 = in_addr()
        if inet_pton(AF_INET, s, &v4) == 1 { return true }
        var v6 = in6_addr()
        return inet_pton(AF_INET6, s, &v6) == 1
    }
}

public typealias DoHTransport = (URLRequest) async throws -> (Data, URLResponse)

/// Resolves host names with a DNS over HTTPS JSON API (AdGuard by default)
/// and keeps answers in memory for their TTL. WebFind asks this resolver
/// before each fetch. The phone's system DNS settings are not changed.
public final class DoHResolver {
    public static let defaultEndpoint = CrawlSettings.defaultDoHEndpoint

    public let endpoint: URL
    public var isEnabled: Bool
    private let session: URLSession
    private let transport: DoHTransport?
    private let now: () -> Date
    private var cache: [String: CacheEntry] = [:]
    private let lock = NSLock()

    private struct CacheEntry {
        let addresses: [String]
        let expiresAt: Date
    }

    public init(
        endpoint: String = DoHResolver.defaultEndpoint,
        isEnabled: Bool = true,
        session: URLSession = .shared,
        now: @escaping () -> Date = Date.init,
        transport: DoHTransport? = nil
    ) {
        self.endpoint = URL(string: endpoint) ?? URL(string: DoHResolver.defaultEndpoint)!
        self.isEnabled = isEnabled
        self.session = session
        self.now = now
        self.transport = transport
    }

    public var cacheCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return cache.count
    }

    public func clearCache() {
        lock.lock()
        cache.removeAll()
        lock.unlock()
    }

    public static func normalizeHost(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        return h
    }

    /// Resolves a host name. Returns `.resolved` with one or more IP addresses,
    /// `.blocked` when the DoH server gives no usable address, or `.failed`
    /// when the lookup could not be done.
    public func resolve(host: String, userAgent: String = UserAgentPreset.webfind.userAgent, forceRefresh: Bool = false) async -> DoHStatus {
        let key = DoHResolver.normalizeHost(host)
        if key.isEmpty { return .failed("empty host name") }
        if DoHResponseParser.isValidIP(key) { return .resolved([key]) }
        if !forceRefresh, let cached = cachedAddresses(for: key) {
            return .resolved(cached)
        }

        let first = await query(host: key, type: "A", userAgent: userAgent)
        switch first {
        case .failure(let error):
            return .failed(error.message)
        case .success(let response):
            if response.status == 0 {
                if !response.addresses.isEmpty {
                    store(key: key, addresses: response.addresses, ttl: response.minTTL)
                    return .resolved(response.addresses)
                }
                // No A record. Try AAAA before we call the host blocked.
                let second = await query(host: key, type: "AAAA", userAgent: userAgent)
                switch second {
                case .failure(let error):
                    return .failed(error.message)
                case .success(let response6):
                    if response6.status == 0 && !response6.addresses.isEmpty {
                        store(key: key, addresses: response6.addresses, ttl: response6.minTTL)
                        return .resolved(response6.addresses)
                    }
                    if response6.status == 0 {
                        return .blocked("no address (blocked or not found)")
                    }
                    return .blocked("DNS status \(response6.status) (blocked or not found)")
                }
            }
            if response.status == 3 {
                return .blocked("host not found (NXDOMAIN)")
            }
            return .blocked("DNS status \(response.status)")
        }
    }

    /// A failure before any DNS answer means the lookup failed, not that the host is blocked.
    private struct QueryError: Error {
        let message: String
    }

    private func query(host: String, type: String, userAgent: String) async -> Result<DoHResponse, QueryError> {
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            return .failure(QueryError(message: "bad DoH endpoint"))
        }
        var items = components.queryItems ?? []
        items.append(URLQueryItem(name: "name", value: host))
        items.append(URLQueryItem(name: "type", value: type))
        components.queryItems = items
        guard let url = components.url else { return .failure(QueryError(message: "bad DoH URL")) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/dns-json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        do {
            let data: Data
            let response: URLResponse
            if let transport {
                (data, response) = try await transport(request)
            } else {
                (data, response) = try await session.data(for: request)
            }
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                // Show a short part of the server's text when it gives one.
                let rawBody = String(data: data, encoding: .utf8) ?? ""
                let body = rawBody
                    .split(whereSeparator: { $0.isWhitespace || $0.isNewline })
                    .joined(separator: " ")
                let shortBody = body.count > 120 ? String(body.prefix(120)) + "…" : body
                let message = shortBody.isEmpty
                    ? "DoH HTTP \(http.statusCode)"
                    : "DoH HTTP \(http.statusCode): \(shortBody)"
                return .failure(QueryError(message: message))
            }
            let parsed = try DoHResponseParser.parse(data: data, host: host)
            return .success(parsed)
        } catch let error as DoHParseError {
            return .failure(QueryError(message: error.localizedDescription))
        } catch {
            return .failure(QueryError(message: error.localizedDescription))
        }
    }

    private func cachedAddresses(for key: String) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = cache[key] else { return nil }
        if entry.expiresAt <= now() {
            cache.removeValue(forKey: key)
            return nil
        }
        return entry.addresses
    }

    private func store(key: String, addresses: [String], ttl: Int) {
        let clamped = min(3600, max(30, ttl))
        lock.lock()
        cache[key] = CacheEntry(addresses: addresses, expiresAt: now().addingTimeInterval(TimeInterval(clamped)))
        lock.unlock()
    }
}
