import Foundation
import WebFindCore

/// Result of a small foreground request (robots.txt, sitemap.xml, child sitemaps).
enum DirectFetchResult {
    case success(data: Data, finalURL: URL, mimeType: String, charset: String?)
    case httpError(status: Int, mimeType: String)
    /// DoH gave no address, or the response is not usable.
    case skipped(reason: String)
    /// The lookup or the connection failed.
    case failed(reason: String)
}

/// Small retry rules for busy sites: HTTP 429 (too many requests) and
/// HTTP 503 (service unavailable). The site is tried again after a short wait.
enum RetryPolicy {
    static let maximumRetries = 2
    static let defaultDelays: [TimeInterval] = [2, 6]
    static let maximumDelay: TimeInterval = 30

    static func isRetryable(status: Int) -> Bool {
        status == 429 || status == 503
    }

    /// Wait before the next try. Uses the Retry-After header when the server
    /// sends a number of seconds, else a small backoff: 2 s, then 6 s.
    /// The wait is always kept between 1 and 30 seconds.
    static func delay(forRetry retry: Int, response: HTTPURLResponse?) -> TimeInterval {
        if let text = response?.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespaces),
           let seconds = TimeInterval(text) {
            return min(max(seconds, 1), maximumDelay)
        }
        let index = min(max(retry, 1), defaultDelays.count) - 1
        return defaultDelays[index]
    }
}

/// A small foreground fetcher for robots.txt and sitemap files. It uses the
/// same user-agent provider and the same DoH resolver as the page crawler.
enum DirectFetcher {
    static let maximumBytes = 2_000_000

    /// Fetches a small file. HTTP 429 and 503 are tried again up to two times
    /// after a short wait. `onRetry` gets a short message for the crawl log.
    static func fetch(
        url: URL,
        userAgent: String,
        settings: CrawlSettings,
        resolver: DoHResolver,
        retryLabel: String? = nil,
        onRetry: ((String) -> Void)? = nil
    ) async -> DirectFetchResult {
        guard let host = url.host, !host.isEmpty else {
            return .failed(reason: "URL has no host")
        }
        if settings.dohEnabled {
            let status = await resolver.resolve(host: host, userAgent: userAgent)
            if Task.isCancelled { return .failed(reason: "Cancelled") }
            switch status {
            case .resolved:
                break
            case .blocked(let reason):
                return .skipped(reason: "DoH gave no address (\(reason))")
            case .failed(let reason):
                return .failed(reason: "DoH lookup failed (\(reason))")
            }
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.1", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        var retries = 0
        while true {
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    return .failed(reason: "No HTTP response")
                }
                let mime = (http.mimeType ?? "").lowercased()
                if !(200..<300).contains(http.statusCode) {
                    if RetryPolicy.isRetryable(status: http.statusCode), retries < RetryPolicy.maximumRetries {
                        retries += 1
                        let wait = RetryPolicy.delay(forRetry: retries, response: http)
                        onRetry?("\(retryLabel ?? "request"): HTTP \(http.statusCode), trying again in \(Int(wait)) s (retry \(retries) of \(RetryPolicy.maximumRetries))")
                        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                        if Task.isCancelled { return .failed(reason: "Cancelled") }
                        continue
                    }
                    return .httpError(status: http.statusCode, mimeType: mime)
                }
                if data.count > maximumBytes {
                    return .skipped(reason: "Response is too large (\(data.count / 1024) KB)")
                }
                return .success(data: data, finalURL: http.url ?? url, mimeType: mime, charset: http.textEncodingName)
            } catch {
                return .failed(reason: error.localizedDescription)
            }
        }
    }
}
