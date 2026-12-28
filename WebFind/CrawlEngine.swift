import Foundation
import WebFindCore

enum LogKind {
    case info
    case page
    case skip
    case dns
    case warning
    case error
    case done
    case stop
}

struct LogEntry: Identifiable, Equatable {
    let id = UUID()
    let date: Date
    var kind: LogKind
    var site: String
    var message: String

    init(date: Date = Date(), kind: LogKind, site: String, message: String) {
        self.date = date
        self.kind = kind
        self.site = site
        self.message = message
    }
}

struct SiteCrawlStatus: Identifiable, Equatable {
    var id: String { seed.url }
    let seed: Seed
    var state: String
    var indexed: Int
    var skipped: Int
    var failed: Int
    var active: Int
    var queued: Int
}

struct CrawlProgress: Equatable {
    var cap: Int
    var started: Int = 0
    var indexed: Int = 0
    var skipped: Int = 0
    var failed: Int = 0
    var active: Int = 0
    /// DNS lookups that are running now.
    var lookup: Int = 0

    var completed: Int { indexed + skipped + failed }
}

/// Runs one crawl. Seeds are prepared (robots.txt, sitemap.xml) and pages are
/// downloaded with URLSession download tasks. With `backgroundSession` the
/// page downloads continue while the app is not in the foreground.
///
/// All mutable state is touched on `delegateQueue` only. Async helpers
/// (robots/sitemap fetches and DoH lookups) come back to that queue before
/// they change state. Callbacks (`onLog`, `onProgress`, `onFinished`) are
/// always called on the main queue.
final class CrawlEngine: NSObject {
    private enum CandidateKind {
        case page
        case script
    }

    private struct Candidate {
        let url: URL
        let depth: Int
        var kind: CandidateKind = .page
        var retries: Int = 0
    }

    private struct SiteSnapshot {
        let index: Int
        let seed: Seed
        let hostKey: String
        let origin: URL
        let filter: LinkFilter
    }

    private struct TaskInfo {
        let seedIndex: Int
        let depth: Int
        let kind: CandidateKind
        let url: URL
        var tempFile: URL?
        let userAgent: String
        let retries: Int
    }

    private struct PrepOutcome {
        var robotsText: String?
        var candidates: [Candidate] = []
        var logEntries: [LogEntry] = []
    }

    private struct Picked {
        let siteIndex: Int
        let candidate: Candidate
        let userAgent: String
    }

    private final class SiteState {
        let seed: Seed
        let hostKey: String
        let origin: URL
        let filter: LinkFilter
        var robotsText: String?
        var robotsCache: [String: RobotsTxt] = [:]
        var frontier: [Candidate] = []
        var seen: Set<String> = []
        var seenScripts: Set<String> = []
        var prepared = false
        var active = 0
        var retryWaiting = 0
        /// Pages of this site that were started in this crawl (not counting retries).
        var started = 0
        var indexed = 0
        var skipped = 0
        var failed = 0

        init(seed: Seed, hostKey: String, origin: URL, filter: LinkFilter) {
            self.seed = seed
            self.hostKey = hostKey
            self.origin = origin
            self.filter = filter
        }
    }

    // Configuration (never changes during a crawl)
    private let settings: CrawlSettings
    private let seeds: [Seed]
    private let store: IndexStore
    private let usesBackgroundSession: Bool
    private let label: String
    private let userAgents: UserAgentProvider
    private let resolver: DoHResolver
    private let requestDelay: TimeInterval
    private let maxDepth: Int
    private let refreshExisting: Bool
    private let dohEnabled: Bool
    private let maxConcurrentDownloads = 3

    // Callbacks (main queue)
    var onLog: ((LogEntry) -> Void)?
    var onProgress: (([SiteCrawlStatus], CrawlProgress) -> Void)?
    var onFinished: ((String) -> Void)?

    // Queues and session
    private let delegateQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.frankcontreras.webfind.crawl"
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private var session: URLSession?
    private var sessionInvalidated = false
    private var tempDir: URL?

    // State, delegateQueue only
    private var sites: [SiteState] = []
    private var taskInfos: [Int: TaskInfo] = [:]
    private var progress: CrawlProgress
    private var running = false
    private var stopped = false
    private var preparing = 0
    private var dnsInFlight = 0
    private var rrIndex = 0
    private var lastScheduleAt: Date?
    private var pumpScheduled = false
    private var retryPending = 0

    // Flag that any thread can read (prep task and stop()).
    private let haltLock = NSLock()
    private var haltFlag = false

    init(settings: CrawlSettings, seeds: [Seed], store: IndexStore, backgroundSession: Bool, label: String = "crawl") {
        let normalized = settings.normalized()
        self.settings = normalized
        self.seeds = seeds
        self.store = store
        self.usesBackgroundSession = backgroundSession
        self.label = label
        self.userAgents = UserAgentProvider(settings: normalized)
        self.resolver = DoHResolver(endpoint: normalized.dohEndpoint, isEnabled: normalized.dohEnabled)
        self.requestDelay = normalized.delaySeconds
        self.maxDepth = normalized.maxDepth
        self.refreshExisting = normalized.refreshExisting
        self.dohEnabled = normalized.dohEnabled
        self.progress = CrawlProgress(cap: normalized.pageCap)
        super.init()
    }

    deinit {
        if let session, !sessionInvalidated {
            session.invalidateAndCancel()
        }
    }

    // MARK: - Public control

    func start() {
        delegateQueue.addOperation { [weak self] in
            self?.startOnQueue()
        }
    }

    func stop() {
        setHalted()
        delegateQueue.addOperation { [weak self] in
            self?.stopOnQueue()
        }
    }

    // MARK: - Halt flag

    private func setHalted() {
        haltLock.lock()
        haltFlag = true
        haltLock.unlock()
    }

    private var isHalted: Bool {
        haltLock.lock()
        defer { haltLock.unlock() }
        return haltFlag
    }

    // MARK: - Start

    private func startOnQueue() {
        guard !running else { return }
        running = true
        stopped = false
        haltLock.lock()
        haltFlag = false
        haltLock.unlock()
        progress = CrawlProgress(cap: settings.pageCap)

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("webfind-crawl-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        tempDir = tmp

        // Build the site list and apply the domain lists to seeds.
        sites = []
        var snapshots: [SiteSnapshot] = []
        for seed in seeds {
            guard let origin = URL(string: seed.url), let host = origin.host, !host.isEmpty else {
                log(.warning, site: seed.displayName, "Invalid seed URL: \(seed.url)")
                continue
            }
            if DomainRules.matchesAny(host, domains: settings.blockedDomains) {
                log(.skip, site: host, "Seed skipped: domain is on the blocked list.")
                continue
            }
            if !settings.allowedDomains.isEmpty && !DomainRules.matchesAny(host, domains: settings.allowedDomains) {
                log(.skip, site: host, "Seed skipped: domain is not on the allowed list.")
                continue
            }
            let filter = LinkFilter(seedHost: host, allowedDomains: settings.allowedDomains, blockedDomains: settings.blockedDomains)
            let site = SiteState(seed: seed, hostKey: host, origin: origin, filter: filter)
            sites.append(site)
            snapshots.append(SiteSnapshot(index: sites.count - 1, seed: seed, hostKey: host, origin: origin, filter: filter))
        }
        guard !sites.isEmpty else {
            finish(summary: "No seeds to crawl. Check the seeds and the allowed/blocked domain lists.", kind: .warning)
            return
        }

        // Create the session. Background sessions keep downloads running when
        // the app is not in the foreground.
        let configuration: URLSessionConfiguration
        if usesBackgroundSession {
            configuration = URLSessionConfiguration.background(withIdentifier: "com.frankcontreras.webfind.crawl.\(label).\(UUID().uuidString)")
            configuration.sessionSendsLaunchEvents = true
            configuration.isDiscretionary = false
        } else {
            configuration = URLSessionConfiguration.ephemeral
        }
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        configuration.waitsForConnectivity = false

        let newSession = URLSession(configuration: configuration, delegate: self, delegateQueue: delegateQueue)
        session = newSession

        preparing = snapshots.count
        emitProgress()

        let share = CrawlSchedule.fairShare(pageCap: settings.pageCap, siteCount: snapshots.count)
        log(.info, site: "", "Crawl started: \(snapshots.count) seeds, page cap \(settings.pageCap) (fair share \(share) pages per seed), depth \(maxDepth), delay \(formattedDelay), \(userAgents.settingsDescription).")

        Task { [weak self] in
            guard let self else { return }
            for snapshot in snapshots {
                if self.isHalted { break }
                let outcome = await self.prepare(snapshot)
                self.delegateQueue.addOperation { [weak self] in
                    self?.applyPrep(outcome, snapshot: snapshot)
                }
                if self.isHalted { break }
            }
        }
    }

    private var formattedDelay: String {
        String(format: "%.1f s", requestDelay)
    }

    // MARK: - Seed preparation (robots.txt and sitemap.xml)

    private func prepare(_ snapshot: SiteSnapshot) async -> PrepOutcome {
        var outcome = PrepOutcome()
        let host = snapshot.hostKey

        // robots.txt
        let robotsURL = snapshot.origin.appendingPathComponent("robots.txt")
        let robotsResult = await DirectFetcher.fetch(
            url: robotsURL,
            userAgent: userAgents.next(),
            settings: settings,
            resolver: resolver,
            retryLabel: "robots.txt",
            onRetry: { message in
                outcome.logEntries.append(LogEntry(kind: .warning, site: host, message: message))
            }
        )
        if Task.isCancelled || isHalted { return outcome }
        switch robotsResult {
        case .success(let data, _, let mime, let charset):
            if mime.contains("html") {
                outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "robots.txt: got an HTML page, so no rules apply"))
            } else {
                let text = HTMLTextExtractor.decode(data: data, charset: charset)
                outcome.robotsText = text
                outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "robots.txt: rules loaded"))
            }
        case .httpError(let status, _):
            if status == 404 || status == 410 {
                outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "robots.txt: not found (all paths allowed)"))
            } else {
                outcome.logEntries.append(LogEntry(kind: .warning, site: host, message: "robots.txt: HTTP \(status) (all paths allowed)"))
            }
        case .skipped(let reason):
            outcome.logEntries.append(LogEntry(kind: .skip, site: host, message: "robots.txt skipped: \(reason)"))
        case .failed(let reason):
            outcome.logEntries.append(LogEntry(kind: .warning, site: host, message: "robots.txt failed: \(reason) (all paths allowed)"))
        }

        await pause(requestDelay)
        if Task.isCancelled || isHalted { return outcome }

        // Sitemaps. Names from robots.txt come first, then common paths:
        // sitemap.xml, sitemap_index.xml, sitemap-index.xml and sitemap.txt.
        // Reading stops at the first file that gives links.
        let sitemapCandidates = SitemapLocator.candidates(origin: snapshot.origin, robotsText: outcome.robotsText)
        let robotsSitemaps = Set(SitemapLocator.sitemaps(inRobots: outcome.robotsText ?? ""))
        var sitemapLocs: [String] = []
        var sitemapFound = false
        var triedNames: [String] = []
        for sitemapURL in sitemapCandidates {
            if Task.isCancelled || isHalted { return outcome }
            let name = sitemapURL.lastPathComponent.isEmpty ? sitemapURL.absoluteString : sitemapURL.lastPathComponent
            triedNames.append(name)
            let fromRobots = robotsSitemaps.contains(sitemapURL.absoluteString)
            let label = fromRobots ? "sitemap \(name) (from robots.txt)" : "sitemap \(name)"
            await pause(requestDelay)
            if Task.isCancelled || isHalted { return outcome }
            let sitemapResult = await DirectFetcher.fetch(
                url: sitemapURL,
                userAgent: userAgents.next(),
                settings: settings,
                resolver: resolver,
                retryLabel: label,
                onRetry: { message in
                    outcome.logEntries.append(LogEntry(kind: .warning, site: host, message: message))
                }
            )
            if Task.isCancelled || isHalted { return outcome }
            switch sitemapResult {
            case .success(let data, _, let mime, let charset):
                let usable = mime.contains("xml") || mime.contains("text/plain") || mime.isEmpty
                if usable {
                    let text = HTMLTextExtractor.decode(data: data, charset: charset)
                    let parsed = SitemapParser.parseAny(text)
                    if !parsed.sitemaps.isEmpty {
                        outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "\(name): index with \(parsed.sitemaps.count) child sitemaps, reading up to 3"))
                        var childCount = 0
                        for child in parsed.sitemaps.prefix(3) {
                            if Task.isCancelled || isHalted { break }
                            guard let childURL = URL(string: child), let scheme = childURL.scheme?.lowercased(), scheme == "http" || scheme == "https" else { continue }
                            await pause(requestDelay)
                            let childResult = await DirectFetcher.fetch(
                                url: childURL,
                                userAgent: userAgents.next(),
                                settings: settings,
                                resolver: resolver,
                                retryLabel: "child sitemap",
                                onRetry: { message in
                                    outcome.logEntries.append(LogEntry(kind: .warning, site: host, message: message))
                                }
                            )
                            if case .success(let childData, _, _, let childCharset) = childResult {
                                let childText = HTMLTextExtractor.decode(data: childData, charset: childCharset)
                                sitemapLocs.append(contentsOf: SitemapParser.parseAny(childText).urls)
                                childCount += 1
                            }
                        }
                        outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "\(name): \(sitemapLocs.count) URLs from \(childCount) child sitemaps"))
                        if !sitemapLocs.isEmpty { sitemapFound = true }
                    } else if !parsed.urls.isEmpty {
                        sitemapLocs = parsed.urls
                        outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "\(name): \(sitemapLocs.count) URLs"))
                        sitemapFound = true
                    } else {
                        outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "\(name): no usable URLs"))
                    }
                } else {
                    outcome.logEntries.append(LogEntry(kind: .skip, site: host, message: "\(name) skipped: not XML or text (Content-Type: \(mime.isEmpty ? "unknown" : mime))"))
                }
            case .httpError(let status, _):
                if status == 404 || status == 410 {
                    // Common for unused names. Logged below when nothing is found.
                } else {
                    outcome.logEntries.append(LogEntry(kind: .skip, site: host, message: "\(name): HTTP \(status)"))
                }
            case .skipped(let reason):
                outcome.logEntries.append(LogEntry(kind: .skip, site: host, message: "\(name) skipped: \(reason)"))
            case .failed(let reason):
                outcome.logEntries.append(LogEntry(kind: .warning, site: host, message: "\(name) failed: \(reason)"))
            }
            if sitemapFound { break }
        }
        if !sitemapFound {
            outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "sitemap: not found (tried \(triedNames.joined(separator: ", "))"))
        }

        // Homepage first, then same-site sitemap URLs (depth 1).
        var seen = Set<String>()
        let homeString = LinkFilter.canonicalize(snapshot.origin.absoluteString + "/", baseURL: nil)?.absoluteString ?? snapshot.origin.absoluteString
        let homeURL = URL(string: homeString) ?? snapshot.origin
        outcome.candidates.append(Candidate(url: homeURL, depth: 0))
        seen.insert(homeURL.absoluteString)

        var sitemapAdded = 0
        var sitemapIndexed = 0
        for loc in sitemapLocs {
            if sitemapAdded >= 100 { break }
            guard let url = LinkFilter.canonicalize(loc, baseURL: nil) else { continue }
            guard snapshot.filter.accepts(url) else { continue }
            let key = url.absoluteString
            if seen.contains(key) { continue }
            seen.insert(key)
            // A link that is already in the index is not queued again, unless
            // Re-fetch is on. This keeps the 100 queued links on new pages.
            if !refreshExisting && store.contains(url: key) {
                sitemapIndexed += 1
                continue
            }
            outcome.candidates.append(Candidate(url: url, depth: 1))
            sitemapAdded += 1
        }
        if sitemapIndexed > 0 {
            outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "Skipped \(sitemapIndexed) sitemap URLs that are already in the index"))
        }
        if sitemapAdded > 0 {
            outcome.logEntries.append(LogEntry(kind: .info, site: host, message: "Queued \(sitemapAdded) same-site sitemap URLs"))
        }
        return outcome
    }

    private func applyPrep(_ outcome: PrepOutcome, snapshot: SiteSnapshot) {
        if let temp = outcome.robotsText, snapshot.index < sites.count {
            sites[snapshot.index].robotsText = temp
        }
        guard running, !stopped else { return }
        for entry in outcome.logEntries {
            log(entry.kind, site: entry.site, entry.message)
        }
        guard snapshot.index < sites.count else { return }
        let site = sites[snapshot.index]
        for candidate in outcome.candidates {
            let key = candidate.url.absoluteString
            if site.seen.contains(key) { continue }
            site.seen.insert(key)
            if candidate.kind == .page && !refreshExisting && store.contains(url: key) {
                log(.skip, site: site.hostKey, "Already indexed: \(short(key))")
                continue
            }
            site.frontier.append(candidate)
        }
        if !site.prepared {
            site.prepared = true
            preparing = max(0, preparing - 1)
        }
        emitProgress()
        pump()
        maybeFinish()
    }

    // MARK: - Scheduling

    private func robotsAllows(_ site: SiteState, _ url: URL, userAgent: String) -> Bool {
        guard let text = site.robotsText else { return true }
        let token = RobotsUserAgent.productToken(for: userAgent)
        let robots: RobotsTxt
        if let cached = site.robotsCache[token] {
            robots = cached
        } else {
            robots = RobotsTxt.parse(text, userAgent: userAgent)
            site.robotsCache[token] = robots
        }
        return robots.isAllowed(url: url)
    }

    private func hasFrontier() -> Bool {
        sites.contains { !$0.frontier.isEmpty }
    }

    private func schedulePump(after delay: TimeInterval) {
        if pumpScheduled { return }
        pumpScheduled = true
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.01, delay)) { [weak self] in
            guard let self else { return }
            self.delegateQueue.addOperation { [weak self] in
                guard let self else { return }
                self.pumpScheduled = false
                self.pump()
            }
        }
    }

    /// Puts a page that got HTTP 429 or 503 back in the download queue after
    /// the wait. It does not count as a new page for the page cap.
    private func scheduleRetry(siteIndex: Int, candidate: Candidate, userAgent: String, after delay: TimeInterval) {
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + max(0.01, delay)) { [weak self] in
            guard let self else { return }
            self.delegateQueue.addOperation { [weak self] in
                guard let self else { return }
                self.retryPending = max(0, self.retryPending - 1)
                if siteIndex < self.sites.count {
                    self.sites[siteIndex].retryWaiting = max(0, self.sites[siteIndex].retryWaiting - 1)
                }
                guard self.running, !self.stopped, siteIndex < self.sites.count else { return }
                self.startDownload(siteIndex: siteIndex, candidate: candidate, userAgent: userAgent, countAsNew: false)
                self.pump()
            }
        }
    }

    /// Picks the next candidate in round-robin order across seeds. A seed may
    /// start at most its fair share of pages at first, so a few sites do not
    /// take the whole page cap. When no seed below its share has a link left,
    /// the remaining pages go to the other seeds with links in their queue.
    /// Applies the user agent, robots.txt and the "already indexed" rule.
    /// Keeps looking until a candidate can be scheduled or every queue is empty.
    private func nextCandidate() -> Picked? {
        guard !sites.isEmpty else { return nil }
        let count = sites.count
        let share = CrawlSchedule.fairShare(pageCap: progress.cap, siteCount: count)
        while true {
            var sawCandidate = false
            // Pass 1: seeds that are below their fair share. Pass 2: any seed
            // with links left, so pages freed by finished seeds are used.
            for respectShare in [true, false] {
                for offset in 0..<count {
                    let index = (rrIndex + offset) % count
                    let site = sites[index]
                    if site.frontier.isEmpty { continue }
                    if respectShare && site.started >= share { continue }
                    sawCandidate = true
                    let candidate = site.frontier.removeFirst()
                    let agent = userAgents.next()
                    if !robotsAllows(site, candidate.url, userAgent: agent) {
                        site.skipped += 1
                        progress.skipped += 1
                        log(.skip, site: site.hostKey, "\(short(candidate.url.absoluteString)) — robots.txt disallows this path for the chosen user agent")
                        emitProgress()
                        continue
                    }
                    if candidate.kind == .page && !refreshExisting && store.contains(url: candidate.url.absoluteString) {
                        log(.skip, site: site.hostKey, "Already indexed: \(short(candidate.url.absoluteString))")
                        continue
                    }
                    rrIndex = (index + 1) % count
                    return Picked(siteIndex: index, candidate: candidate, userAgent: agent)
                }
            }
            // One full pass removed and rejected at least one link but found
            // nothing to schedule: try again with the remaining links.
            if !sawCandidate { return nil }
        }
    }

    private func pump() {
        guard running, !stopped else { return }
        while progress.active + dnsInFlight < maxConcurrentDownloads && progress.started + dnsInFlight < progress.cap {
            if let last = lastScheduleAt, requestDelay > 0 {
                let elapsed = Date().timeIntervalSince(last)
                if elapsed < requestDelay {
                    schedulePump(after: requestDelay - elapsed)
                    return
                }
            }
            guard let picked = nextCandidate() else { break }
            lastScheduleAt = Date()
            dnsInFlight += 1
            progress.lookup = dnsInFlight
            emitProgress()

            let candidate = picked.candidate
            let siteIndex = picked.siteIndex
            let agent = picked.userAgent
            let host = candidate.url.host ?? ""
            let useDoH = dohEnabled
            let resolver = self.resolver
            Task { [weak self] in
                let status: DoHStatus
                if useDoH {
                    status = await resolver.resolve(host: host, userAgent: agent)
                } else {
                    status = .resolved([])
                }
                self?.delegateQueue.addOperation { [weak self] in
                    self?.handleLookup(status, siteIndex: siteIndex, candidate: candidate, userAgent: agent)
                }
            }
        }
        maybeFinish()
    }

    private func handleLookup(_ status: DoHStatus, siteIndex: Int, candidate: Candidate, userAgent: String) {
        dnsInFlight = max(0, dnsInFlight - 1)
        progress.lookup = dnsInFlight
        guard running, !stopped, siteIndex < sites.count else { return }
        let site = sites[siteIndex]
        switch status {
        case .resolved:
            startDownload(siteIndex: siteIndex, candidate: candidate, userAgent: userAgent)
        case .blocked(let reason):
            site.skipped += 1
            progress.skipped += 1
            log(.dns, site: site.hostKey, "\(short(candidate.url.absoluteString)) — DoH gave no address (\(reason)). Not fetched.")
        case .failed(let reason):
            site.failed += 1
            progress.failed += 1
            log(.dns, site: site.hostKey, "\(short(candidate.url.absoluteString)) — DoH lookup failed: \(reason)")
        }
        emitProgress()
        pump()
    }

    private func startDownload(siteIndex: Int, candidate: Candidate, userAgent: String, countAsNew: Bool = true) {
        guard let session else { return }
        let site = sites[siteIndex]
        var request = URLRequest(url: candidate.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        request.httpMethod = "GET"
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml;q=0.9,*/*;q=0.1", forHTTPHeaderField: "Accept")
        request.setValue("en-US,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        let task = session.downloadTask(with: request)
        taskInfos[task.taskIdentifier] = TaskInfo(seedIndex: siteIndex, depth: candidate.depth, kind: candidate.kind, url: candidate.url, tempFile: nil, userAgent: userAgent, retries: candidate.retries)
        if countAsNew {
            progress.started += 1
            site.started += 1
        }
        progress.active += 1
        site.active += 1
        task.resume()
        lastScheduleAt = Date()
        emitProgress()
    }

    private func maybeFinish() {
        guard running, !stopped else { return }
        if progress.started >= progress.cap && progress.active == 0 && dnsInFlight == 0 && retryPending == 0 {
            finish(summary: summaryText(capReached: true), kind: .done)
            return
        }
        if progress.active == 0 && dnsInFlight == 0 && preparing == 0 && retryPending == 0 && !hasFrontier() {
            finish(summary: summaryText(capReached: false), kind: .done)
        }
    }

    private func summaryText(capReached: Bool) -> String {
        let base = "Crawl finished: \(progress.indexed) indexed, \(progress.skipped) skipped, \(progress.failed) failed. Pages started: \(progress.started) of \(progress.cap)\(capReached ? " (page cap reached)" : "")."
        let waiting = sites.reduce(0) { $0 + $1.frontier.count }
        if capReached && waiting > 0 {
            return base + " \(waiting) links stayed in the queue."
        }
        return base
    }

    // MARK: - Stop and finish

    private func stopOnQueue() {
        guard running, !stopped else { return }
        stopped = true
        let message = "Crawl stopped by user: \(progress.indexed) indexed, \(progress.skipped) skipped, \(progress.failed) failed. Pages started: \(progress.started) of \(progress.cap)."
        finish(summary: message, kind: .stop)
    }

    private func finish(summary: String, kind: LogKind) {
        guard running else { return }
        running = false
        setHalted()
        let statuses = makeStatuses(final: true)
        let finalProgress = progress

        if let session, !sessionInvalidated {
            sessionInvalidated = true
            if stopped {
                session.invalidateAndCancel()
            } else {
                session.finishTasksAndInvalidate()
            }
        }
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        tempDir = nil
        taskInfos.removeAll()

        let summaryEntry = LogEntry(kind: kind, site: "", message: summary)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.onProgress?(statuses, finalProgress)
            self.onLog?(summaryEntry)
            self.onFinished?(summary)
        }
    }

    // MARK: - Helpers

    private func pause(_ seconds: Double) async {
        guard seconds > 0 else { return }
        let nanoseconds = UInt64(min(seconds, 60) * 1_000_000_000)
        try? await Task.sleep(nanoseconds: nanoseconds)
    }

    private func emitProgress() {
        guard running || stopped else { return }
        progress.lookup = dnsInFlight
        let statuses = makeStatuses(final: false)
        let snapshot = progress
        DispatchQueue.main.async { [weak self] in
            self?.onProgress?(statuses, snapshot)
        }
    }

    private func makeStatuses(final: Bool) -> [SiteCrawlStatus] {
        sites.map { site in
            let state: String
            if final {
                if stopped {
                    state = "Stopped"
                } else if !site.prepared && site.indexed == 0 && site.skipped == 0 && site.failed == 0 && site.active == 0 {
                    state = "Not reached"
                } else if !site.frontier.isEmpty {
                    state = "Cap reached"
                } else {
                    state = "Finished"
                }
            } else if !site.prepared {
                state = "Preparing…"
            } else if site.active > 0 {
                state = "Fetching \(site.active)"
            } else if site.retryWaiting > 0 {
                state = "Waiting to retry"
            } else if site.frontier.isEmpty {
                state = "Done"
            } else {
                state = "Queued (\(site.frontier.count))"
            }
            return SiteCrawlStatus(
                seed: site.seed,
                state: state,
                indexed: site.indexed,
                skipped: site.skipped,
                failed: site.failed,
                active: site.active,
                queued: site.frontier.count
            )
        }
    }

    private func log(_ kind: LogKind, site: String, _ message: String) {
        let entry = LogEntry(kind: kind, site: site, message: message)
        DispatchQueue.main.async { [weak self] in
            self?.onLog?(entry)
        }
    }

    private func short(_ value: String, limit: Int = 84) -> String {
        if value.count <= limit { return value }
        return String(value.prefix(limit - 1)) + "…"
    }
}

// MARK: - URLSessionDownloadDelegate

extension CrawlEngine: URLSessionDownloadDelegate {
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        guard running, !stopped, var info = taskInfos[id], let dir = tempDir else { return }
        let destination = dir.appendingPathComponent("download-\(id).bin")
        try? FileManager.default.removeItem(at: destination)
        do {
            try FileManager.default.moveItem(at: location, to: destination)
            info.tempFile = destination
            taskInfos[id] = info
        } catch {
            info.tempFile = nil
            taskInfos[id] = info
            log(.error, site: info.url.host ?? "", "Could not keep the download for \(short(info.url.absoluteString)): \(error.localizedDescription)")
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let id = task.taskIdentifier
        guard let info = taskInfos.removeValue(forKey: id) else { return }
        let tempFile = info.tempFile
        // Keep the downloaded file until the page is read below. Remove it when
        // this call returns, on every path.
        defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile) } }
        guard running, !stopped, info.seedIndex < sites.count else { return }

        let site = sites[info.seedIndex]
        site.active = max(0, site.active - 1)
        progress.active = max(0, progress.active - 1)
        let urlText = short(info.url.absoluteString)

        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                emitProgress()
                maybeFinish()
                return
            }
            site.failed += 1
            progress.failed += 1
            log(.error, site: site.hostKey, "\(urlText) — \(error.localizedDescription)")
            emitProgress()
            pump()
            return
        }

        guard let http = task.response as? HTTPURLResponse else {
            site.failed += 1
            progress.failed += 1
            log(.error, site: site.hostKey, "\(urlText) — no HTTP response")
            emitProgress()
            pump()
            return
        }

        let statusCode = http.statusCode
        guard (200..<300).contains(statusCode) else {
            if RetryPolicy.isRetryable(status: statusCode), info.retries < RetryPolicy.maximumRetries {
                let retryNumber = info.retries + 1
                let wait = RetryPolicy.delay(forRetry: retryNumber, response: http)
                site.retryWaiting += 1
                retryPending += 1
                log(.warning, site: site.hostKey, "\(urlText) — HTTP \(statusCode), trying again in \(Int(wait)) s (retry \(retryNumber) of \(RetryPolicy.maximumRetries))")
                scheduleRetry(
                    siteIndex: info.seedIndex,
                    candidate: Candidate(url: info.url, depth: info.depth, kind: info.kind, retries: retryNumber),
                    userAgent: info.userAgent,
                    after: wait
                )
                emitProgress()
                return
            }
            site.failed += 1
            progress.failed += 1
            log(.error, site: site.hostKey, "\(urlText) — HTTP \(statusCode)")
            emitProgress()
            pump()
            return
        }

        let mime = (http.mimeType ?? "").lowercased()
        if info.kind == .script {
            handleScriptDownload(info: info, site: site, http: http, mime: mime, tempFile: tempFile, task: task, urlText: urlText)
            emitProgress()
            pump()
            return
        }
        guard mime == "text/html" || mime == "application/xhtml+xml" || mime.isEmpty else {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(urlText) — not HTML (\(mime)), skipped")
            emitProgress()
            pump()
            return
        }

        guard let tempFile, let data = try? Data(contentsOf: tempFile) else {
            site.failed += 1
            progress.failed += 1
            log(.error, site: site.hostKey, "\(urlText) — download file is missing")
            emitProgress()
            pump()
            return
        }

        let maximumBytes = 3_000_000
        guard data.count <= maximumBytes else {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(urlText) — too large (\(data.count / 1024) KB), skipped")
            emitProgress()
            pump()
            return
        }

        let finalURL = task.currentRequest?.url ?? task.originalRequest?.url ?? info.url
        guard site.filter.accepts(finalURL) else {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(urlText) — redirected off-site to \(short(finalURL.absoluteString)); not indexed")
            emitProgress()
            pump()
            return
        }

        let finalKey = finalURL.absoluteString
        if finalKey != info.url.absoluteString && !refreshExisting && store.contains(url: finalKey) {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "Already indexed: \(short(finalKey))")
            emitProgress()
            pump()
            return
        }

        let html = HTMLTextExtractor.decode(data: data, charset: http.textEncodingName)
        let parsed = HTMLTextExtractor.parse(html)
        if parsed.title.isEmpty && parsed.text.count < 40 {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(short(finalKey)) — no readable HTML text, skipped")
            emitProgress()
            pump()
            return
        }

        let title = parsed.title.isEmpty ? (finalURL.host ?? site.hostKey) : parsed.title
        let page = IndexedPage(
            url: finalKey,
            site: site.hostKey,
            title: String(title.prefix(300)),
            metaDescription: String(parsed.metaDescription.prefix(600)),
            text: parsed.text,
            fetchedAt: Date()
        )
        do {
            try store.upsert(page)
        } catch {
            site.failed += 1
            progress.failed += 1
            log(.error, site: site.hostKey, "\(short(finalKey)) — index error: \(error.localizedDescription)")
            emitProgress()
            pump()
            return
        }

        site.indexed += 1
        progress.indexed += 1
        log(.page, site: site.hostKey, "Indexed “\(short(title, limit: 70))” — \(short(finalKey))")

        // Script files on the page can list links that are not in the HTML.
        enqueueScripts(from: parsed.rawScripts, site: site, baseURL: finalURL, depth: info.depth)

        // Discover same-site links for the next depth level.
        if info.depth < maxDepth {
            let links = site.filter.filter(rawLinks: parsed.rawLinks, baseURL: finalURL)
            addPageLinks(links, site: site, depth: info.depth + 1)
        }

        emitProgress()
        pump()
    }
}

// MARK: - Script and link helpers

private extension CrawlEngine {
    /// The frontier limit. The page cap has no upper limit, so guard the doubling.
    private func frontierLimit(for cap: Int) -> Int {
        let doubledCap = cap > Int.max / 2 ? Int.max : cap * 2
        return max(60, doubledCap)
    }

    /// Adds same-site page links to the queue, up to 80 per page.
    private func addPageLinks(_ links: [URL], site: CrawlEngine.SiteState, depth: Int) {
        let limit = frontierLimit(for: progress.cap)
        var added = 0
        for link in links {
            if site.frontier.count >= limit || added >= 80 { break }
            let key = link.absoluteString
            if site.seen.contains(key) { continue }
            site.seen.insert(key)
            if !refreshExisting && store.contains(url: key) { continue }
            site.frontier.append(CrawlEngine.Candidate(url: link, depth: depth))
            added += 1
        }
    }

    /// Queues up to 6 same-site script files found on a page. A script is
    /// read for links; it is not stored in the index.
    private func enqueueScripts(from rawScripts: [String], site: CrawlEngine.SiteState, baseURL: URL, depth: Int) {
        let limit = frontierLimit(for: progress.cap)
        var added = 0
        for raw in rawScripts {
            if added >= 6 || site.frontier.count >= limit { break }
            guard let url = LinkFilter.canonicalize(raw, baseURL: baseURL) else { continue }
            let ext = url.pathExtension.lowercased()
            guard ext == "js" || ext == "mjs" || ext == "map" else { continue }
            guard let host = url.host, site.filter.isSameSite(host: host), site.filter.isAllowedByLists(host: host) else { continue }
            let key = url.absoluteString
            if site.seen.contains(key) { continue }
            if !site.seenScripts.insert(key).inserted { continue }
            site.frontier.append(Candidate(url: url, depth: depth, kind: .script))
            added += 1
        }
    }

    /// Reads a downloaded script or source map and queues new same-site page
    /// links from it. Scripts are not indexed.
    private func handleScriptDownload(info: TaskInfo, site: SiteState, http: HTTPURLResponse, mime: String, tempFile: URL?, task: URLSessionTask, urlText: String) {
        guard let tempFile, let data = try? Data(contentsOf: tempFile) else {
            site.failed += 1
            progress.failed += 1
            log(.error, site: site.hostKey, "\(urlText) — download file is missing")
            return
        }
        let maximumBytes = 3_000_000
        guard data.count <= maximumBytes else {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(urlText) — script too large (\(data.count / 1024) KB), skipped")
            return
        }
        let finalURL = task.currentRequest?.url ?? task.originalRequest?.url ?? info.url
        guard let host = finalURL.host, site.filter.isSameSite(host: host), site.filter.isAllowedByLists(host: host) else {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(urlText) — redirected off-site to \(short(finalURL.absoluteString)); script not read")
            return
        }
        let ext = finalURL.pathExtension.lowercased()
        let isMap = ext == "map" || mime.contains("json")
        let isScript = ext == "js" || ext == "mjs" || mime.contains("javascript") || mime.contains("ecmascript")
        let isText = mime.contains("text/plain") || mime.isEmpty
        guard isMap || isScript || isText else {
            site.skipped += 1
            progress.skipped += 1
            log(.skip, site: site.hostKey, "\(urlText) — not a script (\(mime)), skipped")
            return
        }
        let rawLinks: [String]
        if isMap {
            rawLinks = ScriptLinkExtractor.links(inSourceMap: data)
        } else {
            let text = HTMLTextExtractor.decode(data: data, charset: http.textEncodingName)
            rawLinks = ScriptLinkExtractor.links(in: text)
            // Follow a source map named in the script, for example app.js.map.
            let limit = frontierLimit(for: progress.cap)
            var maps = 0
            for rawMap in ScriptLinkExtractor.sourceMapLinks(in: text) {
                if maps >= 3 || site.frontier.count >= limit { break }
                guard let mapURL = LinkFilter.canonicalize(rawMap, baseURL: finalURL) else { continue }
                let mapExt = mapURL.pathExtension.lowercased()
                guard mapExt == "map" || mapExt == "json" else { continue }
                guard let mapHost = mapURL.host, site.filter.isSameSite(host: mapHost), site.filter.isAllowedByLists(host: mapHost) else { continue }
                let mapKey = mapURL.absoluteString
                if site.seenScripts.insert(mapKey).inserted {
                    site.frontier.append(Candidate(url: mapURL, depth: info.depth, kind: .script))
                    maps += 1
                }
            }
        }
        if info.depth < maxDepth {
            let links = site.filter.filter(rawLinks: rawLinks, baseURL: finalURL)
            let before = site.frontier.count
            addPageLinks(links, site: site, depth: info.depth + 1)
            let added = site.frontier.count - before
            if added > 0 {
                log(.info, site: site.hostKey, "\(urlText) — found \(added) new link\(added == 1 ? "" : "s") in script")
            }
        }
    }
}

private extension UserAgentProvider {
    /// A short description of the user agent mode for the log.
    var settingsDescription: String {
        switch mode {
        case .single:
            return "user agent \(singleUserAgent)"
        case .rotate:
            return "rotating user agents (\(rotationCount) in the list)"
        }
    }
}
